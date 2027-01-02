import AppKit
import Combine
import Foundation

/// Release tags use the marketing version, not the independent project format
/// or the internal build counter. In particular 1.5 == 1.5.0 and 1.10 > 1.9.
struct ReleaseVersion: Comparable {
    private let numbers: [Int]

    init?(_ tag: String) {
        let value = tag.first == "v" || tag.first == "V" ? tag.dropFirst() : tag[...]
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(fields.count) else { return nil }
        var parts = [Int]()
        for field in fields {
            guard field.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(field) else { return nil }
            parts.append(n)
        }
        numbers = parts + Array(repeating: 0, count: 3 - parts.count)
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
}

struct StudioRelease: Equatable, Identifiable {
    static let repository = "pipixiaa22/ckreyApp"
    static let homepage = URL(string: "https://github.com/\(repository)")!
    static let help = URL(string: "#readme", relativeTo: homepage)!.absoluteURL
    static let issues = homepage.appending(path: "issues")
    static let releases = homepage.appending(path: "releases")
    static let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!

    let version: String
    var id: String { version }
    let page: URL
    let download: URL?
    let size: Int64?
    let notes: String

    private struct Response: Decodable {
        struct Asset: Decodable {
            let name: String
            let state: String
            let size: Int64
            let browser_download_url: URL
        }
        let tag_name: String
        let draft, prerelease: Bool
        let body: String?
        let assets: [Asset]
    }

    enum Architecture: String {
        case arm64, x86_64

        #if arch(arm64)
        static let current = Self.arm64
        #else
        static let current = Self.x86_64
        #endif
    }

