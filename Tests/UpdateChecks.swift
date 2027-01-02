import Foundation

extension Checks {
    @MainActor static func softwareUpdates() async throws {
        try check(ReleaseVersion("v1.5") == ReleaseVersion("1.5.0"))
        try check(ReleaseVersion("1.10")! > ReleaseVersion("v1.9.9")!)
        for bad in ["", "..", "1.", "1.x", "v1.6-rc.1", "v1.5/..", "-1", "1.2.3.4"] {
            try check(ReleaseVersion(bad) == nil)
        }

        let json = """
            {"tag_name":"v1.5.1","body":"新功能","draft":false,"prerelease":false,"assets":[
              {"name":"MangaStudio-1.5.1.dmg","state":"uploaded","size":100,"browser_download_url":
              "https://github.com/pipixiaa22/ckreyApp/releases/download/v1.5.1/MangaStudio-1.5.1.dmg"}]}
            """
        func release(_ body: String) throws -> StudioRelease { try StudioRelease.parse(Data(body.utf8)) }
        let new = try release(json)
        let longNotes = String(repeating: "更新内容", count: 1100) + "最后一项"
        try check(try release(json.replacingOccurrences(of: "新功能", with: longNotes)).notes == longNotes)
        try check(new.version == "1.5.1" && new.download?.lastPathComponent == "MangaStudio-1.5.1.dmg")
        try check(try release(json.replacingOccurrences(of: "github.com", with: "example.org")).download == nil)
        try check(try release(json.replacingOccurrences(of: ".dmg", with: ".zip")).download == nil)
        try check(try release(json.replacingOccurrences(of: "uploaded", with: "starter")).download == nil)
        try check(try release(json.replacingOccurrences(of: "100", with: "0")).download == nil)
        try check((try? release(json.replacingOccurrences(of: "false", with: "true"))) == nil)
        try check((try? release("{}")) == nil)
        try check(StudioRelease.help.absoluteString == "https://github.com/pipixiaa22/ckreyApp#readme")
        try check(StudioRelease.issues.absoluteString == "https://github.com/pipixiaa22/ckreyApp/issues")
        try updateDownloads()
        let fallback = try StudioRelease.fromReleasePage(new.page)
        try check(fallback.version == new.version && fallback.download == nil)
        for url in ["https://example.org/pipixiaa22/ckreyApp/releases/tag/v1.6",
                    "https://github.com/other/app/releases/tag/v1.6", new.page.absoluteString + "-beta"] {
            try check((try? StudioRelease.fromReleasePage(URL(string: url)!)) == nil)
        }

        let domain = "updates-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let updates = SoftwareUpdates(defaults: defaults, installed: "1.5", fetch: { new })
        try check(!updates.automatic && updates.check(manual: false) == nil)
        updates.setAutomatic(true)
        let start = Date()
        let first = updates.check(manual: false, now: start)
        try check(first != nil && updates.status == .checking)
        try check(updates.check(manual: false, now: start) == first)
        await first?.value
        try check(updates.status == .available(new) && updates.notice == new && updates.review == nil)
        updates.dismissNotice()
        let relaunched = SoftwareUpdates(defaults: defaults, installed: "1.5.1", fetch: { new })
        try check(relaunched.automatic)
        guard let success = relaunched.lastSuccess else { throw StudioError("未记录成功检查时间") }
        try check(relaunched.check(manual: false, now: success.addingTimeInterval(86399)) == nil)
        await relaunched.check(manual: false, now: success.addingTimeInterval(86400))?.value
        try check(relaunched.status == .current && relaunched.notice == nil)
        relaunched.setAutomatic(false)
        await relaunched.check(manual: true)?.value
        try check(relaunched.status == .current && !relaunched.automatic && relaunched.review == nil)
        let pending = SoftwareUpdates(defaults: defaults, installed: "1.5", fetch: { new })
        pending.setAutomatic(true)
        let task = pending.check(manual: false, now: start.addingTimeInterval(172802))
        pending.setAutomatic(false)
        await task?.value
        try check(pending.status == .idle && pending.notice == nil)
        let offline = SoftwareUpdates(defaults: defaults, installed: "1.5", fetch: { throw URLError(.notConnectedToInternet) })
        let before = offline.lastSuccess
        await offline.check(manual: true)?.value
        guard case .failed = offline.status else { throw StudioError("断网时的更新检查未正确报告失败") }
        try check(offline.lastSuccess == before && !offline.automatic)
        try check(offline.remaining(at: Date().addingTimeInterval(7200)) > 0)
        try await updateRetry(new)
        try await manualUpdateReview(new)
        print("✓ 软件更新 · 版本与链接、中文及分架构 DMG、去重、取消、断网退避、无正式版与跨启动间隔")
    }

    @MainActor private static func manualUpdateReview(_ release: StudioRelease) async throws {
        let domain = "updates-manual-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: "softwareUpdates.automatic")
        defaults.set(true, forKey: "softwareUpdates.installOnQuit")
        let updates = SoftwareUpdates(defaults: defaults, installed: "1.5", prepare: { _, _, _ in
            throw StudioError("尚未确认更新")
        }, fetch: { release })
        let joined = updates.check(manual: false)
        try check(joined != nil && updates.check(manual: true) == joined)
        await joined?.value
        try check(updates.review == release && updates.notice == nil && updates.progress == .idle,
            "手动检查接管后台请求后仍需确认")
        updates.dismissReview()
        try check(updates.review == nil && updates.progress == .idle && updates.installOnQuit && !updates.restartRequested)
        await updates.check(manual: true)?.value
        try check(updates.review == release && updates.progress == .idle)
        updates.dismissReview()
        let late = updates.check(manual: true)
        updates.leaveSettings()
        await late?.value
        try check(updates.status == .idle && updates.review == nil, "离开检查页后不应弹出过期的窗口")
        updates.setAutomatic(false)
        await updates.check(manual: true)?.value
        try check(updates.review == release && updates.progress == .idle && !updates.automatic)
        print("✓ 手动检查等待确认、合并请求、取消和再次查看，长更新日志完整保留")
    }

