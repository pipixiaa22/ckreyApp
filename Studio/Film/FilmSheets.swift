import AppKit
import SwiftUI

struct FilmPagePicker: View {
    let work: FilmWorkspace
    let studio: Studio
    @State private var text = ""
    @State private var ordering = false
    @State private var error = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("视频选页").font(.title2.bold())
            HStack {
                Button("当前页") { text = "\(studio.pageIndex + 1)" }
                Button("全部页") { text = "1-\(studio.pageCount)" }
                Spacer()
                Button("勾选与排序…") { ordering = true }
            }
            TextField("指定页码，如 8,2,5 或 1-3,5", text: $text).textFieldStyle(.roundedBorder)
            Text("顺序只作用于视频。保留原项目页序，已选页面会保留配音和取景。")
                .foregroundStyle(.secondary).font(.callout)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Button("取消") { work.panel = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("应用到视频") {
                    do {
                        let ids = try ExportPlan.parse(text, in: studio.publication)
                        work.choosePages(ids)
                        work.panel = nil
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 435).padding(22)
            .onAppear {
                text = work.draft.scenes.compactMap { studio.publication.pageNumbers[$0.page].map(String.init) }.joined(
                    separator: ",")
            }
            .sheet(isPresented: $ordering) {
                let ids = (try? ExportPlan.parse(text, in: studio.publication)) ?? []
                ExportOrderSheet(
                    studio: studio, plan: ExportPlan(scope: .specified, orderedIDs: ids, revision: studio.revision)
                ) {
                    text = $0.numbers(in: studio.publication)
                    error = ""
                }
            }
    }
}

struct FilmSceneSheet: View {
    let work: FilmWorkspace
    @State private var cameraTab = false
    @State private var still = 0.0
    @State private var stillMax = 30.0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("镜头与转场").font(.title2.bold())
                Spacer()
                Text(work.page?.title ?? "").foregroundStyle(.secondary)
            }
            if let page = work.page, !page.artwork.videos.isEmpty {
                Text("使用静帧，原视频的声音不带入成片。").font(.callout).foregroundStyle(.secondary)
                HStack {
                    FilmSlider("取帧时间", initial: still, range: 0...stillMax) { value in
                        still = value
                        work.editScene("固定视频静帧") { $0.stillTime = FilmClock.samples(value) }
                    }
                    Button("确认静帧") { work.editScene("固定视频静帧") { $0.stillTime = FilmClock.samples(still) } }
                }
            }
            let scene = work.scene
            HStack(alignment: .top, spacing: 20) {
                FilmSheetPreview(player: work.player).frame(width: 192, height: 285)
                VStack(alignment: .leading, spacing: 14) {
                    StudioTabs(title: "镜头设置", options: [false, true], selection: $cameraTab) {
                        $0 ? "运镜" : "时长与转场"
                    }
                    if cameraTab {
                        FilmCameraControls(work: work)
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            Picker(
                                "取景",
                                selection: Binding(
                                    get: { work.scene.fill },
                                    set: { fill in
                                        work.editScene("填满画面") { $0.fill = fill }
                                    })
                            ) {
                                Text("完整画面").tag(false)
                                Text("裁切填满").tag(true)
                            }.pickerStyle(.segmented).disabled((scene.camera ?? .static) != .static)
                            if (scene.camera ?? .static) != .static {
                                Text("运镜已启用，取景位置由运镜控制。").font(.caption).foregroundStyle(.secondary)
                            } else if scene.fill {
                                FilmSlider("水平取景", initial: scene.panX * 100, range: -100...100, unit: "%") { value in
                                    work.editScene("水平取景") { $0.panX = value / 100 }
                                }
                                FilmSlider("垂直取景", initial: scene.panY * 100, range: -100...100, unit: "%") { value in
                                    work.editScene("垂直取景") { $0.panY = value / 100 }
                                }
                            }
                            if scene.cues.isEmpty {
                                FilmSlider("停留", initial: FilmClock.seconds(scene.emptyDuration), range: 0.1...30) { v in
                                    work.editScene("调整停留") { $0.emptyDuration = FilmClock.samples(v) }
                                }
                            } else {
                                FilmSlider("页首原画", initial: FilmClock.seconds(scene.lead), range: 0...10) { v in
                                    work.editScene("页首原画") { $0.lead = FilmClock.samples(v) }
                                }
                                FilmSlider("页尾停留", initial: FilmClock.seconds(scene.tail), range: 0...10) { v in
                                    work.editScene("页尾停留") { $0.tail = FilmClock.samples(v) }
                                }
                            }
                            FilmSlider("全片框淡入", initial: FilmClock.seconds(work.draft.boxFade), range: 0...2) { v in
                                work.edit("气泡淡入") { $0.boxFade = FilmClock.samples(v) }
                            }
                            Divider()
                            Picker(
                                "转场",
                                selection: Binding(
                                    get: { scene.transition },
                                    set: { t in
                                        work.editScene("更改转场") { $0.transition = t }
                                    })
                            ) { ForEach(FilmTransition.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
                            if scene.transition != .cut {
                                FilmSlider("转场时长", initial: FilmClock.seconds(scene.transitionLength), range: 0.05...3) { v in
                                    work.editScene("调整转场时长") { $0.transitionLength = FilmClock.samples(v) }
                                }
                            }
                            Button("将此转场用于全部页面") {
                                work.edit("应用全部转场") { draft in
                                    for i in draft.scenes.indices {
                                        draft.scenes[i].transition = scene.transition
                                        draft.scenes[i].transitionLength = scene.transitionLength
                                    }
                                }
                            }
                        }
                    }
                }
            }
            let notes =
                work.plan?.notes.filter { $0.hasPrefix("第 \(work.shot?.number ?? 0) 页") && $0.contains("取景") } ?? []
            if !notes.isEmpty { Text(notes.joined(separator: " ")).foregroundStyle(.orange).lineLimit(2) }
            Divider()
            HStack {
                Button("播放本页") { work.playPage() }
                Button("查看页尾") { if let shot = work.shot { work.player.seek(shot.end - 1) } }
                Spacer()
                Button("完成") { work.panel = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 610).padding(22)
        .task {
            still = FilmClock.seconds(work.scene.stillTime ?? 0)
            if let page = work.page, !page.artwork.videos.isEmpty,
                let bank = try? await PageResourceProvider(store: work.store).resources(
                    for: page, number: 1, purpose: .preview)
            {
                stillMax = max(
                    0.1,
                    page.artwork.videos.compactMap { item in
                        bank.movie(item.media.video).map { Timeline(item.media, $0).duration }
                    }.max() ?? 30)
            }
        }
        .onDisappear { work.player.pause() }
    }
}

struct FilmSheetPreview: View {
    let player: FilmPlayback
    var body: some View {
        ZStack {
            Color.black.opacity(0.9)
            if let image = player.image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                ProgressView().controlSize(.small)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

struct FilmMusicSheet: View {
    let work: FilmWorkspace
    func set(_ label: String, _ change: (inout FilmMusic) -> Void) {
        work.edit(label) { if $0.music != nil { change(&$0.music!) } }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("背景音乐").font(.title2.bold())
                Spacer()
                Button("选择本地音频…") { work.pickAudio(.music) }
            }
            if let music = work.draft.music {
                Text(music.clip.source.name).lineLimit(1)
                FilmTrimView(
                    source: music.clip.source, peaks: work.waveforms[music.clip.source.ref] ?? [],
                    lower: music.clip.lower, upper: music.clip.upper
                ) { range in
                    set("截取音乐") {
                        $0.clip.lower = range.lowerBound
                        $0.clip.upper = range.upperBound
                    }
                }
                FilmSlider(
                    "开始时间", initial: FilmClock.seconds(music.start),
                    range: 0...max(0.1, FilmClock.seconds(work.plan?.duration ?? 48000))
                ) { v in
                    set("调整配乐起点") { $0.start = FilmClock.samples(v) }
                }
                FilmSlider("配乐音量", initial: music.gain * 100, range: 0...200, unit: "%") { v in
                    set("配乐音量") { $0.gain = v / 100 }
                }
                FilmSlider("淡入时间", initial: FilmClock.seconds(music.fadeIn), range: 0...15) { v in
                    set("音乐淡入") { $0.fadeIn = FilmClock.samples(v) }
                }
                FilmSlider("淡出时间", initial: FilmClock.seconds(music.fadeOut), range: 0...15) { v in
                    set("音乐淡出") { $0.fadeOut = FilmClock.samples(v) }
                }
                Toggle("短于成片时循环播放", isOn: Binding(get: { music.loop }, set: { v in set("循环配乐") { $0.loop = v } }))
                Toggle(
                    "有人说话时降低音乐 10 dB", isOn: Binding(get: { music.duck }, set: { v in set("自动降低音乐") { $0.duck = v } }))
                HStack {
                    Button("试听合成") {
                        work.player.solo = .all
                        work.player.toggle()
                    }
                    Button("停止") { work.player.pause() }
                    Spacer()
                    Button("移除音乐", role: .destructive) { work.edit("移除配乐") { $0.music = nil } }
                }
            } else {
                ContentUnavailableView(
                    "拖入一首本地音乐", systemImage: "music.note",
                    description: Text("按成片长度自动裁尾，也可以选择循环或手动设置区间。")
                )
                .frame(height: 190)
            }
            if work.loading { ProgressView("导入中…") }
            if let error = work.problem { Text(error).foregroundStyle(.red) }
            Divider()
            HStack {
                Text("请确认你有权在成片中使用所选音乐。").foregroundStyle(.secondary)
                Spacer()
                Button("完成") { work.panel = nil }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 465).padding(22)
            .dropDestination(for: URL.self) { urls, _ in
                work.ingest(urls, into: .music)
                return true
            }
            .onDisappear { work.player.pause() }
    }
}

struct FilmOverview: View {
    let work: FilmWorkspace
    @State private var filter = 0
    @State private var query = ""
    private func matches(_ line: FilmCue) -> Bool {
        let role = work.draft.role(line)?.name ?? ""
        return
            (query.isEmpty || line.text.localizedCaseInsensitiveContains(query)
            || role.localizedCaseInsensitiveContains(query))
            && (filter == 0 || (filter == 1 && line.active != nil && !line.stale) || (filter == 2 && line.silent)
                || (filter == 3 && (line.pending || line.stale || work.failures[line.id] != nil)))
            && (filter == 0 || work.playable(line))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("全片对白").font(.title2.bold())
                Spacer()
                TextField("搜索台词或角色", text: $query).textFieldStyle(.roundedBorder).frame(width: 240)
            }
            Picker("筛选", selection: $filter) {
                Text("全部").tag(0)
                Text("已配音").tag(1)
                Text("静默").tag(2)
                Text("待处理").tag(3)
            }.pickerStyle(.segmented).labelsHidden()
            List {
                ForEach(work.draft.scenes) { scene in
                    ForEach(scene.cues.filter(matches)) { cue in
                        HStack {
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { work.checked.contains(cue.id) },
                                    set: { on in
                                        if on { work.checked.insert(cue.id) } else { work.checked.remove(cue.id) }
                                    })
                            ).labelsHidden()
                            Button {
                                work.selectCue(cue.id)
                                work.panel = nil
                            } label: {
                                HStack {
                                    Text("第 \(work.book.pageNumbers[scene.page] ?? 0) 页").foregroundStyle(.secondary)
                                    Text(work.draft.role(cue)?.name ?? "未指定").frame(width: 80, alignment: .leading)
                                    Text(cue.text).lineLimit(1)
                                    Spacer()
                                    Text(work.playable(cue) ? cue.state : "已停用")
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.frame(height: 310)
            HStack {
                Text("已选 \(work.checked.count) 句")
                Button("全选筛选结果") { work.checked = Set(work.lines.filter(matches).map(\.id)) }
                Button("清空") { work.checked.removeAll() }
                Spacer()
                Button("指定角色") { work.panel = .roles }.disabled(work.checked.isEmpty)
                Button("文本转语音") { work.openSpeech() }.disabled(work.checked.isEmpty || work.voiceTaskLabel != nil)
                Button("完成") { work.panel = nil }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 580).padding(22)
            .onAppear { filter = work.overviewFilter }
    }
}
