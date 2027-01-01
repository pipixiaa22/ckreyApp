import AppKit
import CryptoKit
import Darwin
import Foundation

/// A signed payload binds the universal image to its exact version, name and
/// size. GitHub may throttle anonymous API calls, so the tag URL is sufficient.
struct UpdateManifest: Decodable, Sendable {
    static let publicKey = "CIabq+baiC+5sXfUyGNEfKBQYZZCiLbXAOQl5IZMxms="
    static let name = "MangaStudio-update.json"
    let version, build, file, sha256, executableSHA256: String
    let size: Int64

    private struct Envelope: Decodable {
        let payload, signature: Data
    }

    static func verified(_ data: Data, version: String, key: String = publicKey) throws -> Self {
        let decoder = JSONDecoder()
        guard data.count <= 16384, let raw = Data(base64Encoded: key),
              let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let envelope = try? decoder.decode(Envelope.self, from: data),
              verifier.isValidSignature(envelope.signature, for: envelope.payload),
              let info = try? decoder.decode(Self.self, from: envelope.payload),
              ReleaseVersion(version) != nil, info.version == version,
              (Int(info.build) ?? 0) > 0, info.file == "MangaStudio-\(version).dmg",
              (1...1_073_741_824).contains(info.size),
              [info.sha256, info.executableSHA256].allSatisfy({ $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit) })
        else { throw StudioError("更新签名或版本信息无效，已停止安装。") }
        return info
    }

    func verifyImage(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == size,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256
        else { throw StudioError("下载内容校验失败，请重新下载。") }
    }
}

enum UpdateProgress: Equatable, Sendable {
    case idle, preparing, downloading(Int64, Int64), verifying, ready, installing, failed(String)

    var active: Bool {
        switch self {
        case .idle, .failed: false
        default: true
        }
    }
}

final class UpdateDownload: NSObject, URLSessionDownloadDelegate, Sendable {
    let limit: Int64
    let progress: @Sendable (Int64) -> Void
    private let destination: URL
    private let completion: AsyncThrowingStream<Void, Error>.Continuation

    private init(limit: Int64, destination: URL, progress: @escaping @Sendable (Int64) -> Void,
                 completion: AsyncThrowingStream<Void, Error>.Continuation) {
        self.limit = limit
        self.destination = destination
        self.progress = progress
        self.completion = completion
    }