    private static func updateDownloads() throws {
        let base = "https://github.com/pipixiaa22/ckreyApp/releases/download/v1.5.1/"
        func parse(_ names: [String], _ arch: StudioRelease.Architecture = .arm64, url: String? = nil) throws -> StudioRelease {
            let assets: [[String: Any]] = names.enumerated().map { index, name in
                ["name": name, "size": 100 + index, "state": "uploaded",
                 "browser_download_url": url ?? base + name]
            }
            let json = try JSONSerialization.data(withJSONObject: [
                "tag_name": "v1.5.1", "draft": false, "prerelease": false, "assets": assets
            ])
            return try StudioRelease.parse(json, architecture: arch)
        }

        let name = "漫格 1.5.1.dmg"
        let encoded = base + "%e6%bc%ab%E6%A0%BC%201.5.1.dmg"
        try check(try parse([name], url: encoded).download?.lastPathComponent == name)
        for invalid in [
            encoded.replacingOccurrences(of: "https:", with: "http:"),
            encoded.replacingOccurrences(of: "github.com", with: "other@github.com"),
            encoded.replacingOccurrences(of: "github.com", with: "github.com:8443"),
            encoded.replacingOccurrences(of: "ckreyApp", with: "other"),
            encoded.replacingOccurrences(of: "v1.5.1/", with: "v1.5.10/"),
            encoded.replacingOccurrences(of: "%20", with: "%2520"),
            encoded + "?next=other", encoded + "#other", base + "other.dmg", base + "../other.dmg"
        ] {
            try check(try parse([name], url: invalid).download == nil, invalid)
        }
        try check(try parse(["dir/file.dmg"], url: base + "dir%2Ffile.dmg").download == nil)
        try check(try parse(["dir\\file.dmg"], url: base + "dir%5Cfile.dmg").download == nil)

        let arm = "App-ARM64.dmg", intel = "App_x86_64.dmg", universal = "App-Universal.DMG"
        let split = try parse([intel, arm])
        try check(split.download?.lastPathComponent == arm && split.size == 101)
        try check(try parse([arm, intel], .x86_64).download?.lastPathComponent == intel)
        try check(try parse([intel, universal, arm]).download?.lastPathComponent == universal)
        try check(try parse([arm, universal], .x86_64).download?.lastPathComponent == universal)
        for names in [[intel], ["one.dmg", "two.dmg"], [arm, "Other-arm64.dmg"],
                      [universal, "Other-universal2.dmg", arm], ["notarm64.dmg", intel]] {
            let result = try parse(names)
            try check(result.download == nil && result.size == nil && result.page.lastPathComponent == "v1.5.1")
        }
    }

    @MainActor private static func updateRetry(_ release: StudioRelease) async throws {
        let domain = "updates-retry-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        // A pre-upgrade attempt may have failed or been cancelled.
        defaults.set(Date(), forKey: "softwareUpdates.lastAttempt")
        let offline = SoftwareUpdates(defaults: defaults, installed: "1.5", fetch: { throw URLError(.notConnectedToInternet) })
        offline.setAutomatic(true)
        let cancelled = offline.check(manual: false)
        try check(cancelled != nil)
        offline.setAutomatic(false)
        await cancelled?.value
        try check(offline.remaining(at: Date()) == 0)
        offline.setAutomatic(true)
        await offline.check(manual: false)?.value
        guard case .failed = offline.status else { throw StudioError("自动检查断网后应短暂退避") }
        try check(offline.lastSuccess == nil && offline.notice == nil)

        guard let failed = defaults.object(forKey: "softwareUpdates.lastFailure") as? Date else {
            throw StudioError("未记录断网退避时间")
        }
        try check(offline.remaining(at: failed) == 3600)
        let malformed = SoftwareUpdates(defaults: defaults, installed: "1.5", fetch: {
            try StudioRelease.parse(Data("{}".utf8))
        })
        await malformed.check(manual: true)?.value
        guard case .failed = malformed.status else { throw StudioError("无效发布信息不应算作成功检查") }
        try check(malformed.lastSuccess == nil)

        let retry = SoftwareUpdates(defaults: defaults, installed: "1.5", fetch: { release })
        guard let now = defaults.object(forKey: "softwareUpdates.lastFailure") as? Date, now >= failed else {
            throw StudioError("未记录解析失败时间")
        }
        try check(retry.automatic && retry.remaining(at: now) == 3600)
        try check(retry.check(manual: false, now: now.addingTimeInterval(3599)) == nil)
        await retry.check(manual: false, now: now.addingTimeInterval(3600))?.value
        try check(retry.status == .available(release) && retry.notice == release)
        try check(defaults.object(forKey: "softwareUpdates.lastFailure") == nil)
        try check(retry.lastSuccess.map { retry.remaining(at: $0) } == 86400)

        let empty = SoftwareUpdates(defaults: defaults, installed: "1.5", fetch: { nil })
        await empty.check(manual: true)?.value
        try check(empty.status == .noRelease && empty.notice == nil)
        try check(empty.lastSuccess.map { empty.remaining(at: $0) } == 86400)
    }
}
