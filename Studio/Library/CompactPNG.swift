import CryptoKit
import Foundation
import ImageIO

/// Private asset representation. The library keeps its original logical ID.
/// Only the IDAT stream changes on export. All other PNG chunks survive verbatim.
struct CompactPNG: Codable {
    static let suffix = "mgc"
    static let limit = 64 * 1024 * 1024
    private static let magic = Data("MGC1".utf8)
    private static let invalid = StudioError("压缩图片不完整或校验失败，请从备份恢复素材。")
    private let original: String
    let originalBytes: Int
    private let prefix, suffixBytes, filters, webp: Data
    private let rowsHash: Data

    static func name(_ png: Data) -> String {
        SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined() + ".png"
    }

    private struct Format {
        let width, height, channels: Int32
        var length: Int { (Int(width) * Int(channels) + 1) * Int(height) }

        init?(_ data: Data) {
            guard data.count >= 33, data.starts(with: [137,80,78,71,13,10,26,10]),
                  data[8..<16].elementsEqual([0,0,0,13,73,72,68,82]), data[24] == 8,
                  data[25] == 2 || data[25] == 6, data[26..<29].allSatisfy({ $0 == 0 }) else { return nil }
            width = Int32(truncatingIfNeeded: data.pngWord(16))
            height = Int32(truncatingIfNeeded: data.pngWord(20))
            channels = data[25] == 2 ? 3 : 4
            guard (1...16383).contains(width), (1...16383).contains(height),
                  length <= CompactPNG.limit else { return nil }
        }
    }

    static func pack(_ png: Data, as name: String) throws -> Data? {
        guard png.count <= limit, let format = Format(png) else { return nil }
        guard Self.name(png) == name else { throw invalid }
        var start: Int?, end = 0, offset = 8, stream = Data(), complete = false
        while offset <= png.count - 12 {
            let count = png.pngWord(offset)
            let next = offset + 12 + count
            guard next <= png.count, png.pngCRC(offset + 4, count + 4) == png.pngWord(next - 4) else { throw invalid }
            switch png.pngWord(offset + 4) {
            case 0x6163544c: return nil // acTL: never flatten animation.
            case 0x49444154: // IDAT
                if start == nil { start = offset } else if offset != end { return nil }
                end = next
                stream.append(png[offset + 8..<next - 4])
            case 0x49454e44: // IEND
                guard count == 0, next == png.count else { throw invalid }
                complete = true
            default: break
            }
            offset = next
        }
        guard complete, let start, !stream.isEmpty else { throw invalid }
        var rows = Data(count: format.length)
        var length = UInt(format.length)
        let status = rows.withUnsafeMutableBytes { dest in
            stream.withUnsafeBytes { src in
                uncompress(dest.bindMemory(to: UInt8.self).baseAddress, &length,
                           src.bindMemory(to: UInt8.self).baseAddress, UInt(src.count))
            }
        }
        guard status == Z_OK, length == format.length else { throw invalid }
        try Task.checkCancellation()
        var filters = Data(count: Int(format.height))
        var output: UnsafeMutablePointer<UInt8>?
        let size = filters.withUnsafeMutableBytes { target in
            rows.withUnsafeBytes { src in
                studio_pack_rows(src.bindMemory(to: UInt8.self).baseAddress, src.count,
                    format.width, format.height, format.channels, target.bindMemory(to: UInt8.self).baseAddress, &output)
            }
        }
        guard size > 0, let output else { throw invalid }
        defer { studio_free_webp(output) }
        try Task.checkCancellation()
        guard size < stream.count else { return nil }
        let record = Self(original: name, originalBytes: png.count, prefix: png.prefix(start),
                          suffixBytes: Data(png[end...]), filters: filters,
                          webp: Data(bytes: output, count: size), rowsHash: Data(SHA256.hash(data: rows)))
        // Comparing the filtered scanlines is stricter than comparing rendered
        // pixels: transparent RGB values and every row's filter must match too.
        guard try record.unpackRows() == rows else { throw invalid }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let body = try encoder.encode(record)
        var result = magic
        result.appendPNGWord(png.count)
        result.append(contentsOf: SHA256.hash(data: body))
        result.append(body)
        return result.count + 4096 < png.count ? result : nil
    }

    static func read(_ url: URL, expected: String? = nil) throws -> Self {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= limit else { throw invalid }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count > 40, data.starts(with: magic) else { throw invalid }
        let body = data.dropFirst(40)
        guard data[8..<40].elementsEqual(SHA256.hash(data: body)),
              let record = try? PropertyListDecoder().decode(Self.self, from: body),
              record.original == (expected ?? url.deletingPathExtension().lastPathComponent),
              record.originalBytes == data.pngWord(4), record.originalBytes > data.count,
              record.originalBytes <= limit else { throw invalid }
        return record
    }

    static func originalSize(_ url: URL) throws -> Int64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 8), header.count == 8,
              header.starts(with: magic), header.pngWord(4) <= limit else { throw invalid }
        return Int64(header.pngWord(4))
    }

    private func unpackRows() throws -> Data {
        guard let format = Format(prefix), filters.count == format.height, !webp.isEmpty else { throw Self.invalid }
        var rows = Data(count: format.length)
        let ok = rows.withUnsafeMutableBytes { dest in
            filters.withUnsafeBytes { flags in
                webp.withUnsafeBytes { src in
                    studio_unpack_rows(src.bindMemory(to: UInt8.self).baseAddress, src.count, format.width, format.height,
                        format.channels, flags.bindMemory(to: UInt8.self).baseAddress,
                        dest.bindMemory(to: UInt8.self).baseAddress, dest.count)
                }
            }
        }
        guard ok != 0, rowsHash.elementsEqual(SHA256.hash(data: rows)) else { throw Self.invalid }
        return rows
    }

    /// Editing uses a stored deflate block to feed ImageIO in memory. A
    /// portable project gets a normal compressed PNG with its own SHA-256.
    func png(portable: Bool) throws -> Data {
        let rows = try unpackRows()
        var length = compressBound(UInt(rows.count))
        var stream = Data(count: Int(length))
        let status = stream.withUnsafeMutableBytes { dest in
            rows.withUnsafeBytes { src in
                compress2(dest.bindMemory(to: UInt8.self).baseAddress, &length,
                          src.bindMemory(to: UInt8.self).baseAddress, UInt(src.count), portable ? 6 : 0)
            }
        }
        guard status == Z_OK else { throw Self.invalid }
        var output = prefix
        output.appendPNGWord(Int(length))
        output.append(contentsOf: "IDAT".utf8)
        output.append(stream.prefix(Int(length)))
        output.appendPNGWord(output.pngCRC(prefix.count + 4, 4 + Int(length)))
        output.append(suffixBytes)
        return output
    }
}

private extension Data {
    func pngWord(_ at: Int) -> Int {
        Int(withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self).bigEndian })
    }
    mutating func appendPNGWord(_ value: Int) {
        var word = UInt32(value).bigEndian
        Swift.withUnsafeBytes(of: &word) { append(contentsOf: $0) }
    }
    func pngCRC(_ start: Int, _ length: Int) -> Int {
        withUnsafeBytes { bytes in
            Int(crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress! + start, UInt32(length)))
        }
    }
}
