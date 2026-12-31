import AppKit
import CryptoKit

enum CreatorPlatform: String, CaseIterable, Codable {
    case douyin, kuaishou

    var title: String { self == .douyin ? "抖音" : "快手" }
    var maxCount: Int { self == .douyin ? 35 : 31 }
    var maxMB: Int { self == .douyin ? 50 : 15 }
    var uploadPage: String {
        switch self {
        case .douyin: "https://creator.douyin.com/creator-micro/content/upload?default-tab=3"
        case .kuaishou: "https://cp.kuaishou.com/article/publish/video?tabType=2"
        }
    }

    func issue(count: Int, format: OutputFormat, includesMovies: Bool) -> String? {
        if includesMovies { return "图文不能包含视频页，请排除视频或只选择一个视频页导出静帧。" }
        if format == .movie { return "图文需要图片格式，请改选 PNG、JPEG 或 WebP。" }
        if !(1...maxCount).contains(count) { return "\(title)图文每次支持 1 至 \(maxCount) 张图片。" }
        return nil
    }
}

/// Only the rendered images enter this private, single-use directory. The URL
/// sent to Chrome contains a random ticket, never an image or filesystem path.
struct CreatorExport {
    static let root = URL.cachesDirectory.appending(path: "MangaStudio/CreatorExports", directoryHint: .isDirectory)
    let folder: URL
    let platforms: [CreatorPlatform]
    let count: Int
    let format: OutputFormat

    struct Ticket: Codable {
        let platform: CreatorPlatform
        let count: Int
        let ext: String
        let expires: Date
    }

    init(platforms: Set<CreatorPlatform>, count: Int, format: OutputFormat, root: URL = root) {
        self.platforms = CreatorPlatform.allCases.filter(platforms.contains)
        self.count = count
        self.format = format
        folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    var urls: [URL] { platforms.map { URL(string: $0.uploadPage + "#mange-" + folder.lastPathComponent)! } }
    func channel(_ platform: CreatorPlatform) -> URL { folder.appendingPathComponent(platform.rawValue) }
    var names: String { platforms.map(\.title).joined(separator: "、") }
    func remove() { try? FileManager.default.removeItem(at: folder) }

    func prepare(
        current: Renderer, batch: Publication?, style: FrameDesign, quality: CGFloat,
        provider: PageResourceProvider? = nil, pageNumbers: [UUID: Int] = [:], singlePage: PublicationPage? = nil,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        guard !platforms.isEmpty else { throw StudioError("请至少选择一个平台。") }
        try Task.checkCancellation()
        for platform in platforms {
            if let message = platform.issue(count: count, format: format,
                includesMovies: batch?.pages.contains { !$0.artwork.videos.isEmpty } == true) {
                let bad =
                    batch?.pages.firstIndex { !$0.artwork.videos.isEmpty }
                    ?? (count > platform.maxCount ? platform.maxCount : 0)
                let number =
                    batch.flatMap { $0.pages.indices.contains(bad) ? pageNumbers[$0.pages[bad].id] : nil }
                    ?? singlePage.flatMap { pageNumbers[$0.id] } ?? bad + 1
                throw StudioError("输出第 \(bad + 1) 张（原第 \(number) 页） · \(message)")
            }
        }
        guard count == (batch?.pages.count ?? 1) else { throw StudioError("导出页数不匹配。") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var succeeded = false
        defer { if !succeeded { remove() } }
        if count > 4 { provider?.store.decoded.trimIdleOriginals() }
        let pages = batch?.pages ?? [singlePage ?? PublicationPage(current.doc)]
        try await BatchExport.eachPage(pages, style: style, progress: progress) { i, page in
            try Task.checkCancellation()
            let number = pageNumbers[page.id] ?? i + 1
            do {
                let bank = try await current.sources.originals(for: page, number: number, provider: provider)
                try autoreleasepool {
                    let renderer = Renderer(
                        doc: page.artwork, sources: bank, frames: batch == nil ? current.frames : [:])
                    let file = folder.appendingPathComponent("\(i + 1).\(format.ext)")
                    try style.writeImage(renderer, format: format, quality: quality, to: file)
                    guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                        throw StudioError("无法确认导出文件大小")
                    }
                    if let platform = platforms.first(where: { size > $0.maxMB * 1_000_000 }) {
                        throw StudioError("超过\(platform.title)的 \(platform.maxMB) MB 限制，请减小尺寸或改用 JPEG。")
                    }
                }
            } catch is CancellationError { throw CancellationError() } catch {
                throw StudioError("输出第 \(i + 1) 张（原第 \(number) 页）失败。\n\(error.localizedDescription)")
            }
        }
        try Task.checkCancellation()
        for platform in platforms {
            let ticket = Ticket(platform: platform, count: count, ext: format.ext, expires: Date().addingTimeInterval(30))
            try FileManager.default.createDirectory(at: channel(platform), withIntermediateDirectories: false)
            try JSONEncoder().encode(ticket).write(to: channel(platform).appendingPathComponent("ready"), options: .atomic)
        }
        try Task.checkCancellation()
        succeeded = true
    }

    @MainActor func send(phase: (String) -> Void, confirmed: (CreatorPlatform) -> Void) async throws {
        let workspace = NSWorkspace.shared
        guard let chrome = workspace.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            throw StudioError("请先安装 Google Chrome 并加载漫格扩展。")
        }
        try CreatorHost.register()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        phase("正在连接 Chrome 扩展…")
        _ = try await workspace.open(urls, withApplicationAt: chrome, configuration: configuration)
        try await waitForResults(phase: phase, confirmed: confirmed)
    }

