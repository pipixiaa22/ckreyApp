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
    /// The literal-code stream has a known bit count before the first row.
    /// Write the RIFF header up front and flush without copying a second file.
    final class Writer {
        private var stream = Stream()
        private let file: FileHandle?
        private let width: Int
        private let alpha: Bool
        private var left: Int
        private let pad: Bool
        private var packed: [UInt8]

        init(_ w: Int, _ h: Int, alpha: Bool, file: FileHandle? = nil) throws {
            guard (1...16384).contains(w), (1...16384).contains(h) else {
                throw StudioError("WebP 的长和宽不能超过 16384 像素。")
            }
            width = w
            packed = [UInt8](repeating: 0, count: w * (alpha ? 4 : 3))
            left = h
            self.alpha = alpha
            self.file = file
            var codes = Stream()
            codes.put(0x2f, 8)
            codes.put(w - 1, 14)
            codes.put(h - 1, 14)
            codes.put(alpha ? 1 : 0, 1)
            codes.put(0, 3)
            codes.put(0, 3)
            codes.fixed(280)
            codes.fixed(256)
            codes.fixed(256)
            if alpha { codes.fixed(256) } else { codes.constant(255) }
            codes.constant(0)
            let length = codes.data.count + (codes.count == 0 ? 0 : 1) + w * h * (alpha ? 4 : 3)
            pad = !length.isMultiple(of: 2)
            var header = Data("RIFF".utf8)
            func append32(_ n: Int) {
                var value = UInt32(n).littleEndian
                withUnsafeBytes(of: &value) { header.append(contentsOf: $0) }
            }
            append32(length + (pad ? 1 : 0) + 12)
            header.append(contentsOf: "WEBPVP8L".utf8)
            append32(length)
            header.append(codes.data)
            codes.data = header
            codes.data.reserveCapacity(file == nil ? length + 21 : 1_200_000)
            stream = codes
        }

        func append(_ row: UnsafePointer<UInt8>) throws {
            guard left > 0 else { throw StudioError("WebP 行数不符") }
            left -= 1
            // Each pixel uses exactly three or four literal bytes. Keep
            // the header's partial byte across rows and append once per row.
            let lut = WebP.reverse
            var carry = stream.current
            let shift = stream.count
            let channels = alpha ? 4 : 3
            packed.withUnsafeMutableBufferPointer { output in
                for x in 0..<width {
                    let i = x * 4, j = x * channels
                    let a = Int(row[i + 3])
                    func sample(_ n: Int) -> Int {
                        let v = Int(row[i + n])
                        return a == 255 ? v : min(255, (v * 255 + a / 2) / max(1, a))
                    }
                    var rgb = lut[sample(1)] | (lut[sample(2)] << 8) | (lut[sample(0)] << 16)
                    if alpha { rgb |= lut[a] << 24 }
                    let bits = carry | (UInt64(rgb) << shift)
                    output[j] = UInt8(truncatingIfNeeded: bits)
                    output[j + 1] = UInt8(truncatingIfNeeded: bits >> 8)
                    output[j + 2] = UInt8(truncatingIfNeeded: bits >> 16)
                    if alpha { output[j + 3] = UInt8(truncatingIfNeeded: bits >> 24) }
                    carry = bits >> (channels * 8)
                }
            }
            stream.current = carry
            stream.data.append(contentsOf: packed)
            if let file, stream.data.count >= 1_048_576 {
                try file.write(contentsOf: stream.data)
                stream.data.removeAll(keepingCapacity: true)
            }
        }

        @discardableResult func finish() throws -> Data {
            guard left == 0 else { throw StudioError("WebP 不完整") }
            if stream.count != 0 { stream.put(0, 8 - stream.count) }
            if pad { stream.data.append(0) }
            if let file { try file.write(contentsOf: stream.data) }
            return stream.data
        }
    }

    static func encode(_ image: CGImage, file: FileHandle? = nil) throws -> Data {
        let w = image.width, h = image.height
        guard w <= 16384, h <= 16384 else { throw StudioError("WebP 的长和宽不能超过 16384 像素。") }
        func read(_ bytes: UnsafePointer<UInt8>, stride: Int) throws -> Data {
            let alpha = (0..<h).contains { y in
                let row = bytes.advanced(by: y * stride)
                return (0..<w).contains { row[$0 * 4 + 3] != 255 }
            }
            let writer = try Writer(w, h, alpha: alpha, file: file)
            for y in 0..<h {
                if y.isMultiple(of: 64) { try Task.checkCancellation() }
                try writer.append(bytes.advanced(by: y * stride))
            }
            return try writer.finish()
        }
        if image.bitsPerPixel == 32, image.bitsPerComponent == 8,
           image.bitmapInfo.contains(.byteOrder32Little), image.alphaInfo == .premultipliedFirst,
           image.colorSpace == Raster.rgb, let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) {
            return try read(ptr, stride: image.bytesPerRow)
        }
        let context = try Raster.context(image.size)
        context.picture(image, in: CGRect(origin: .zero, size: image.size))
        context.flush()
        guard let data = context.data else { throw StudioError("无法获取 WebP 像素") }
        return try read(data.assumingMemoryBound(to: UInt8.self), stride: context.bytesPerRow)
    }
}
