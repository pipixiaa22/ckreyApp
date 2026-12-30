import Accelerate
import CoreGraphics
import Foundation

// Lossless VP8L stream. Literal channels use canonical eight-bit codes,
// with no transforms or colour cache. This works on macOS versions where
// ImageIO can read but cannot write WebP. The output prioritizes fidelity.
enum WebP {
    private struct Stream {
        var data = Data()
        var current: UInt64 = 0
        var count = 0
        mutating func put(_ value: Int, _ n: Int) {
            current |= UInt64(value) << count
            count += n
            while count >= 8 {
                data.append(UInt8(truncatingIfNeeded: current))
                current >>= 8
                count -= 8
            }
        }
        mutating func fixed(_ alphabet: Int) {
            put(0, 1)
            put(8, 4)
            // Code lengths in VP8L order: only 0 and 8 have one-bit symbols.
            for i in 0..<12 { put(i == 2 || i == 11 ? 1 : 0, 3) }
            put(0, 1)
            for i in 0..<alphabet { put(i < 256 ? 1 : 0, 1) }
        }
        mutating func constant(_ symbol: Int) {
            put(1, 1)
            put(0, 1)
            put(1, 1)
            put(symbol, 8)
        }
    }
    private static let reverse: [Int] = (0..<256).map { v in
        var code = 0
        for i in 0..<8 { code |= ((v >> i) & 1) << (7 - i) }
        return code
    }
    static func encode(_ image: CGImage) throws -> Data {
        let w = image.width
        let h = image.height
        guard w <= 16384, h <= 16384, let context = try? Raster.context(image.size), let ptr = context.data else {
            throw StudioError("WebP 的长和宽不能超过 16384 像素。")
        }
        context.picture(image, in: CGRect(origin: .zero, size: image.size))
        context.flush()
        let bytes = ptr.assumingMemoryBound(to: UInt8.self)
        let alpha = (0..<h).contains { y in
            let row = bytes.advanced(by: y * context.bytesPerRow)
            return (0..<w).contains { row[$0 * 4 + 3] != 255 }
        }
        var stream = Stream()
        stream.data.reserveCapacity(w * h * (alpha ? 4 : 3) + 200)
        stream.put(0x2f, 8)
        stream.put(w - 1, 14)
        stream.put(h - 1, 14)
        stream.put(alpha ? 1 : 0, 1)
        stream.put(0, 3)
        stream.put(0, 3)
        stream.fixed(280)
        stream.fixed(256)
        stream.fixed(256)
        if alpha { stream.fixed(256) } else { stream.constant(255) }
        stream.constant(0)
        let lut = reverse
        for y in 0..<h {
            if y.isMultiple(of: 64) { try Task.checkCancellation() }
            let row = bytes.advanced(by: y * context.bytesPerRow)
            for i in stride(from: 0, to: w * 4, by: 4) {
                let a = Int(row[i + 3])
                func sample(_ n: Int) -> Int {
                    let v = Int(row[i + n])
                    return a == 255 ? v : min(255, (v * 255 + a / 2) / max(1, a))
                }
                let rgb = lut[sample(1)] | (lut[sample(2)] << 8) | (lut[sample(0)] << 16)
                stream.put(rgb, 24)
                if alpha { stream.put(lut[a], 8) }
            }
        }
        if stream.count != 0 { stream.put(0, 8 - stream.count) }
        let length = stream.data.count
        if length % 2 != 0 { stream.data.append(0) }
        var file = Data("RIFF".utf8)
        func append32(_ n: Int) {
            var value = UInt32(n).littleEndian
            withUnsafeBytes(of: &value) { file.append(contentsOf: $0) }
        }
        append32(stream.data.count + 12)
        file.append(contentsOf: "WEBPVP8L".utf8)
        append32(length)
        file.append(stream.data)
        return file
    }
}
