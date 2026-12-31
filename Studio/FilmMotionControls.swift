import SwiftUI

struct FilmCameraControls: View {
    let work: FilmWorkspace
    @State private var end = true
    private enum Mode: String, CaseIterable {
        case fixed = "静态", pan = "推拉摇移", panels = "按分格运镜"
    }
    private var mode: Mode {
        switch work.scene.camera {
        case nil, .static: .fixed
        case .kenBurns: .pan
        case .panelTour: .panels
        }
    }

    private func seek(_ ending: Bool) {
        guard let shot = work.shot else { return }
        work.player.seek(ending ? shot.end - 1 : shot.start)
    }
    private func set(_ new: Mode) {
        guard mode != new else { return }
        if new == .pan { seek(end) }
        work.editScene("调整运镜") { scene in
            switch new {
            case .fixed: scene.camera = nil
            case .pan:
                scene.camera = .kenBurns(startRect: FilmCamera.full,
                    endRect: CGRect(x: 0.17, y: 0.17, width: 0.66, height: 0.66), easing: .smooth)
            case .panels: scene.camera = .panelTour
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            StudioTabs(title: "运镜", options: Mode.allCases, selection: Binding(get: { mode }, set: { set($0) })) {
                $0.rawValue
            }
            switch work.scene.camera {
            case nil, .static:
                Text("保持镜头不动，使用「时长与转场」中的完整画面或裁切位置。")
                    .foregroundStyle(.secondary)
            case .panelTour:
                if let count = work.page?.artwork.page?.panels.count, count > 0 {
                    Label("本页共 \(count) 格", systemImage: "rectangle.split.3x1").font(.headline)
                    Text("按发言时间移向对应气泡所在的分格。其余分格按版式阅读顺序在停顿时展示。")
                        .foregroundStyle(.secondary)
                } else {
                    Text("本页没有分格，会保留静态取景。可在画布设置分格，或改用推拉摇移。").foregroundStyle(.orange)
                }
            case .kenBurns(let start, let finish, let easing):
                StudioTabs(title: "取景框", options: [false, true], selection: $end) { $0 ? "结束" : "起始" }
                    .onChange(of: end) { _, value in seek(value) }
                let box = end ? finish : start
                frameSliders(box) { rect in
                    seek(end)
                    work.editScene(end ? "设置结束取景框" : "设置起始取景框") {
                        $0.camera = .kenBurns(startRect: end ? start : rect, endRect: end ? rect : finish, easing: easing)
                    }
                }
                HStack {
                    Picker("速度", selection: Binding(get: { easing }, set: { value in
                        work.editScene("调整运镜速度") {
                            $0.camera = .kenBurns(startRect: start, endRect: finish, easing: value)
                        }
                    })) {
                        ForEach(FilmEasing.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    Button("交换起止") {
                        work.editScene("反向运镜") {
                            $0.camera = .kenBurns(startRect: finish, endRect: start, easing: easing)
                        }
                    }
                }
                Text("宽高按原页百分比计算。水平和垂直位置以可移动范围为准，画面保持原比例。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, minHeight: 285, alignment: .topLeading)
    }

    private func frameSliders(_ box: CGRect, change: @escaping (CGRect) -> Void) -> some View {
        let x = box.width < 1 ? box.minX / (1 - box.width) : 0.5
        let y = box.height < 1 ? box.minY / (1 - box.height) : 0.5
        return VStack(spacing: 10) {
            FilmSlider("取景宽度", initial: 100 * box.width, range: 1...100, unit: "%") { value in
                let w = value / 100
                change(CGRect(x: (1 - w) * x, y: box.minY, width: w, height: box.height))
            }
            FilmSlider("取景高度", initial: 100 * box.height, range: 1...100, unit: "%") { value in
                let h = value / 100
                change(CGRect(x: box.minX, y: (1 - h) * y, width: box.width, height: h))
            }
            FilmSlider("水平位置", initial: 100 * x, range: 0...100, unit: "%") { value in
                change(CGRect(x: (1 - box.width) * value / 100, y: box.minY, width: box.width, height: box.height))
            }.disabled(box.width >= 1)
            FilmSlider("垂直位置", initial: 100 * y, range: 0...100, unit: "%") { value in
                change(CGRect(x: box.minX, y: (1 - box.height) * value / 100, width: box.width, height: box.height))
            }.disabled(box.height >= 1)
        }
    }
}

struct FilmEntranceControls: View {
    let work: FilmWorkspace
    let cue: FilmCue

    var body: some View {
        if cue.target != nil && cue.display != .always {
            Picker("入场", selection: Binding(get: { cue.entrance ?? .fade }, set: { value in
                work.editCue(cue.id, "调整气泡入场") { $0.entrance = value == .fade ? nil : value }
            })) {
                ForEach(FilmEntrance.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).help("使用镜头设置中的框淡入时长，双联气泡共用首次入场")
            if cue.display == .letters {
                HStack {
                    Toggle("卡拉 OK 高亮", isOn: Binding(get: { cue.karaoke != nil }, set: { enabled in
                        work.editCue(cue.id, "逐字高亮") { $0.karaoke = enabled ? .coral : nil }
                    }))
                    if let palette = cue.karaoke {
                        Picker("已读与当前字", selection: Binding(get: { palette }, set: { value in
                            work.editCue(cue.id, "调整高亮颜色") { $0.karaoke = value }
                        })) {
                            ForEach(FilmKaraoke.allCases, id: \.self) { Text($0.rawValue) }
                        }.labelsHidden().help("第一种颜色用于已读文字，第二种用于当前字")
                    }
                }
            }
        }
    }
}

struct FilmEffectsSheet: View {
    @Bindable var work: FilmWorkspace
    private var all: [FilmEffect] { work.draft.effects ?? [] }
    private var active: FilmEffect? { all.first { $0.id == work.effectID } ?? all.first }
    private func edit(_ id: UUID, _ name: String, _ change: (inout FilmEffect) -> Void) {
        work.edit(name) { draft in
            if let i = draft.effects?.firstIndex(where: { $0.id == id }) { change(&draft.effects![i]) }
        }
    }
    private func anchor(_ id: UUID?) -> Int {
        guard let id else { return 0 }
        return work.plan?.shots.lazy.flatMap(\.lines).first { $0.cue.id == id }?.start ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("音效轨").font(.title2.bold())
                Text("\(all.count) 段").foregroundStyle(.secondary)
                Spacer()
                Button("在播放头添加音效…") { work.pickAudio(.effect) }.disabled(work.loading)
            }
            if let effect = active {
                HStack(alignment: .top, spacing: 18) {
                    List(all, selection: $work.effectID) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.clip.source.name).lineLimit(1).truncationMode(.middle)
                            Text(item.cue == nil ? "固定时间" : "跟随对白").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4).tag(item.id)
                    }.frame(width: 172).clipShape(RoundedRectangle(cornerRadius: 10))
                    controls(effect).id(effect.id)
                }.frame(height: 340)
            } else {
                ContentUnavailableView("拖入本地音效", systemImage: "waveform.path",
                    description: Text("可以叠加多段录音，固定在全片时间或跟随某句对白。"))
                    .frame(height: 200)
            }
            if work.loading { ProgressView("正在导入音效…") }
            if let problem = work.problem { Text(problem).foregroundStyle(.red).lineLimit(2) }
            Divider()
            HStack {
                Text("片头前与片尾后的部分不参与混音，源录音保留。")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("完成") { work.panel = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 630).padding(22)
        .onAppear { if let active { work.effectID = active.id } }
        .onDisappear { work.player.pause(); work.player.stopAudition() }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            work.ingest(urls, into: .effect)
            return true
        }
    }

    private func controls(_ effect: FilmEffect) -> some View {
        let id = effect.id
        let clip = effect.clip
        let base = anchor(effect.cue)
        let duration = work.plan?.duration ?? FilmClock.rate
        let scheduled = work.plan?.effects.first { $0.id == id }
        return VStack(alignment: .leading, spacing: 12) {
            Text(clip.source.name).font(.headline).lineLimit(1).truncationMode(.middle)
            FilmTrimView(source: clip.source, peaks: work.waveforms[clip.source.ref] ?? [],
                         lower: clip.lower, upper: clip.upper) { range in
                edit(id, "裁剪音效") { $0.clip.lower = range.lowerBound; $0.clip.upper = range.upperBound }
            }
            Picker("锚点", selection: Binding(get: { effect.cue }, set: { value in
                let start = value == nil ? (base + effect.offset).bounded(0, FilmClock.limit) : 0
                edit(id, "绑定音效") { $0.cue = value; $0.offset = start }
            })) {
                Text("全片时间").tag(UUID?.none)
                ForEach(work.lines) { cue in Text(String(cue.text.prefix(26))).tag(Optional(cue.id)) }
                if let cue = effect.cue, !work.lines.contains(where: { $0.id == cue }) {
                    Text("对白未启用").tag(Optional(cue))
                }
            }
            let minTime = effect.cue == nil ? 0 : min(-base, effect.offset)
            let maxTime = max(480, duration - base, effect.offset)
            FilmSlider(effect.cue == nil ? "开始时间" : "相对句首", initial: FilmClock.seconds(effect.offset),
                       range: FilmClock.seconds(minTime)...FilmClock.seconds(maxTime)) { value in
                edit(id, "调整音效位置") { $0.offset = FilmClock.samples(value) }
            }
            FilmSlider("音量", initial: effect.gain * 100, range: 0...200, unit: "%") { value in
                edit(id, "调整音效音量") { $0.gain = value / 100 }
            }
            if let scheduled {
                Text("全片 \(FilmClock.time(scheduled.start)) – \(FilmClock.time(scheduled.end))")
                    .monospacedDigit().foregroundStyle(.secondary)
            } else if work.plan != nil {
                Text("音效超出成片或绑定的对白未启用。").foregroundStyle(.orange)
            }
            HStack {
                Button("试听片段") {
                    work.player.audition(FilmTake(clips: [clip], transcript: ""), store: work.store)
                }
                Button("试听合成") {
                    guard let scheduled else { return }
                    work.player.solo = .all
                    work.player.play(max(0, scheduled.start - 9600)..<min(duration, scheduled.end + 9600))
                }.disabled(scheduled == nil)
                Button("停止") { work.player.pause(); work.player.stopAudition() }
                Spacer()
                Button("移除", role: .destructive) {
                    work.edit("移除音效") {
                        $0.effects?.removeAll { $0.id == id }
                        if $0.effects?.isEmpty == true { $0.effects = nil }
                    }
                    work.effectID = all.first?.id
                }
            }
        }
    }
}
