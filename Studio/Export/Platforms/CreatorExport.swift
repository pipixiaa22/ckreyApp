import AppKit
import CryptoKit

enum CreatorBrowser: String, CaseIterable {
    case chrome = "Chrome", edge = "Edge", brave = "Brave", arc = "Arc", chromium = "Chromium"
    static let preference = "creator-export-browser"
    var bundleID: String {
        switch self {
        case .chrome: "com.google.Chrome"
        case .edge: "com.microsoft.edgemac"
        case .brave: "com.brave.Browser"
        case .arc: "company.thebrowser.Browser"
        case .chromium: "org.chromium.Chromium"
        }
    }
    func hosts(in support: URL) -> URL {
        let profile: String
        switch self {
        case .chrome, .arc: profile = "Google/Chrome"
        case .edge: profile = "Microsoft Edge"
        case .brave: profile = "BraveSoftware/Brave-Browser"
        case .chromium: profile = "Chromium"
        }
        return support.appendingPathComponent(profile + "/NativeMessagingHosts", isDirectory: true)
    }

    @MainActor static var installed: [CreatorBrowser] {
        allCases.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
    }
    static func select(_ name: String?, from available: [CreatorBrowser]) -> CreatorBrowser? {
        if let name, let choice = CreatorBrowser(rawValue: name), available.contains(choice) { return choice }
        return allCases.first(where: available.contains)
    }
    @MainActor static func open(_ urls: [URL], video: Bool) async throws {
        let name = UserDefaults.standard.string(forKey: preference)
        guard let browser = select(name, from: installed),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) else {
            throw StudioError("请安装 Chrome、Edge、Brave、Arc 或 Chromium 并加载漫格扩展，或保存后手动上传。")
        }
        try await Task.detached {
            try CreatorHost.register(browser: browser, video: video)
        }.value
        try Task.checkCancellation()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        _ = try await NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: config)
    }
}

enum CreatorPlatform: String, CaseIterable, Codable {
    case douyin, kuaishou

    var title: String { self == .douyin ? "抖音" : "快手" }
    var maxCount: Int { self == .douyin ? 35 : 31 }
    var descriptionLimit: Int { self == .douyin ? 1000 : 500 }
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

/// Export-only fields. The schedule is an absolute instant, rounded to the
/// minute shown in the Mac's date picker. Never store draft text in defaults.
struct CreatorPost: Codable, Equatable {
    var title = ""
    var text = ""
    var scheduledAt: Int64?

    // Seed only a new export sheet. Clearing the text or switching platforms
    // must not insert the topics again, including during a partial retry.
    static let newDraft = Self(text: "#原创剧情 #二次元漫画 ")
    static let douyinDelay: ClosedRange<TimeInterval> = 7200...1_209_600

    static func minute(_ date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970 / 60)) * 60
    }

    func fields(for site: CreatorPlatform) -> Self? {
        let heading = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep the space that completes the last hashtag in the web editor.
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
        if heading.isEmpty && body.isEmpty && scheduledAt == nil { return nil }
        switch site {
        case .douyin:
            return Self(title: heading, text: body, scheduledAt: scheduledAt)
        case .kuaishou:
            let combined = [heading, body].filter { !$0.isEmpty }.joined(separator: "\n")
            return Self(text: combined, scheduledAt: scheduledAt)
        }
    }

    func descriptionCount(for site: CreatorPlatform) -> Int {
        fields(for: site)?.text.utf16.count ?? 0
    }

    func issue(for sites: Set<CreatorPlatform>, now: Date = Date()) -> String? {
        if sites.contains(.douyin) && title.utf16.count > 20 { return "抖音标题最多 20 字。" }
        for site in CreatorPlatform.allCases where sites.contains(site) {
            if descriptionCount(for: site) > site.descriptionLimit {
                return site == .kuaishou ? "快手的标题、换行和描述合计最多 500 字。" : "抖音作品描述最多 1000 字。"
            }
        }
        if let scheduledAt {
            let delay = Double(scheduledAt) - now.timeIntervalSince1970
            if delay <= 0 || scheduledAt % 60 != 0 { return "请选择晚于当前时间的发布时刻。" }
            if sites.contains(.douyin) && !Self.douyinDelay.contains(delay) {
                return "抖音定时发布需在 2 小时后、14 天内。"
            }
        }
        return nil
    }
}

