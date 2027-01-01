import AppKit
import Foundation

/// One encoded file per distinct preset. A retry is tied to the original
/// snapshot and only reopens failed destinations. It never calls the encoder.
@MainActor final class FilmDelivery: ObservableObject {
    struct Output {
        let plan: FilmPlan
        var codec: FilmCodec = .h264
        var sites: Set<CreatorPlatform>
        var local: URL?
        var job: FilmTransfer?
        var subtitles: FilmSubtitles?
    }
    @Published var progress = FilmProgress(phase: "", fraction: 0)
    @Published var result: String?
    @Published var error: String?
    @Published private(set) var localURL: URL?
    @Published private(set) var states: [CreatorPlatform: String] = [:]
    @Published private(set) var confirmed = Set<CreatorPlatform>()
    @Published private(set) var running = false
    @Published private(set) var pending = [Output]()
    @Published private(set) var encoded = 0
    private(set) var revision: UInt64 = 0
    private var task: Task<Void, Never>?
    private var session: [FilmTransfer.Channel] = []
    private var heartbeat: Task<Void, Never>?
    var retained: [CreatorPlatform] {
        CreatorPlatform.allCases.filter { site in pending.contains { $0.sites.contains(site) } }
    }

    static func groups(
        _ plan: FilmPlan, sites: Set<CreatorPlatform>, local: URL?,
        rates: [CreatorPlatform: Int], codec: FilmCodec = .h264, subtitles: FilmSubtitles? = nil
    ) -> [Output] {
        var groups: [Output] = local == nil ? [] : [Output(plan: plan, codec: codec, sites: [], local: local, subtitles: subtitles)]
        for site in CreatorPlatform.allCases where sites.contains(site) {
            let rate = rates[site] ?? plan.bitrate
            if let i = groups.firstIndex(where: { $0.codec == .h264 && $0.plan.bitrate == rate }) {
                groups[i].sites.insert(site)
            } else {
                var variant = plan
                variant.bitrate = rate
                groups.append(Output(plan: variant, sites: [site], local: nil))
            }
        }
        return groups
    }

    func dismiss() {
        result = nil
        error = nil
    }
    func discard() {
        guard !running else { return }
        for output in pending { output.job?.discard() }
        pending = []
    }
    func cancel() {
        if running { progress = .init(phase: "正在停止…", fraction: progress.fraction) }
        task?.cancel()
        for channel in session { try? Data().write(to: channel.file("cancel")) }
    }

    func start(
        _ outputs: [Output], revision: UInt64, store: AssetStore, retry: Bool = false,
        base: URL = FilmTransfer.base,
        connect: @escaping @MainActor ([FilmTransfer.Channel]) async throws -> Void = FilmTransfer.open
    ) {
        guard !running, !outputs.isEmpty else { return }
        if !retry {
            discard()
            self.revision = revision
            localURL = nil
            states = [:]
            confirmed = []
            encoded = 0
        } else {
            pending = []
        }
        dismiss()
        running = true
        progress = .init(phase: "准备导出", fraction: 0)
        task = Task { [self] in
            defer {
                running = false
                task = nil
                heartbeat?.cancel()
                session = []
            }
            var summaries = [String]()
            let started = ContinuousClock.now
            for (i, item) in outputs.enumerated() {
                var output = item
                let local = item.local
                var job = item.job
                do {
                    try Task.checkCancellation()
                    if !item.sites.isEmpty {
                        if !retry { job = try FilmTransfer(base: base) }
                        guard let job else { throw StudioError("重试成片已失效。") }
                        heartbeat = Task {
                            while !Task.isCancelled {
                                job.touch()
                                do { try await Task.sleep(for: .seconds(30)) } catch { break }
                            }
                        }
                        session = try job.prepare(item.sites, plan: item.plan)
                        for site in item.sites { states[site] = "等待扩展连接" }
                        progress = .init(phase: "检查浏览器扩展与视频入口", fraction: 0)
                        do {
                            try await connect(session)
                            try await waitForConnection(session)
                        } catch is CancellationError { throw CancellationError() } catch {
                            for site in item.sites { states[site] = error.localizedDescription }
                        }
                    }
                    guard let url = local ?? job?.movie else { throw StudioError("请至少选择一个导出位置。") }
                    if !retry {
                        let stats = try await FilmExport.write(item.plan, store: store, to: url,
                            codec: item.codec, platform: !item.sites.isEmpty, subtitles: item.subtitles) { [weak self] value in
                            await self?.update(value, index: i, count: outputs.count)
                        }
                        encoded += 1
                        summaries.append(
                            String(
                                format: "%@%@编码 %.2f 秒%@", stats.metal ? "Metal 渲染 · " : "",
                                stats.hardware ? "硬件" : "软件", stats.elapsed,
                                stats.limited ? " · 已限幅" : ""))
                        if let local {
                            localURL = local
                            if item.subtitles != nil { summaries.append("已保存同名 SRT 字幕") }
                            if let job {
                                // APFS copy-on-write snapshots are independent of
                                // later saves. The user's original is never leased.
                                let copy = Task.detached { try FileManager.default.copyItem(at: local, to: job.movie) }
                                try await copy.value
                            }
                        }
                    }
                    try Task.checkCancellation()
                    if let job {
                        guard job.hasMovie else { throw StudioError("缓存已过期或被清理，请重新导出。") }
                        let online = session.filter { states[$0.platform] == "已连接" }
                        for channel in session where states[channel.platform] != "已连接" {
                            try? Data().write(to: channel.file("cancel"))
                        }
                        for channel in online { try Data().write(to: channel.file("deliver"), options: .atomic) }
                        try await waitForUpload(online)
                        output.sites.subtract(confirmed)
                        if output.sites.isEmpty {
                            job.discard()
                        } else {
                            job.release()
                            output.job = job
                            output.local = nil
                            pending.append(output)
                        }
                    }
                } catch {
                    for channel in session { try? Data().write(to: channel.file("cancel")) }
                    job?.discard()
                    self.error = Task.isCancelled ? "已取消。已交接的内容请到网页核实。" : error.localizedDescription
                    if retry && i + 1 < outputs.count { pending.append(contentsOf: outputs.dropFirst(i + 1)) }
                    break
                }
                heartbeat?.cancel()
                session = []
            }
            if error == nil {
                let names = CreatorPlatform.allCases.filter(confirmed.contains).map(\.title).joined(separator: "、")
                if !names.isEmpty { summaries.append(names + "已进入编辑页，尚未发布") }
                if !pending.isEmpty { error = "部分平台未确认，可只重试失败站点或保存成片手动上传。" }
                if localURL != nil { summaries.insert("本地成片已保存", at: 0) }
                let elapsed = started.duration(to: .now).components
                if outputs.contains(where: { !$0.sites.isEmpty }) {
                    summaries.append(
                        String(format: "总计 %.1f 秒", Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18))
                }
                result = summaries.joined(separator: " · ")
            }
        }
    }