    static func parse(_ data: Data, architecture: Architecture = .current) throws -> Self {
        guard let item = try? JSONDecoder().decode(Response.self, from: data),
              !item.draft, !item.prerelease, ReleaseVersion(item.tag_name) != nil else {
            throw StudioError("GitHub 返回的正式版信息无效，请前往发布页查看。")
        }
        let tag = item.tag_name
        let version = String(tag.drop(while: { $0 == "v" || $0 == "V" }))
        let prefix = "/\(repository)/releases/download/\(tag)/"
        let images = item.assets.filter { asset in
            guard asset.state == "uploaded", asset.size > 0, asset.name.lowercased().hasSuffix(".dmg"),
                  !asset.name.contains("/"), !asset.name.contains("\\"),
                  let url = URLComponents(url: asset.browser_download_url, resolvingAgainstBaseURL: false),
                  url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
                  url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
                  url.percentEncodedPath.hasPrefix(prefix) else { return false }
            // Decode the filename once. Encoded separators cannot change the tag or repository.
            return String(url.percentEncodedPath.dropFirst(prefix.count)).removingPercentEncoding == asset.name
        }
        let image = preferredImage(images, architecture: architecture)
        return Self(
            version: version, page: releases.appending(path: "tag/\(tag)"), download: image?.browser_download_url,
            size: image?.size, notes: (item.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func preferredImage(_ images: [Response.Asset], architecture: Architecture) -> Response.Asset? {
        func hasLabel(_ label: String, in asset: Response.Asset) -> Bool {
            asset.name.range(of: "(^|[^a-z0-9])\(label)(?=[^a-z0-9]|$)",
                             options: [.regularExpression, .caseInsensitive]) != nil
        }
        let universal = images.filter { hasLabel("universal2?", in: $0) }
        if !universal.isEmpty { return universal.count == 1 ? universal[0] : nil }
        let other: Architecture = architecture == .arm64 ? .x86_64 : .arm64
        let matching = images.filter { !hasLabel(other.rawValue, in: $0) && hasLabel(architecture.rawValue, in: $0) }
        if !matching.isEmpty { return matching.count == 1 ? matching[0] : nil }
        // A single unlabelled DMG is the historical universal package.
        guard images.count == 1, !hasLabel(other.rawValue, in: images[0]) else { return nil }
        return images[0]
    }

    // Release pages have a stable public redirect even if the anonymous API
    // quota is exhausted. Signed metadata supplies the actual DMG name.
    static func fromReleasePage(_ url: URL) throws -> Self {
        let prefix = releases.absoluteString + "/tag/"
        let tag = String(url.absoluteString.dropFirst(prefix.count))
        guard url.absoluteString.hasPrefix(prefix), ReleaseVersion(tag) != nil else {
            throw StudioError("未能确认 GitHub 正式版标签，请前往发布页查看。")
        }
        return Self(version: String(tag.drop(while: { $0 == "v" || $0 == "V" })),
                    page: url, download: nil, size: nil, notes: "")
    }

    private static func latestPage(_ session: URLSession) async throws -> Self {
        var request = URLRequest(url: releases.appendingPathComponent("latest"), timeoutInterval: 12)
        request.httpMethod = "HEAD"
        request.setValue("MangaStudio-macOS", forHTTPHeaderField: "User-Agent")
        let (_, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let url = response.url else {
            throw StudioError("GitHub 暂时无法提供版本信息，请稍后重试。")
        }
        return try fromReleasePage(url)
    }

    static func latest() async throws -> Self? {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MangaStudio-macOS", forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 25
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where [.cannotFindHost, .cannotConnectToHost, .timedOut].contains(error.code) {
            try Task.checkCancellation()
            return try await latestPage(session)
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try parse(data)
        case 403, 429, 500, 502, 503, 504: return try await latestPage(session)
        case 404: return nil
        default: throw StudioError("暂时无法从 GitHub 获取版本信息，请稍后重试。")
        }
    }
}

@MainActor final class SoftwareUpdates: ObservableObject {
    enum Status: Equatable {
        case idle, checking, current, noRelease, available(StudioRelease), failed(String)
    }

    typealias Prepare = @Sendable (String, String, @escaping @Sendable (UpdateProgress) -> Void) async throws -> PreparedUpdate
    private static let installKey = "softwareUpdates.installOnQuit"
    private let prepare: Prepare
    private var prepared: PreparedUpdate?
    private var transfer: Task<Void, Never>?
    private var transferID: UUID?
    private(set) var restartRequested = false
    @Published private(set) var installOnQuit: Bool
    @Published private(set) var progress = UpdateProgress.idle

    private static let enabledKey = "softwareUpdates.automatic"
    private static let failureKey = "softwareUpdates.lastFailure"
    private static let successKey = "softwareUpdates.lastSuccess"
    private static let retryInterval: TimeInterval = 60 * 60
    static let interval: TimeInterval = 24 * 60 * 60
    private let defaults: UserDefaults
    private let fetch: @Sendable () async throws -> StudioRelease?
    private var request: Task<Void, Never>?
    private var background = false
    private var generation = 0

    let installed: String
    @Published private(set) var automatic: Bool
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var status = Status.idle
    @Published private(set) var notice: StudioRelease?
    @Published private(set) var review: StudioRelease?

    init(defaults: UserDefaults,
         installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         prepare: @escaping Prepare = { version, current, progress in
             try await UpdateInstaller.prepare(version: version, installed: current, progress: progress)
         },
         fetch: @escaping @Sendable () async throws -> StudioRelease? = { try await StudioRelease.latest() }) {
        self.prepare = prepare
        self.defaults = defaults
        self.installed = installed
        self.fetch = fetch
        automatic = defaults.bool(forKey: Self.enabledKey)
        installOnQuit = defaults.bool(forKey: Self.installKey) && defaults.bool(forKey: Self.enabledKey)
        lastSuccess = defaults.object(forKey: Self.successKey) as? Date
    }

    func setAutomatic(_ enabled: Bool) {
        guard enabled != automatic else { return }
        defaults.set(enabled, forKey: Self.enabledKey)
        automatic = enabled
        if !enabled {
            if installOnQuit { setInstallOnQuit(false) }
            dismissNotice()
            if background && request != nil {
                generation += 1
                request?.cancel()
                request = nil
                status = .idle
            }
        }
    }

    func setInstallOnQuit(_ enabled: Bool) {
        installOnQuit = enabled
        defaults.set(enabled, forKey: Self.installKey)
        if enabled {
            setAutomatic(true)
            if case .available(let release) = status { download(release) }
            else if status == .idle { check(manual: false, bypassInterval: true) }
        } else if !restartRequested {
            cancelDownload()
        }
    }

    func download(_ release: StudioRelease) {
        guard case .available(let latest) = status, latest == release,
              !progress.active, transfer == nil else { return }
        dismissReview()
        dismissNotice()
        progress = .preparing
        let id = UUID()
        transferID = id
        let installed = installed
        let prepare = prepare
        transfer = Task { [weak self] in
            defer { if self?.transferID == id { self?.transfer = nil; self?.transferID = nil } }
            do {
                let prepared = try await prepare(release.version, installed) { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.transferID == id, !Task.isCancelled else { return }
                        self.progress = state
                    }
                }
                try Task.checkCancellation()
                guard let self, self.transferID == id else { return }
                self.prepared = prepared
                self.progress = .ready
                self.notice = release
            } catch {
                guard let self, self.transferID == id else { return }
                self.progress = Task.isCancelled ? .idle : .failed(error.localizedDescription)
                self.notice = release
            }
        }
    }

    func cancelDownload() {
        guard progress != .installing else { return }
        transferID = nil
        transfer?.cancel()
        transfer = nil
        prepared = nil
        restartRequested = false
        progress = .idle
    }

    func requestRestart() {
        guard prepared != nil else { return }
        restartRequested = true
    }

    func restartCancelled() {
        restartRequested = false
        if case .available(let release) = status, prepared != nil { notice = release }
    }

    func installAtShutdown() async throws {
        guard let prepared, restartRequested || installOnQuit else {
            let pending = transfer
            cancelDownload()
            await pending?.value
            return
        }
        let restart = restartRequested
        progress = .installing
        do {
            if restart {
                try await prepared.install { url in
                    let config = NSWorkspace.OpenConfiguration()
                    config.createsNewApplicationInstance = true
                    config.activates = true
                    let next = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                    guard next.processIdentifier != ProcessInfo.processInfo.processIdentifier, !next.isTerminated else {
                        throw StudioError("新版未启动。")
                    }
                }
            } else {
                try await prepared.install(relaunch: nil)
            }
            self.prepared = nil
        } catch {
            self.prepared = nil
            restartRequested = false
            progress = .failed(error.localizedDescription)
            throw error
        }
    }

    func dismissNotice() { notice = nil }

    func showReview() {
        guard case .available(let release) = status, !progress.active || progress == .ready else { return }
        dismissNotice()
        review = release
    }

    func dismissReview() { review = nil }

    // A late result must not open a sheet on the next visit or prevent
    // the daily check. Existing downloads and background checks continue.
    func leaveSettings() {
        dismissReview()
        guard request != nil, !background else { return }
        generation += 1
        request?.cancel()
        request = nil
        status = .idle
    }

    func remaining(at now: Date) -> TimeInterval {
        func delay(_ key: String, _ interval: TimeInterval) -> TimeInterval {
            guard let date = defaults.object(forKey: key) as? Date, date <= now else { return 0 }
            return max(0, interval - now.timeIntervalSince(date))
        }
        // A failed manual check must not shorten a previous successful check's interval.
        return max(delay(Self.successKey, Self.interval), delay(Self.failureKey, Self.retryInterval))
    }

    /// Called only by the foreground window. SwiftUI cancels the sleep when
    /// the app goes inactive, or the user opts out.
    func monitor() async {
        do {
            try await Task.sleep(for: .seconds(3))
            while automatic && !Task.isCancelled {
                if let task = check(manual: false) { await task.value }
                try await Task.sleep(for: .seconds(max(60, remaining(at: Date()))))
            }
        } catch { return }
    }

    @discardableResult
    func check(manual: Bool, now: Date = Date(), bypassInterval: Bool = false) -> Task<Void, Never>? {
        guard !progress.active else {
            if manual && progress == .ready { showReview() }
            return nil
        }
        guard review == nil else { return nil }
        if let request {
            if manual { background = false }
            return request
        }
        guard manual || (automatic && (bypassInterval || remaining(at: now) == 0)) else { return nil }
        guard let current = ReleaseVersion(installed) else {
            status = .failed("无法识别本机版本，请前往 GitHub 查看。")
            return nil
        }
        generation += 1
        let id = generation
        background = !manual
        notice = nil
        progress = .idle
        status = .checking
        let task = Task { [weak self, fetch] in
            defer { if self?.generation == id { self?.request = nil } }
            do {
                let release = try await fetch()
                guard let self, generation == id, !Task.isCancelled else { return }
                let checked = Date()
                lastSuccess = checked
                defaults.set(checked, forKey: Self.successKey)
                defaults.removeObject(forKey: Self.failureKey)
                guard let release else {
                    status = .noRelease
                    return
                }
                if let latest = ReleaseVersion(release.version), current < latest {
                    status = .available(release)
                    // A manual check can join a pending background request.
                    // Honor that intent before starting any automatic transfer.
                    if !background { showReview() }
                    else if installOnQuit { download(release) }
                    else if automatic { notice = release }
                } else {
                    status = .current
                }
            } catch {
                guard let self, generation == id, !Task.isCancelled else { return }
                defaults.set(Date(), forKey: Self.failureKey)
                if let issue = error as? StudioError {
                    status = .failed(issue.localizedDescription)
                } else {
                    status = .failed("无法连接 GitHub，请检查网络连接后重试。")
                }
            }
        }
        request = task
        return task
    }
}