/// Snapshot the selected file once. Both sites receive the same independent
/// JPEG, without file paths, source metadata or a change to the page count.
struct CreatorCover: Sendable {
    let name: String
    let preview: CGImage
    let jpeg: Data

    init(_ url: URL) throws {
        let image = try Raster.load(url, maximum: 2048)
        let bounds = CGRect(origin: .zero, size: image.size)
        let flat = try Raster.make(image.size) { c in
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            c.fill(bounds)
            c.picture(image, in: bounds)
        }
        name = url.lastPathComponent
        preview = flat
        jpeg = try flat.encoded(.jpeg, quality: 0.9)
    }
}

/// Only a random ticket travels in the URL. Caption and time stay in the
/// private batch directory until the extension confirms the image count.
struct CreatorExport {
    static let root = URL.cachesDirectory.appending(path: "MangaStudio/CreatorExports", directoryHint: .isDirectory)
    let folder: URL
    let platforms: [CreatorPlatform]
    let count: Int
    let format: OutputFormat
    let post: CreatorPost
    let cover: CreatorCover?

    struct Original: Sendable {
        let site: CreatorPlatform
        let pages: Publication
        let style: FrameDesign
    }

    struct Ticket: Codable {
        let platform: CreatorPlatform
        let count: Int
        let ext: String
        let expires: Date
        var post: CreatorPost?
        var separateImages: Bool?
        var hasCover: Bool?

        func image(_ index: Int, in channel: URL) -> URL {
            let base = separateImages == true ? channel : channel.deletingLastPathComponent()
            return base.appendingPathComponent("\(index).\(ext)")
        }
    }