    @MainActor func waitForResults(phase: (String) -> Void, confirmed: (CreatorPlatform) -> Void) async throws {
        let start = ContinuousClock.now
        var pending = Set(platforms)
        var errors = [String]()
        var completed = [String]()
        while !pending.isEmpty {
            try Task.checkCancellation()
            let elapsed = start.duration(to: .now)
            var summary = [String]()
            for site in platforms where pending.contains(site) {
                let dir = channel(site)
                let connected = FileManager.default.fileExists(atPath: dir.appendingPathComponent("claimed").path)
                if let result = try? String(contentsOf: dir.appendingPathComponent("result"), encoding: .utf8) {
                    if result == "ok" {
                        completed.append(site.title)
                        confirmed(site)
                    } else {
                        errors.append(site.title + "：" + result)
                    }
                } else if !connected && elapsed > .seconds(20) {
                    errors.append(site.title + "未连接。请加载或更新 Chrome 扩展并允许访问该平台。")
                } else if elapsed > .seconds(210) {
                    errors.append(site.title + "未返回结果，请先到网页核对。")
                } else {
                    summary.append(site.title + (connected ? "导入中…" : "连接中…"))
                    continue
                }
                pending.remove(site)
            }
            if !pending.isEmpty {
                phase((completed.map { $0 + "已导入" } + summary).joined(separator: "　"))
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        if !errors.isEmpty {
            let done = completed.isEmpty ? "" : completed.joined(separator: "、") + "已导入并取消勾选。"
            throw StudioError(done + errors.joined(separator: " "))
        }
    }
}

/// Chrome starts the same executable in pipe-only mode, before SwiftUI or the
/// library is initialized. Chrome's native messaging limit is 1 MiB per reply.
enum CreatorHost {
    static let name = "local.mangastudio.creator"
    static let chunkSize = 512 * 1024

    static var extensionFolders: [URL] {
        guard let bundled = Bundle.main.url(forResource: "DouyinImport", withExtension: nil) else { return [] }
        // A developer may already have the unpacked workspace copy loaded.
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DouyinImport", isDirectory: true)
        let fm = FileManager.default
        let files = ["manifest.json", "handoff.js", "open.js", "upload.js", "video.js", "video-input.js", "import.js", "import.html"]
        let matches = files.allSatisfy {
            fm.contentsEqual(atPath: source.appendingPathComponent($0).path,
                             andPath: bundled.appendingPathComponent($0).path)
        }
        return matches ? [source, bundled] : [bundled]
    }

    // Chrome derives an unpacked extension's ID from its absolute install path.
    static func origin(_ folder: URL) -> String {
        let digest = SHA256.hash(data: Data(folder.standardizedFileURL.path.utf8))
        let alphabet = Array("abcdefghijklmnop")
        let id = digest.prefix(16).flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] }
        return "chrome-extension://" + String(id) + "/"
    }

