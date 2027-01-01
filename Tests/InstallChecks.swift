import AppKit
import CryptoKit

extension Checks {
    @MainActor static func updateInstallation(_ root: URL) async throws {
        let hash = String(repeating: "a", count: 64)
        let payload = try JSONSerialization.data(withJSONObject: [
            "version": "2.0", "file": "MangaStudio-2.0.dmg", "build": "42",
            "size": 10, "sha256": hash, "executableSHA256": hash
        ] as [String: Any])
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let sig = try key.signature(for: payload)
        func envelope(_ data: Data) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "signature": sig.base64EncodedString(), "payload": data.base64EncodedString()
            ])
        }
        let json = try envelope(payload)
        let info = try UpdateManifest.verified(json, version: "2.0", key: pub)
        try check((try? UpdateManifest.verified(json, version: "2.0")) == nil)
        try check((try? UpdateManifest.verified(json, version: "1.0", key: pub)) == nil)
        try check((try? UpdateManifest.verified(envelope(payload + Data(" ".utf8)), version: "2.0", key: pub)) == nil)
        let file = root.appendingPathComponent("invalid.dmg")
        try Data(repeating: 5, count: 10).write(to: file)
        try check((try? info.verifyImage(file)) == nil)
        try check((try? UpdateInstaller.baseURL(version: "../v2")) == nil)
        try check(try UpdateInstaller.baseURL(version: "2.0").absoluteString ==
                  "https://github.com/pipixiaa22/ckreyApp/releases/download/v2.0/")
        for url in ["http://github.com/app", "https://github.com.example.com/app", "https://github.com:8000/app",
                    "https://name@github.com/app", "file:///tmp/app"] {
            try check(!UpdateDownload.allowed(URL(string: url)))
        }
        try check(UpdateDownload.allowed(URL(string: "https://release-assets.githubusercontent.com/example")))
        let defaultsName = "test.update.install." + UUID().uuidString
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let release = try StudioRelease.fromReleasePage(StudioRelease.releases.appending(path: "tag/v2.0"))
        let updates = SoftwareUpdates(defaults: defaults, installed: "1.0", prepare: { _, _, report in
            report(.downloading(1, 10))
            try await Task.sleep(for: .seconds(60))
            throw StudioError("不应继续")
        }, fetch: { release })
        updates.setInstallOnQuit(true)
        try check(updates.automatic && updates.installOnQuit)
        await updates.check(manual: false)?.value
        for _ in 0..<100 where updates.progress == .preparing { try await Task.sleep(for: .milliseconds(5)) }
        try check(updates.progress == .downloading(1, 10) && updates.check(manual: true) == nil)
        updates.setAutomatic(false)
        try check(updates.progress == .idle && !updates.installOnQuit)
        let retry = SoftwareUpdates(defaults: defaults, installed: "1.0", prepare: { _, _, _ in
            throw StudioError("更新校验失败")
        }, fetch: { release })
        try check(!retry.installOnQuit)
        await retry.check(manual: true)?.value
        retry.download(release)
        for _ in 0..<100 where retry.progress.active { try await Task.sleep(for: .milliseconds(5)) }
        try check(retry.progress == .failed("更新校验失败") && retry.status == .available(release))
        print("✓ 更新签名、版本绑定、内容损坏、下载来源、限流回退、自动下载、取消与失败重试")
    }

    // Explicit integration run against a real signed DMG. Only a newly
    // created, disposable app is ever exchanged. The launch probe opens no projects.
    @MainActor static func packagedUpdate(_ root: URL, online: Bool) async throws {
        let fm = FileManager.default
        let sandbox = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: sandbox) }
        let target = sandbox.appendingPathComponent("漫格.app", isDirectory: true)
        let plist = target.appendingPathComponent("Contents/Info.plist")
        let contents = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "local.mangastudio.editor", "CFBundleShortVersionString": "1.5.3"
        ], format: .xml, options: 0)
        try fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: plist)
        let metadata = try Data(contentsOf: URL(fileURLWithPath: ".build/MangaStudio-update.json"))
        guard let version = Bundle(url: URL(fileURLWithPath: "dist/漫格.app"))?.infoDictionary?["CFBundleShortVersionString"] as? String
        else { throw StudioError("未找到待测安装包") }
        let info = try UpdateManifest.verified(metadata, version: version)
        let prepared: PreparedUpdate
        if online {
            prepared = try await UpdateInstaller.prepare(version: info.version, installed: "1.5.3", app: target) {
                if case .downloading(let count, let total) = $0 {
                    if count == total { print("✓ 下载进度到达 \(count) 字节") }
                } else { print("✓", $0) }
            }
        } else {
            let image = sandbox.appendingPathComponent(info.file)
            try fm.copyItem(at: URL(fileURLWithPath: "dist/漫格.dmg"), to: image)
            prepared = try UpdateInstaller.stage(image: image, info: info, app: target, installed: "1.5.3")
        }
        try check(try Data(contentsOf: plist) == contents)
        do {
            try await prepared.install { _ in throw StudioError("模拟启动失败") }
            throw StudioError("启动失败应回滚")
        } catch {
            try check(error.localizedDescription.contains("已恢复原版本"))
        }
        try check(try Data(contentsOf: plist) == contents)
        try await prepared.install { url in
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.activates = false
            config.arguments = ["--measure-startup"]
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            try check(app.bundleURL?.standardizedFileURL.path == target.path)
            for _ in 0..<200 where !app.isTerminated { try await Task.sleep(for: .milliseconds(50)) }
            try check(app.isTerminated)
        }
        try UpdateInstaller.validate(target, info: info)
        print("✓ \(online ? "线上" : "本地")安装包解包、签名、失败回滚、原位替换及隔离重启 \(info.version)")
    }
}
