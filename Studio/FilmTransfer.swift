import AppKit
import CryptoKit
import Foundation

extension CreatorPlatform {
    // Creator upload screens checked 2026-12-30. Recheck the active page
    // at handoff, including the actual file size, before assigning any File.
    var filmSeconds: Int { self == .douyin ? 10800 : 3600 }
    var filmMaximumBytes: Int64 { self == .douyin ? 64_000_000_000 : 12_000_000_000 }
    func filmIssue(_ plan: FilmPlan) -> String? {
        if plan.encodedLength > filmSeconds * FilmClock.rate {
            return title + "当前支持的最长时长为 \(filmSeconds / 3600) 小时。"
        }
        if plan.size.long > (self == .douyin ? 4096 : 8192) { return title + "不支持当前分辨率。" }
        return nil
    }
    var videoPage: String {
        switch self {
        case .douyin: "https://creator.douyin.com/creator-micro/content/upload?default-tab=1"
        case .kuaishou: "https://cp.kuaishou.com/article/publish/video?tabType=1"
        }
    }
}

/// The native host never accepts a path from the browser. Only a random
/// attempt inside an owned, leased directory may read the fixed master.
struct FilmTransfer: Sendable {
    struct Ticket: Codable {
        let platform: CreatorPlatform
        let token: UUID
        let expires: Date
        let width: Int
        let height: Int
        let seconds: Double
        let expected: Int64
    }
    struct Lease: Codable {
        let id: UUID
        let created: Date
        let expires: Date
    }
    struct Channel: Sendable {
        let platform: CreatorPlatform
        let folder: URL
        let token: UUID
        var url: URL {
            URL(
                string: platform.videoPage + "#mange-film-" + folder.deletingLastPathComponent().lastPathComponent + "/"
                    + token.uuidString)!
        }
        func file(_ item: String) -> URL { folder.appendingPathComponent(item) }
        func status(_ item: String) -> String? { try? String(contentsOf: file(item), encoding: .utf8) }
    }

    static let base = CreatorExport.root.appendingPathComponent("Film-v1", isDirectory: true)
    static let ttl: TimeInterval = 24 * 3600
    let id: UUID
    let folder: URL
    var movie: URL { folder.appendingPathComponent("master.mp4") }
    var activeFile: URL { folder.appendingPathComponent("activity") }
    var hasMovie: Bool { Self.regular(movie) }