    static func register(video: Bool = false) throws {
        let name = video ? "local.mangastudio.film" : Self.name
        let origins = extensionFolders.map(origin)
        guard !origins.isEmpty, let executable = Bundle.main.executableURL else {
            throw StudioError("未找到随漫格安装的 Chrome 扩展。")
        }
        let hosts = URL.applicationSupportDirectory.appendingPathComponent("Google/Chrome/NativeMessagingHosts")
        try FileManager.default.createDirectory(at: hosts, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "name": name, "description": video ? "漫格视频导入" : "漫格图文导入", "path": executable.path,
            "type": "stdio", "allowed_origins": origins
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        try data.write(to: hosts.appendingPathComponent(name + ".json"), options: .atomic)
    }

    static func read(_ handle: FileHandle) throws -> String {
        func exact(_ size: Int) throws -> Data {
            var data = Data()
            while data.count < size {
                guard let part = try handle.read(upToCount: size - data.count), !part.isEmpty else {
                    throw StudioError("Chrome 已断开连接。")
                }
                data.append(part)
            }
            return data
        }
        let length = try exact(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        guard (1...1024).contains(length) else { throw StudioError("扩展消息无效。") }
        return try JSONDecoder().decode(String.self, from: exact(Int(length)))
    }

    static func write(_ message: [String: Any], to handle: FileHandle) throws {
        let bytes = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
        var length = UInt32(bytes.count)
        try handle.write(contentsOf: withUnsafeBytes(of: &length) { Data($0) })
        try handle.write(contentsOf: bytes)
    }

    static func claim(_ request: String, root: URL) throws -> (URL, CreatorExport.Ticket) {
        let parts = request.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let site = CreatorPlatform(rawValue: String(parts[0])),
            let id = UUID(uuidString: String(parts[1])) else {
            throw StudioError("无效的导出编号。")
        }
        let folder = root.appendingPathComponent(id.uuidString).appendingPathComponent(site.rawValue)
        let ready = folder.appendingPathComponent("ready")
        let ticket = try JSONDecoder().decode(CreatorExport.Ticket.self, from: Data(contentsOf: ready))
        guard ticket.platform == site, ticket.expires > Date(),
            (1...ticket.platform.maxCount).contains(ticket.count), ["jpg", "png", "webp"].contains(ticket.ext)
        else { throw StudioError("导出任务已过期或目标不符。") }
        try FileManager.default.moveItem(at: ready, to: folder.appendingPathComponent("claimed"))
        return (folder, ticket)
    }

    static func serve(input: FileHandle = .standardInput, output: FileHandle = .standardOutput,
                      root: URL = CreatorExport.root) throws {
        let request = try read(input)
        if request.hasPrefix("film/") {
            try FilmTransfer.serve(request, input: input, output: output,
                                   base: root.appendingPathComponent("Film-v1", isDirectory: true))
            return
        }
        let (folder, ticket) = try claim(request, root: root)
        let result = folder.appendingPathComponent("result")
        var status = "Chrome 扩展已断开，请先检查创作页面，避免重复上传。"
        defer { try? Data(status.utf8).write(to: result, options: .atomic) }
        func expect(_ command: String) throws {
            let message = try read(input)
            if message.hasPrefix("error/") { status = String(message.dropFirst(6)) }
            guard message == command else { throw StudioError(status) }
        }
        try write(["count": ticket.count, "ext": ticket.ext], to: output)
        for index in 1...ticket.count {
            let url = folder.deletingLastPathComponent().appendingPathComponent("\(index).\(ticket.ext)")
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
                (1...ticket.platform.maxMB * 1_000_000).contains(size) else { throw StudioError("图片无效。") }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var remaining = size
            while remaining > 0 {
                try expect("next")
                guard let bytes = try file.read(upToCount: min(chunkSize, remaining)), !bytes.isEmpty else {
                    throw StudioError("读取图片失败。")
                }
                remaining -= bytes.count
                try write(["bytes": bytes.base64EncodedString(), "last": remaining == 0], to: output)
            }
        }
        try expect("send")
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try write(["send": true], to: output)
        try expect("done")
        status = "ok"
    }
}
