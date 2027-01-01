import AppKit
import SwiftUI

struct FilmExportSheet: View {
    let work: FilmWorkspace
    @ObservedObject var delivery: FilmDelivery
    @State private var local = true
    @State private var subtitles = false
    @State private var subtitleIssue = ""
    @State private var codec = FilmCodec.h264
    @State private var sites = Set<CreatorPlatform>()
    @State private var rates = [CreatorPlatform: Int]()
    @State private var bitrate = 8
    @State private var edge = 1920
    private struct CheckKey: Equatable {
        let revision: UInt64
        let edge: Int
    }
    @State private var warnings = [String]()
    @State private var plan: FilmPlan?
    @State private var issue = ""
    @State private var expanded = false
    @State private var reviewed = false
    private var title: String { work.studio?.project?.name ?? "漫画视频" }
    private var incompatibility: String? {
        guard let plan else { return nil }
        return CreatorPlatform.allCases.filter(sites.contains).compactMap { $0.filmIssue(plan) }.first
    }
    private var versionCount: Int {
        var versions = Set(sites.map { rates[$0] ?? bitrate * 1_000_000 })
        if local && codec == .hevc { return versions.count + 1 }
        if local { versions.insert(bitrate * 1_000_000) }
        return versions.count
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("合成一个视频").font(.title2.bold())
                Spacer()
                if local {
                    Picker("本地编码", selection: $codec) {
                        ForEach(FilmCodec.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.fixedSize().help("HEVC 可用于本地存档。平台版本始终使用 H.264。")
                }
                Label("30 fps · SDR", systemImage: "film")
                if plan?.hasSound == true { Text("AAC · 48 kHz") }
            }
            if let plan {
                HStack {
                    Text("\(plan.shots.count) 页").bold()
                    Text(
                        "→  \(FilmClock.time(plan.duration))  ·  \(Int(plan.size.width)) × \(Int(plan.size.height))  ·  MP4"
                    )
                    Spacer()
                    Text("预计 " + ByteCountFormatter.string(fromByteCount: plan.estimatedBytes, countStyle: .file))
                }.monospacedDigit()
            }
            Divider()
            if delivery.running || !delivery.pending.isEmpty {
                status
            } else {
                destination
                if let plan { review(plan) } else if issue.isEmpty { ProgressView("检查素材、字体和对白…") }
                if let error = delivery.error { Text(error).foregroundStyle(.orange) }
                if let result = delivery.result { Text(result).foregroundStyle(.secondary) }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).lineLimit(3) }
            if local && subtitles && !subtitleIssue.isEmpty { Text(subtitleIssue).foregroundStyle(.red) }
            if let incompatibility { Text(incompatibility).foregroundStyle(.orange) }
            Divider()
            HStack {
                Button(delivery.running ? "继续编辑" : "关闭") { work.panel = nil }.keyboardShortcut(.cancelAction)
                if !delivery.running, delivery.pending.isEmpty,
                    work.lines.contains(where: { $0.pending || $0.stale })
                {
                    Button("文本转语音…") {
                        work.openSpeech(ids: Set(work.lines.filter { $0.pending || $0.stale }.map(\.id)))
                    }.disabled(work.voiceTaskLabel != nil)
                }
                Spacer()
                if delivery.running {
                    Button("停止任务") { delivery.cancel() }
                } else if !delivery.pending.isEmpty {
                    Button("清理临时成片") {
                        delivery.discard()
                        delivery.dismiss()
                    }
                    Button("只重试未确认站点") {
                        guard
                            work.studio?.confirm(
                                "确认网页尚未收到视频？",
                                "将使用原成片，跳过已成功站点。请先核对账号和网页，避免重复上传。", action: "重试原成片") == true
                        else { return }
                        delivery.retry(store: work.store)
                    }
                } else {
                    Button(sites.isEmpty ? "保存 MP4…" : "导出并送到创作者中心") { start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            plan == nil || !(plan?.blockers.isEmpty ?? false) || versionCount == 0
                                || incompatibility != nil
                                || (!warnings.isEmpty && !reviewed) || !issue.isEmpty)
                }
            }
        }
        .frame(width: 570).padding(22)
        .onAppear {
            bitrate = work.draft.bitrate / 1_000_000
            edge = work.draft.outputEdge ?? 1920
        }
        .task(id: CheckKey(revision: work.revision, edge: edge)) { await preflight() }
        .onChange(of: bitrate) { _, value in plan?.bitrate = value * 1_000_000 }
        .onChange(of: delivery.confirmed) { _, sent in sites.subtract(sent) }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("视频长边", selection: $edge) {
                Text("1,280 px").tag(1280)
                Text("1,920 px").tag(1920)
                Text("3,840 px · 4K").tag(3840)
            }.pickerStyle(.segmented)
            if edge == 3840 {
                Text("4K 需要更多内存和编码时间，建议按画面细节提高码率。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Toggle("本地", isOn: $local)
                ForEach(CreatorPlatform.allCases, id: \.self) { site in
                    Toggle(
                        site.title,
                        isOn: Binding(
                            get: { sites.contains(site) },
                            set: { on in
                                if on { sites.insert(site) } else { sites.remove(site) }
                            }))
                }
                Spacer()
                Stepper("码率 \(bitrate) Mb/s", value: $bitrate, in: 1...64)
            }
            if local {
                Toggle("同时导出 SRT 字幕", isOn: $subtitles)
                    .disabled(plan?.shots.contains { !$0.lines.isEmpty } != true)
                    .help("按对白原文和实际时间在本地 MP4 旁保存同名 UTF-8 字幕")
            }
            if !sites.isEmpty {
                CreatorBrowserPicker()
                Text("将交给所选浏览器当前登录的创作者账号，请先核对。仅导入编辑页，不自动发布。平台处理及限制以当前网页为准。")
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                HStack {
                    Button("定位浏览器扩展") {
                        Task {
                            do { try await CreatorExtension.reveal() }
                            catch { delivery.error = error.localizedDescription }
                        }
                    }
                    Button(expanded ? "收起分站码率" : "分站码率…") { expanded.toggle() }
                    Spacer()
                    Text(versionCount > 1 ? "需编码 \(versionCount) 个版本，耗时与空间增加" : "相同规格只编码一次")
                        .foregroundStyle(.secondary)
                }.font(.callout)
                if expanded {
                    ForEach(CreatorPlatform.allCases.filter(sites.contains), id: \.self) { site in
                        Picker(
                            site.title,
                            selection: Binding(get: { rates[site] ?? 0 }, set: { rates[site] = $0 == 0 ? nil : $0 })
                        ) {
                            Text("跟随主版本").tag(0)
                            ForEach([4, 6, 8, 10, 12, 16], id: \.self) { Text("\($0) Mb/s").tag($0 * 1_000_000) }
                        }
                    }
                }
            }
        }
    }
    private func review(_ plan: FilmPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !plan.blockers.isEmpty || !warnings.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(plan.blockers.enumerated()), id: \.offset) { _, text in
                            Text(text).foregroundStyle(.red)
                        }
                        ForEach(Array(warnings.enumerated()), id: \.offset) { _, text in
                            Text(text).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 116)
                if !warnings.isEmpty {
                    HStack {
                        Toggle("已核对提示，按当前效果导出", isOn: $reviewed)
                        Spacer()
                        if work.lines.contains(where: \.pending) {
                            Button("待配音全部转无声") {
                                let ids = Set(work.lines.filter(\.pending).map(\.id))
                                work.edit("确认无声对白") { value in for id in ids { value.edit(id) { $0.silent = true } } }
                            }
                        }
                    }
                }
            }
            if work.draft.music != nil { Text("请确认所选音乐的使用权。").foregroundStyle(.secondary) }
        }
    }
    private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            if delivery.running {
                ProgressView(value: delivery.progress.fraction)
                Text(delivery.progress.phase)
            }
            if work.revision != delivery.revision { Text("草稿已修改。本次任务仍使用开始时的版本。").foregroundStyle(.orange) }
            ForEach(CreatorPlatform.allCases, id: \.self) { site in
                if let text = delivery.states[site] {
                    HStack {
                        Text(site.title).bold()
                        Text(text).lineLimit(3)
                        Spacer()
                        if delivery.retained.contains(site) && !delivery.running {
                            Button("保存并手动上传") { delivery.saveForManual(site, title: title) }
                        }
                    }
                }
            }
            if let error = delivery.error { Text(error).foregroundStyle(.orange) }
            if let result = delivery.result { Text(result) }
            if !delivery.pending.isEmpty {
                Text("失败成片缓存最多保留 24 小时。清理只影响临时副本，已保存的文件和网页草稿会保留。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func preflight() async {
        let snapshot = work.book
        let draft = work.draft
        let store = work.store
        let requested = edge
        issue = ""
        plan = nil
        reviewed = false
        do {
            let inventory = FontCatalog.shared.inventory
            let fonts = inventory.ready ? inventory : await Task.detached { FontInventory.read() }.value
            guard !Task.isCancelled else { return }
            if !inventory.ready { FontCatalog.shared.install(fonts) }
            let (compiled, list) = try await Task.detached {
                let plan = try FilmPlan(book: snapshot, draft: draft, store: store, edge: requested)
                let selected = Publication(pages: plan.shots.map(\.page))
                let found = ExportWarning.scan(selected, numbers: snapshot.pageNumbers, fonts: fonts)
                return (plan, found.map { "第 \($0.number) 页 · \($0.title) · \($0.message)" })
            }.value
            guard !Task.isCancelled else { return }
            warnings = list + compiled.notes
            plan = compiled
            plan?.bitrate = bitrate * 1_000_000
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
    private func start() {
        guard let plan, !delivery.running else { return }
        subtitleIssue = ""
        var output: URL?
        var sidecar: FilmSubtitles?
        if local {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = BatchExport.safeName(title) + ".mp4"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            if subtitles && plan.shots.contains(where: { !$0.lines.isEmpty }) {
                let srt = FilmSubtitles.url(beside: url)
                let replace = FileManager.default.fileExists(atPath: srt.path)
                if replace {
                    guard let info = try? srt.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                          info.isRegularFile == true, info.isSymbolicLink != true else {
                        subtitleIssue = "同名字幕位置不是普通文件，请更换文件名。"
                        return
                    }
                    guard work.studio?.confirm("替换“\(srt.lastPathComponent)”？",
                        "已有同名字幕，替换后无法恢复原内容。", action: "替换") == true else { return }
                }
                sidecar = FilmSubtitles(replace: replace)
            }
            output = url
        }
        if work.draft.bitrate != plan.bitrate || (work.draft.outputEdge ?? 1920) != edge {
            work.edit("视频输出参数") {
                $0.bitrate = plan.bitrate
                $0.outputEdge = edge
            }
        }
        delivery.start(
            FilmDelivery.groups(plan, sites: sites, local: output, rates: rates, codec: codec, subtitles: sidecar),
            revision: work.revision, store: work.store)
        work.panel = nil
    }
}