    init(platforms: Set<CreatorPlatform>, count: Int, format: OutputFormat, post: CreatorPost = .init(),
         cover: CreatorCover? = nil, root: URL = root) {
        self.cover = cover
        self.post = post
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
        alternate: Original? = nil, progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        guard !platforms.isEmpty else { throw StudioError("请至少选择一个平台。") }
        try Task.checkCancellation()
        if let issue = post.issue(for: Set(platforms)) { throw StudioError(issue) }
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
        try cover?.jpeg.write(to: folder.appendingPathComponent("cover.jpg"), options: .atomic)
        if count > 4 { provider?.store.decoded.trimIdleOriginals() }
        let pages = batch?.pages ?? [singlePage ?? PublicationPage(current.doc)]
        if let alternate {
            guard platforms.count == 2, platforms.contains(alternate.site),
                  alternate.pages.pages.map(\.id) == pages.map(\.id) else {
                throw StudioError("中英文导出平台或页面顺序不匹配。")
            }
        }
        for platform in platforms {
            try FileManager.default.createDirectory(at: channel(platform), withIntermediateDirectories: false)
        }
        try await BatchExport.eachPage(pages, style: style, progress: progress) { i, page in
            try Task.checkCancellation()
            let number = pageNumbers[page.id] ?? i + 1
            do {
                let bank = try await current.sources.originals(for: page, number: number, provider: provider)
                func encode(_ art: Artwork, _ design: FrameDesign, for targets: [CreatorPlatform], to directory: URL) throws {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        let renderer = Renderer(doc: art, sources: bank, frames: batch == nil ? current.frames : [:])
                        let file = directory.appendingPathComponent("\(i + 1).\(format.ext)")
                        try design.writeImage(renderer, format: format, quality: quality, to: file)
                        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                            throw StudioError("无法确认导出文件大小")
                        }
                        if let platform = targets.first(where: { size > $0.maxMB * 1_000_000 }) {
                            throw StudioError("超过\(platform.title)的 \(platform.maxMB) MB 限制，请减小尺寸或改用 JPEG。")
                        }
                    }
                }
                if let alternate {
                    for site in platforms {
                        let original = site == alternate.site
                        try encode(original ? alternate.pages.pages[i].artwork : page.artwork,
                                   original ? alternate.style : style, for: [site], to: channel(site))
                    }
                } else {
                    try encode(page.artwork, style, for: platforms, to: folder)
                }
            } catch is CancellationError { throw CancellationError() } catch {
                throw StudioError("输出第 \(i + 1) 张（原第 \(number) 页）失败。\n\(error.localizedDescription)")
            }
        }
        try Task.checkCancellation()
        if let issue = post.issue(for: Set(platforms)) { throw StudioError(issue) }
        for platform in platforms {
            let ticket = Ticket(platform: platform, count: count, ext: format.ext, expires: Date().addingTimeInterval(30),
                                post: post.fields(for: platform) ?? (cover == nil ? nil : CreatorPost()),
                                separateImages: alternate == nil ? nil : true, hasCover: cover == nil ? nil : true)
            try JSONEncoder().encode(ticket).write(to: channel(platform).appendingPathComponent("ready"), options: .atomic)
        }
        try Task.checkCancellation()
        succeeded = true
    }

    @MainActor func send(phase: (String) -> Void, confirmed: (CreatorPlatform) -> Void) async throws {
        phase("正在连接浏览器扩展…")
        try await CreatorBrowser.open(urls, video: false)
        try await waitForResults(phase: phase, confirmed: confirmed)
    }

    @MainActor func waitForResults(phase: (String) -> Void, confirmed: (CreatorPlatform) -> Void) async throws {
        let start = ContinuousClock.now
        var pending = Set(platforms)
        var errors = [String]()
        var completed = [String]()
        var disconnected = [String]()
        while !pending.isEmpty {
            try Task.checkCancellation()
            let elapsed = start.duration(to: .now)
            var summary = [String]()
            for site in platforms where pending.contains(site) {
                let dir = channel(site)
                let connected = FileManager.default.fileExists(atPath: dir.appendingPathComponent("claimed").path)
                if let result = try? String(contentsOf: dir.appendingPathComponent("result"), encoding: .utf8) {
                    if result.hasPrefix("manual/") {
                        confirmed(site)
                        errors.append(site.title + "图片已导入，" + String(result.dropFirst(7)))
                    } else if result == "ok" {
                        completed.append(site.title)
                        confirmed(site)
                    } else {
                        errors.append(site.title + "：" + result)
                    }
                } else if !connected && elapsed > .seconds(20) {
                    disconnected.append(site.title)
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
        if !disconnected.isEmpty {
            errors.append(disconnected.joined(separator: "、") + "未连接。请检查网站权限。旧版扩展需从「浏览器扩展」所示目录重新加载一次。")
        }
        if !errors.isEmpty {
            let done = completed.isEmpty ? "" : completed.joined(separator: "、") + "已导入并取消勾选。"
            throw StudioError(done + errors.joined(separator: " "))
        }
    }
}

/// Chrome remembers the absolute directory of an unpacked extension even
/// when its manifest key pins the ID. Keep that directory outside the app.
enum CreatorExtension {
    static let origin = "chrome-extension://fmbpemildnomkandbglmfnkhlomkbfgb/"
    static let bundled = Bundle.main.url(forResource: "DouyinImport", withExtension: nil)
    private static let lock = NSLock()

    private struct Manifest: Decodable {
        let key: Data
        let version: String
    }

    private static func version(at folder: URL) throws -> ReleaseVersion {
        let file = folder.appendingPathComponent("manifest.json")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: file))
        let alphabet = Array("abcdefghijklmnop")
        let id = SHA256.hash(data: manifest.key).prefix(16).flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] }
        guard "chrome-extension://" + String(id) + "/" == origin, let version = ReleaseVersion(manifest.version)
        else { throw StudioError("漫格浏览器扩展的标识或版本无效。") }
        return version
    }

    static func folder(in support: URL) -> URL {
        support.appendingPathComponent("MangaStudio/BrowserExtension/DouyinImport", isDirectory: true)
    }

    // Stage a complete version alongside the live folder. An older app
    // launched side by side must never roll back a newer extension.
    static func install(support: URL = .applicationSupportDirectory, bundled: URL? = bundled) throws -> URL {
        guard let bundled else { throw StudioError("未找到随漫格安装的浏览器扩展。") }
        let fm = FileManager.default
        let target = folder(in: support)
        return try lock.withLock {
            let incoming = try version(at: bundled)
            let exists = fm.fileExists(atPath: target.path)
            if exists {
                let installed = try version(at: target)
                if installed > incoming || (installed == incoming && fm.contentsEqual(atPath: bundled.path, andPath: target.path)) {
                    return target
                }
            }
            let parent = target.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let staged = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: staged) }
            try fm.copyItem(at: bundled, to: staged)
            if exists {
                _ = try fm.replaceItemAt(target, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: target)
            }
            return target
        }
    }

    @MainActor static func reveal() async throws {
        let folder = try await Task.detached { try install() }.value
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}