    private func update(_ value: FilmProgress, index: Int, count: Int) {
        progress = .init(
            phase: count == 1 ? value.phase : "版本 \(index + 1)/\(count) · " + value.phase,
            fraction: (Double(index) + value.fraction) / Double(count), remaining: value.remaining)
    }
    private func waitForConnection(_ channels: [FilmTransfer.Channel]) async throws {
        let began = ContinuousClock.now
        var pending = channels
        while !pending.isEmpty {
            try Task.checkCancellation()
            pending.removeAll { channel in
                if let message = channel.status("result") {
                    states[channel.platform] = message
                    return true
                }
                if channel.status("state") == "已连接" {
                    states[channel.platform] = "已连接"
                    return true
                }
                if began.duration(to: .now) > .seconds(50) {
                    states[channel.platform] = "未连接，请检查登录和网站权限。旧版扩展需从「定位浏览器扩展」所示目录重新加载一次。"
                    return true
                }
                return false
            }
            if !pending.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
        }
    }
    private func waitForUpload(_ channels: [FilmTransfer.Channel]) async throws {
        var pending = channels
        var last = Dictionary(uniqueKeysWithValues: channels.map { ($0.platform, ContinuousClock.now) })
        progress = .init(phase: "等待视频交接", fraction: 1)
        while !pending.isEmpty {
            try Task.checkCancellation()
            pending.removeAll { channel in
                let site = channel.platform
                if let result = channel.status("result") {
                    if result == "ok" {
                        confirmed.insert(site)
                        states[site] = "已进入编辑页，尚未发布"
                    } else {
                        states[site] = result
                    }
                    return true
                }
                if let text = channel.status("state"), states[site] != text {
                    last[site] = .now
                    states[site] = text
                    progress = .init(phase: site.title + " · " + text, fraction: 1)
                }
                let seconds = states[site]?.contains("处理") == true ? 1200 : 300
                if let tick = last[site], tick.duration(to: .now) > .seconds(seconds) {
                    try? Data().write(to: channel.file("cancel"))
                    states[site] = "结果未知，重试前请先核对网页。"
                    return true
                }
                return false
            }
            if !pending.isEmpty { try await Task.sleep(for: .milliseconds(350)) }
        }
    }
    func retry(store: AssetStore) { start(pending, revision: revision, store: store, retry: true) }
    func saveForManual(_ platform: CreatorPlatform, title: String) {
        guard let movie = pending.first(where: { $0.sites.contains(platform) })?.job?.movie else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = BatchExport.safeName(title) + ".mp4"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await Task.detached {
                    try atomicOutput(url) { try FileManager.default.copyItem(at: movie, to: $0) }
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([url])
                NSWorkspace.shared.open(URL(string: platform.videoPage)!)
                localURL = url
            } catch { self.error = error.localizedDescription }
        }
    }
}