    static func allowed(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased() else { return false }
        return ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(Self.allowed(request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten total: Int64, totalBytesExpectedToWrite expected: Int64) {
        if total > limit || expected > limit { downloadTask.cancel(); return }
        if total == limit || total / 262144 != (total - bytesWritten) / 262144 { progress(total) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo temp: URL) {
        do {
            guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200, Self.allowed(http.url),
                  let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= limit else {
                throw StudioError("无法获取完整更新文件，请稍后重试。")
            }
            try FileManager.default.moveItem(at: temp, to: destination)
            completion.finish()
        } catch { completion.finish(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { completion.finish(throwing: error) }
    }

    static func fetch(_ url: URL, to file: URL, limit: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard allowed(url) else { throw StudioError("更新地址无效。") }
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 600
        config.timeoutIntervalForRequest = 30
        let (result, completion) = AsyncThrowingStream<Void, Error>.makeStream()
        let delegate = UpdateDownload(limit: limit, destination: file, progress: progress, completion: completion)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.downloadTask(with: url).resume()
        for try await _ in result {}
        try Task.checkCancellation()
    }
}

enum UpdateInstaller {
    static func baseURL(version: String) throws -> URL {
        guard ReleaseVersion(version) != nil, version.first?.isNumber == true else {
            throw StudioError("无法识别更新版本。")
        }
        return StudioRelease.releases.appending(path: "download/v\(version)", directoryHint: .isDirectory)
    }

    static func preflight(_ app: URL) throws {
        let fm = FileManager.default
        let location = app.standardizedFileURL
        guard location.pathExtension == "app", location.path == location.resolvingSymlinksInPath().path,
              !location.pathComponents.contains("AppTranslocation"),
              try location.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly != true,
              fm.isWritableFile(atPath: location.deletingLastPathComponent().path) else {
            throw StudioError("当前应用位于只读位置或没有替换权限。请先将漫格安装在可写的「应用程序」目录中。")
        }
    }

    static func prepare(version: String, installed: String, app: URL = Bundle.main.bundleURL,
                        progress: @escaping @Sendable (UpdateProgress) -> Void) async throws -> PreparedUpdate {
        guard let current = ReleaseVersion(installed), let next = ReleaseVersion(version), next > current else {
            throw StudioError("更新版本必须高于当前版本。")
        }
        try preflight(app)
        let base = try baseURL(version: version)
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("MangaStudio-Download-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let manifest = temp.appendingPathComponent(UpdateManifest.name)
        try await UpdateDownload.fetch(base.appendingPathComponent(UpdateManifest.name), to: manifest, limit: 16384) { _ in }
        let info = try UpdateManifest.verified(Data(contentsOf: manifest), version: version)
        let image = temp.appendingPathComponent(info.file)
        progress(.downloading(0, info.size))
        try await UpdateDownload.fetch(base.appendingPathComponent(info.file), to: image, limit: info.size) { count in
            progress(.downloading(count, info.size))
        }
        try Task.checkCancellation()
        progress(.verifying)
        return try stage(image: image, info: info, app: app, installed: installed)
    }

    private static func run(_ program: String, _ args: [String], error: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw StudioError(error) }
    }

    static func stage(image: URL, info: UpdateManifest, app: URL, installed: String) throws -> PreparedUpdate {
        try info.verifyImage(image)
        try Task.checkCancellation()
        let fm = FileManager.default
        let mount = image.deletingLastPathComponent().appendingPathComponent("volume-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: mount, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { _ = rmdir(mount.path) }
        try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path],
                error: "无法打开更新镜像。请检查磁盘空间并重试。")
        defer {
            try? run("/usr/bin/hdiutil", ["detach", "-quiet", mount.path], error: "无法卸载更新镜像。")
        }
        let source = mount.appendingPathComponent("漫格.app", isDirectory: true)
        guard try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory == true,
              try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw StudioError("镜像中缺少漫格应用。") }
        try Task.checkCancellation()
        let prepared = try PreparedUpdate(target: app, installed: installed, manifest: info)
        try fm.copyItem(at: source, to: prepared.candidate)
        try validate(prepared.candidate, info: info)
        try Task.checkCancellation()
        return prepared
    }

    static func validate(_ app: URL, info: UpdateManifest) throws {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard app.standardizedFileURL.path == app.resolvingSymlinksInPath().path,
              let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any],
              values["CFBundleIdentifier"] as? String == "local.mangastudio.editor",
              values["CFBundleExecutable"] as? String == "漫格",
              values["CFBundleShortVersionString"] as? String == info.version,
              values["CFBundleVersion"] as? String == info.build,
              let minimum = values["LSMinimumSystemVersion"] as? String,
              let required = ReleaseVersion(minimum)
        else { throw StudioError("更新中的应用标识或版本不匹配。") }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        guard required <= ReleaseVersion("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")! else {
            throw StudioError("此版本需要 macOS \(minimum) 或更高版本。")
        }
        let executable = app.appendingPathComponent("Contents/MacOS/漫格")
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              executable.resolvingSymlinksInPath().path == executable.path else { throw StudioError("更新程序无效。") }
        let architectures = Bundle(url: app)?.executableArchitectures?.map(\.intValue) ?? []
        guard architectures.contains(Int(NSBundleExecutableArchitectureARM64)),
              architectures.contains(Int(NSBundleExecutableArchitectureX86_64)) else {
            throw StudioError("更新包缺少支持的处理器架构。")
        }
        let binary = try Data(contentsOf: executable, options: .mappedIfSafe)
        guard SHA256.hash(data: binary).map({ String(format: "%02x", $0) }).joined() == info.executableSHA256
        else { throw StudioError("应用程序内容与更新签名不匹配。") }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", app.path],
                error: "应用签名校验失败，已保留原版本。")
    }
}

/// A complete app is staged beside the current bundle, on the same volume.
/// The original stays in place until the project's normal save-on-quit succeeds.
final class PreparedUpdate: Sendable {
    let target, directory, candidate: URL
    let manifest: UpdateManifest
    private let installed: String
    private let identity: UInt64
    @MainActor private var preserveOriginal = false

    init(target: URL, installed: String, manifest: UpdateManifest) throws {
        try UpdateInstaller.preflight(target)
        self.target = target
        self.installed = installed
        self.manifest = manifest
        let fm = FileManager.default
        guard let id = try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber else {
            throw StudioError("无法确认当前应用位置。")
        }
        identity = id.uint64Value
        directory = target.deletingLastPathComponent().appendingPathComponent(".MangaStudio-Update-\(UUID())", isDirectory: true)
        candidate = directory.appendingPathComponent("漫格.app", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    deinit {
        if !preserveOriginal { try? FileManager.default.removeItem(at: directory) }
    }

    private func swap() throws {
        guard renamex_np(target.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else {
            throw StudioError("无法替换应用。请确认安装位置可写，并允许 macOS 更新该应用。")
        }
    }

    @MainActor func install(relaunch: (@MainActor (URL) async throws -> Void)?) async throws {
        let fm = FileManager.default
        try await Task.detached(priority: .userInitiated) { [self] in
            try UpdateInstaller.validate(candidate, info: manifest)
        }.value
        let plist = target.appendingPathComponent("Contents/Info.plist")
        guard let old = ReleaseVersion(installed), let new = ReleaseVersion(manifest.version), new > old,
              let id = try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber, id.uint64Value == identity,
              let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any],
              values["CFBundleIdentifier"] as? String == "local.mangastudio.editor",
              values["CFBundleShortVersionString"] as? String == installed else {
            throw StudioError("安装位置或当前版本已变化，请重新检查更新。")
        }
        try swap()
        do {
            try await relaunch?(target)
        } catch {
            do { try swap() } catch {
                preserveOriginal = true
                throw StudioError("无法自动恢复原版本，原应用保存在 \(candidate.path)。")
            }
            throw StudioError("新版启动失败，已恢复原版本。")
        }
    }
}