/// Chrome starts the same executable in pipe-only mode, before SwiftUI or the
/// library is initialized. Chrome's native messaging limit is 1 MiB per reply.
enum CreatorHost {
    static let name = "local.mangastudio.creator"
    static let chunkSize = 512 * 1024

    static func register(browser: CreatorBrowser, video: Bool, support: URL = .applicationSupportDirectory,
                         bundled: URL? = CreatorExtension.bundled, executable: URL? = Bundle.main.executableURL) throws {
        let name = video ? "local.mangastudio.film" : Self.name
        guard let executable else { throw StudioError("未找到漫格应用。") }
        _ = try CreatorExtension.install(support: support, bundled: bundled)
        let hosts = browser.hosts(in: support)
        try FileManager.default.createDirectory(at: hosts, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "name": name, "description": video ? "漫格视频导入" : "漫格图文导入", "path": executable.path,
            "type": "stdio", "allowed_origins": [CreatorExtension.origin]
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        try data.write(to: hosts.appendingPathComponent(name + ".json"), options: .atomic)
    }

    static func read(_ handle: FileHandle) throws -> String {
        func exact(_ size: Int) throws -> Data {
            var data = Data()
            while data.count < size {
                guard let part = try handle.read(upToCount: size - data.count), !part.isEmpty else {
                    throw StudioError("浏览器已断开连接。")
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
        var status = "浏览器扩展已断开，请先检查创作页面，避免重复上传。"
        defer { try? Data(status.utf8).write(to: result, options: .atomic) }
        func expect(_ command: String) throws {
            let message = try read(input)
            if message.hasPrefix("error/") { status = String(message.dropFirst(6)) }
            guard message == command else { throw StudioError(status) }
        }
        try write(["count": ticket.count, "ext": ticket.ext, "hasPost": ticket.post != nil], to: output)
        func stream(_ url: URL, command: String) throws {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
                (1...ticket.platform.maxMB * 1_000_000).contains(size) else { throw StudioError("图片无效。") }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var remaining = size
            while remaining > 0 {
                try expect(command)
                guard let bytes = try file.read(upToCount: min(chunkSize, remaining)), !bytes.isEmpty else {
                    throw StudioError("读取图片失败。")
                }
                remaining -= bytes.count
                try write(["bytes": bytes.base64EncodedString(), "last": remaining == 0], to: output)
            }
        }
        for index in 1...ticket.count {
            try stream(ticket.image(index, in: folder), command: "next")
        }
        try expect("send")
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try write(["send": true], to: output)
        if let post = ticket.post {
            let command = try read(input)
            if command.hasPrefix("error/") { status = String(command.dropFirst(6)); return }
            // An older worker can finish the images before it refreshes.
            if command == "done" {
                status = "manual/扩展尚未更新，请在网页补填发布信息。"
                return
            }
            guard command == "post", FileManager.default.fileExists(atPath: folder.path) else { return }
            status = "manual/请在网页核对发布信息。"
            let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(post))
            try write(["post": fields, "hasCover": ticket.hasCover == true], to: output)
            if ticket.hasCover == true {
                status = "manual/请核对封面和发布信息，若扩展未更新请重新加载。"
                try stream(folder.deletingLastPathComponent().appendingPathComponent("cover.jpg"), command: "cover")
            }
            let receipt = try read(input)
            if receipt.hasPrefix("manual/") { status = receipt; return }
            guard receipt == "filled" else { return }
        } else {
            try expect("done")
        }
        status = "ok"
    }
}
