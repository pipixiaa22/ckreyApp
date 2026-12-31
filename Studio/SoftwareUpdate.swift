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

struct StudioRelease: Equatable {
    static let repository = "pipixiaa22/ckreyApp"
    static let homepage = URL(string: "https://github.com/\(repository)")!
    static let help = URL(string: "#readme", relativeTo: homepage)!.absoluteURL
    static let issues = homepage.appending(path: "issues")
    static let releases = homepage.appending(path: "releases")
    static let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!

    let version: String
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
            size: image?.size, notes: String((item.body ?? "").prefix(4000)))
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
    // quota is exhausted. Do not scrape HTML or guess a download filename.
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

    init(defaults: UserDefaults,
         installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         fetch: @escaping @Sendable () async throws -> StudioRelease? = { try await StudioRelease.latest() }) {
        self.defaults = defaults
        self.installed = installed
        self.fetch = fetch
        automatic = defaults.bool(forKey: Self.enabledKey)
        lastSuccess = defaults.object(forKey: Self.successKey) as? Date
    }

    func setAutomatic(_ enabled: Bool) {
        guard enabled != automatic else { return }
        defaults.set(enabled, forKey: Self.enabledKey)
        automatic = enabled
        if !enabled {
            dismissNotice()
            if background && request != nil {
                generation += 1
                request?.cancel()
                request = nil
                status = .idle
            }
        }
    }

    func dismissNotice() { notice = nil }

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
    func check(manual: Bool, now: Date = Date()) -> Task<Void, Never>? {
        if let request {
            if manual { background = false }
            return request
        }
        guard manual || (automatic && remaining(at: now) == 0) else { return nil }
        guard let current = ReleaseVersion(installed) else {
            status = .failed("无法识别本机版本，请前往 GitHub 查看。")
            return nil
        }
        generation += 1
        let id = generation
        background = !manual
        notice = nil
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
                    if background && automatic { notice = release }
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