    init(base: URL = base, now: Date = Date()) throws {
        id = UUID()
        folder = base.appendingPathComponent(id.uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard Self.directory(base) else { throw StudioError("视频任务目录无效。") }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let lease = Lease(id: id, created: now, expires: now.addingTimeInterval(Self.ttl))
        try JSONEncoder().encode(lease).write(to: folder.appendingPathComponent("lease"), options: .atomic)
        touch(now)
    }

    static func regular(_ url: URL) -> Bool {
        guard let value = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]) else {
            return false
        }
        return value.isRegularFile == true && value.isSymbolicLink != true
    }
    private static func directory(_ url: URL) -> Bool {
        guard let value = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]) else { return false }
        return value.isDirectory == true && value.isSymbolicLink != true
    }
    private static func owned(_ folder: URL) -> Lease? {
        let marker = folder.appendingPathComponent("lease")
        guard Self.directory(folder.deletingLastPathComponent()), Self.directory(folder), regular(marker),
            let bytes = try? Data(contentsOf: marker), bytes.count < 2048,
            let lease = try? JSONDecoder().decode(Lease.self, from: bytes),
            folder.lastPathComponent == lease.id.uuidString
        else { return nil }
        return lease
    }
    func touch(_ now: Date = Date()) {
        try? Data(String(now.timeIntervalSince1970).utf8).write(to: activeFile, options: .atomic)
    }
    func release() { try? FileManager.default.removeItem(at: activeFile) }
    func discard() {
        guard Self.owned(folder)?.id == id else { return }
        do { try FileManager.default.removeItem(at: folder) } catch {
            release()
            try? Data().write(to: folder.appendingPathComponent("discard"))
            NSLog("视频任务清理失败，将在下次扫描重试。")
        }
    }
    static func sweep(base: URL = base, now: Date = Date()) {
        let fm = FileManager.default
        guard directory(base), let paths = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else {
            return
        }
        for folder in paths {
            guard let lease = owned(folder), lease.expires <= now || regular(folder.appendingPathComponent("discard"))
            else { continue }
            let activity = folder.appendingPathComponent("activity")
            if regular(activity), let bytes = try? String(contentsOf: activity, encoding: .utf8),
                let time = Double(bytes), now.timeIntervalSince1970 - time < 180
            {
                continue
            }
            do { try fm.removeItem(at: folder) } catch { NSLog("视频缓存仍被占用，下次重试清理。") }
        }
    }
    func prepare(_ selected: Set<CreatorPlatform>, plan: FilmPlan) throws -> [Channel] {
        guard let lease = Self.owned(folder), lease.expires > Date() else {
            throw StudioError("本次成片的重试期限已过，请重新导出。")
        }
        touch()
        return try CreatorPlatform.allCases.filter(selected.contains).map { site in
            let token = UUID()
            let dir = folder.appendingPathComponent(token.uuidString, isDirectory: true)
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            let ticket = Ticket(
                platform: site, token: token, expires: Date().addingTimeInterval(90),
                width: Int(plan.size.width), height: Int(plan.size.height),
                seconds: FilmClock.seconds(plan.duration), expected: plan.estimatedBytes)
            try JSONEncoder().encode(ticket).write(to: dir.appendingPathComponent("ready"), options: .atomic)
            return Channel(platform: site, folder: dir, token: token)
        }
    }
    @MainActor static func open(_ channels: [Channel]) async throws {
        guard !channels.isEmpty else { return }
        let workspace = NSWorkspace.shared
        guard let chrome = workspace.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            throw StudioError("请安装 Chrome 并加载漫格扩展，或保存 MP4 后手动上传。")
        }
        try CreatorHost.register(video: true)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        _ = try await workspace.open(channels.map(\.url), withApplicationAt: chrome, configuration: config)
    }

    static func claim(_ request: String, base: URL) throws -> (Channel, Ticket) {
        let parts = request.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "film", let site = CreatorPlatform(rawValue: String(parts[1])),
            let job = UUID(uuidString: String(parts[2])), let token = UUID(uuidString: String(parts[3]))
        else { throw StudioError("无效的视频任务。") }
        let root = base.appendingPathComponent(job.uuidString, isDirectory: true)
        let channel = Channel(
            platform: site, folder: root.appendingPathComponent(token.uuidString, isDirectory: true), token: token)
        let ready = channel.file("ready")
        guard let lease = owned(root), lease.expires > Date(), directory(channel.folder), regular(ready),
            !regular(channel.file("cancel")),
            let ticket = try? JSONDecoder().decode(Ticket.self, from: Data(contentsOf: ready)),
            ticket.token == token, ticket.platform == site, ticket.expires > Date()
        else {
            throw StudioError("视频票据已过期或与平台不匹配。")
        }
        try FileManager.default.moveItem(at: ready, to: channel.file("claimed"))
        return (channel, ticket)
    }

    static func serve(_ request: String, input: FileHandle, output: FileHandle, base: URL) throws {
        let (channel, ticket) = try claim(request, base: base)
        let parent = channel.folder.deletingLastPathComponent()
        let movie = parent.appendingPathComponent("master.mp4")
        var result = "连接已断开，请先到网页核对结果，避免重复上传。"
        defer { try? Data(result.utf8).write(to: channel.file("result"), options: .atomic) }
        func receive() throws -> String {
            let command = try CreatorHost.read(input)
            if command.hasPrefix("error/") {
                result = String(command.dropFirst(6).prefix(180))
                throw StudioError(result)
            }
            guard regular(channel.file("claimed")), !regular(channel.file("cancel")) else { throw CancellationError() }
            return command
        }
        func state(_ name: String) throws { try Data(name.utf8).write(to: channel.file("state"), options: .atomic) }
        try CreatorHost.write(
            [
                "protocolVersion": 1, "kind": "video", "duration": ticket.seconds,
                "width": ticket.width, "height": ticket.height, "fps": FilmClock.fps, "estimate": ticket.expected,
            ], to: output)
        guard try receive() == "ready/1" else { throw StudioError("扩展版本不兼容。") }
        try state("已连接")
        while !regular(channel.file("deliver")) {
            try CreatorHost.write(["waiting": true], to: output)
            guard try receive() == "poll" else { throw StudioError("错误的视频握手。") }
        }
        guard regular(movie), let size = try movie.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size > 0, size <= ticket.platform.filmMaximumBytes
        else {
            result = "文件不可用或超过平台大小限制，请降低码率。"
            throw StudioError(result)
        }
        let file = try FileHandle(forReadingFrom: movie)
        defer { try? file.close() }
        let name = "Manga-" + ticket.token.uuidString.prefix(8) + ".mp4"
        try CreatorHost.write(["size": size, "name": String(name)], to: output)
        var offset = 0
        var sequence = 0
        var chain = SHA256()
        var last = Date.distantPast
        while offset < size {
            try autoreleasepool {
                guard try receive() == "next/\(sequence)" else { throw StudioError("分块顺序不一致。") }
                guard let bytes = try file.read(upToCount: min(CreatorHost.chunkSize, size - offset)), !bytes.isEmpty
                else { throw StudioError("成片不完整。") }
                chain.update(data: Data(SHA256.hash(data: bytes)))
                offset += bytes.count
                try CreatorHost.write(
                    ["index": sequence, "bytes": bytes.base64EncodedString(), "last": offset == size],
                    to: output)
                sequence += 1
                if Date().timeIntervalSince(last) > 0.4 {
                    try state("传输中 \(offset * 100 / size)%")
                    last = Date()
                }
            }
        }
        let digest = Data(chain.finalize()).base64EncodedString()
        guard try receive() == "verify/\(offset)/\(digest)" else { throw StudioError("视频完整性检查失败。") }
        try file.close()
        try state("文件已交接")
        try CreatorHost.write(["send": true], to: output)
        while true {
            let command = try receive()
            if command == "done" {
                result = "ok"
                break
            }
            guard command.hasPrefix("status/") else { throw StudioError("视频进度无效。") }
            try state(String(command.dropFirst(7).prefix(64)))
            try CreatorHost.write(["active": true], to: output)
        }
    }
}
