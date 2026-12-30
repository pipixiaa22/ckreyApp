import CryptoKit
import Foundation

struct Portable {
    let name: String
    let publication: Publication
    init(name: String, publication: Publication) {
        self.name = name
        self.publication = publication
    }
    init(name: String, document: Artwork) { self.init(name: name, publication: Publication(document)) }
    static let maxManifest = 16 * 1024 * 1024

    private static func readZIP(_ url: URL, visit: (String, Int64, OpaquePointer) throws -> Bool) throws {
        guard let zip = archive_read_new() else { throw StudioError("不能创建工程读取器") }
        defer { archive_read_free(zip) }
        guard archive_read_support_format_zip(zip) == 0,
            archive_read_open_filename(zip, url.path, 131072) == 0
        else { throw StudioError("无法读取这个 .sbe 文件") }
        var visited = Set<String>()
        while true {
            var entry: OpaquePointer?
            let status = archive_read_next_header(zip, &entry)
            if status == 1 { break }
            guard status == 0, let entry, let path = archive_entry_pathname(entry),
                archive_entry_is_encrypted(entry) == 0, visited.count < 4096
            else { throw StudioError("无效或加密的工程文件") }
            let name = String(cString: path)
            guard visited.insert(name).inserted else { throw StudioError("工程内包含重复路径") }
            if try visit(name, archive_entry_size(entry), zip) { break }
        }
    }
    private static func chunk(_ zip: OpaquePointer, _ count: Int) throws -> Data {
        var d = Data(count: count)
        let bytes = d.withUnsafeMutableBytes { archive_read_data(zip, $0.baseAddress, count) }
        guard bytes >= 0 && bytes <= count else { throw StudioError("工程文件内容损坏") }
        d.count = bytes
        return d
    }
    static func read(_ url: URL, into store: AssetStore) throws -> Portable {
        var metadata = Data()
        try readZIP(url) { path, size, zip in
            guard path == "project.json" else { return false }
            guard size > 0 && size <= maxManifest else { throw StudioError("工程描述文件大小无效") }
            while metadata.count < size {
                let data = try chunk(zip, min(131072, Int(size) - metadata.count))
                guard !data.isEmpty else { throw StudioError("工程描述文件不完整") }
                metadata.append(data)
            }
            return true
        }
        guard let object = try JSONSerialization.jsonObject(with: metadata) as? [String: Any],
            let name = object["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let json = object["document"] as? [String: Any]
        else { throw StudioError("工程中缺少名称或文档") }
        let publication = try Publication.decode(JSONSerialization.data(withJSONObject: json))
        var missing = publication.refs
        let totalSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var remaining = Int64(totalSize)
        try readZIP(url) { path, size, zip in
            guard path.hasPrefix("assets/") else { return false }
            let ref = AssetRef(String(path.dropFirst(7)))
            guard missing.contains(ref) else { return false }
            guard size > 0 && size <= remaining else { throw StudioError("工程媒体大小无效") }
            remaining -= size
            _ = try store.ingest(ext: (ref.asset as NSString).pathExtension, expected: ref, length: size) {
                try chunk(zip, 1024 * 1024)
            }
            missing.remove(ref)
            return false
        }
        guard missing.isEmpty else { throw StudioError("工程缺少 \(missing.count) 个素材") }
        try publication.film?.validateFiles(store)
        return Portable(name: name, publication: publication)
    }

    func write(_ url: URL, from store: AssetStore) throws {
        guard publication.refs.count < 4096 else { throw StudioError("工程素材过多，请分批导出页面。") }
        let meta: [String: Any] = [
            "name": name, "document": try JSONSerialization.jsonObject(with: publication.encoded()),
        ]
        let json = try JSONSerialization.data(withJSONObject: meta, options: .sortedKeys)
        guard json.count <= Self.maxManifest else { throw StudioError("工程描述文件过大") }
        try atomicOutput(url) { tmp in
            guard let zip = archive_write_new() else { throw StudioError("无法创建工程文件") }
            defer { archive_write_free(zip) }
            guard archive_write_set_format_zip(zip) == 0, archive_write_set_options(zip, "zip:compression=store") == 0,
                archive_write_open_filename(zip, tmp.path) == 0
            else { throw StudioError("无法写入工程压缩包") }
            func begin(_ name: String, _ size: Int64) throws {
                guard let e = archive_entry_new() else { throw StudioError("创建素材条目失败") }
                defer { archive_entry_free(e) }
                archive_entry_set_filetype(e, 0o100000)
                archive_entry_set_perm(e, 0o600)
                archive_entry_set_size(e, size)
                archive_entry_set_pathname(e, name)
                guard archive_write_header(zip, e) == 0 else { throw StudioError("写入工程条目失败") }
            }
            func append(_ data: Data) throws {
                let count = data.withUnsafeBytes { archive_write_data(zip, $0.baseAddress, $0.count) }
                guard count == data.count else { throw StudioError("写入素材失败，请检查剩余空间") }
            }
            try begin("project.json", Int64(json.count))
            try append(json)
            for ref in publication.refs.sorted(by: { $0.asset < $1.asset }) {
                let file = try FileHandle(forReadingFrom: store.url(ref))
                defer { try? file.close() }
                let length = try file.seekToEnd()
                try file.seek(toOffset: 0)
                try begin("assets/" + ref.asset, Int64(length))
                while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty {
                    try Task.checkCancellation()
                    try append(bytes)
                }
                guard try file.offset() == length else { throw StudioError("素材不完整") }
            }
            guard archive_write_close(zip) == 0 else { throw StudioError("保存工程失败") }
        }
    }
}

func atomicOutput(_ url: URL, write: (URL) throws -> Void) throws {
    let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID()).\(url.pathExtension)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try write(tmp)
    try Task.checkCancellation()
    guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

final class AssetStore: @unchecked Sendable {
    let directory: URL
    let decoded = ImageMemory()
    private let lock = NSLock()
    private var inserted = Set<String>()
    var hasNewFiles: Bool { lock.withLock { !inserted.isEmpty } }
    func takeNewFiles() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        let names = inserted
        inserted.removeAll()
        return names
    }
    init(_ directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    func url(_ ref: AssetRef) throws -> URL {
        guard ref.valid else { throw StudioError("素材名称无效") }
        return directory.appendingPathComponent(ref.asset)
    }
    func ingest(ext: String, expected: AssetRef? = nil, length: Int64? = nil, next: () throws -> Data) throws
        -> AssetRef
    {
        let tmp = directory.appendingPathComponent(".import-\(UUID())")
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else { throw StudioError("无法写入素材目录") }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let out = try FileHandle(forWritingTo: tmp)
        defer { try? out.close() }
        var digest = SHA256()
        var bytes: Int64 = 0
        while true {
            try Task.checkCancellation()
            let data = try next()
            if data.isEmpty { break }
            bytes += Int64(data.count)
            if let length, bytes > length { throw StudioError("素材大小超出工程记录") }
            digest.update(data: data)
            try out.write(contentsOf: data)
        }
        guard bytes > 0, bytes == (length ?? bytes) else { throw StudioError("素材文件不完整") }
        let ref = AssetRef(digest.finalize().map { String(format: "%02x", $0) }.joined() + "." + ext)
        guard expected == nil || ref == expected else { throw StudioError("工程素材校验失败") }
        let dest = try url(ref)
        try out.close()
        if !FileManager.default.fileExists(atPath: dest.path) {
            do {
                try FileManager.default.moveItem(at: tmp, to: dest)
                lock.lock()
                inserted.insert(ref.asset)
                lock.unlock()
            } catch { if !FileManager.default.fileExists(atPath: dest.path) { throw error } }
        }
        return ref
    }
    func put(_ file: URL, expected: AssetRef? = nil) throws -> AssetRef {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try ingest(ext: file.pathExtension.lowercased(), expected: expected) {
            try handle.read(upToCount: 1024 * 1024) ?? Data()
        }
    }
    func putPNG(_ data: Data) throws -> AssetRef {
        var sent = false
        return try ingest(ext: "png") {
            if sent { return Data() }
            sent = true
            return data
        }
    }
}

extension AssetStore {
    /// The staging directory is on this volume. Commit by renaming only new
    /// files so duplicate images remain shared and a failed batch can roll back.
    func accept(_ batch: StagedPages) throws {
        let fm = FileManager.default
        try lock.withLock {
            var moved = [URL]()
            do {
                for ref in Publication(pages: batch.pages).refs {
                    let destination = try url(ref)
                    if !fm.fileExists(atPath: destination.path) {
                        try fm.moveItem(at: batch.store.url(ref), to: destination)
                        moved.append(destination)
                    }
                }
                inserted.formUnion(moved.map(\.lastPathComponent))
            } catch {
                for file in moved { try? fm.removeItem(at: file) }
                throw error
            }
        }
    }
}
