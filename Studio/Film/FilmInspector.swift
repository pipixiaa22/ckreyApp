import SwiftUI

struct FilmInspector: View {
    let work: FilmWorkspace
    @State private var hovered = false
    @Environment(\.studioReduceMotion) private var reduced
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("对白与配音").font(.headline)
                Spacer()
                Button("角色与音色") { work.panel = .roles }
                Button {
                    work.overview()
                } label: {
                    Image(systemName: "list.bullet.rectangle")
                }.help("全片对白")
            }.padding(.horizontal, 14).frame(height: 46)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        progress
                        if work.modeHint { introduction }
                        HStack {
                            Text("出场顺序").font(.headline)
                            Spacer()
                            Button(work.ordering == nil ? "按顺序点选" : "完成排序") {
                                if work.ordering != nil {
                                    work.finishOrder()
                                } else {
                                    work.player.pause()
                                    work.assigningRole = nil
                                    work.ordering = []
                                }
                            }.disabled(work.scene.cues.isEmpty)
                            Menu {
                                Button("按分格建议顺序") { work.suggestOrder() }
                                Button("确认当前顺序") { work.setOrder(work.scene.cues.map(\.id)) }
                                Button("批量设为无声") {
                                    work.editScene("本页无声") { scene in
                                        for i in scene.cues.indices where scene.cues[i].pending {
                                            scene.cues[i].silent = true
                                        }
                                    }
                                }
                                if work.ordering != nil { Button("放弃排序") { work.ordering = nil } }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton).frame(width: 26)
                        }
                        if let page = work.page, !page.artwork.videos.isEmpty && work.scene.stillTime == nil {
                            Button("含视频素材 · 选取静帧…") { work.panel = .scene }.foregroundStyle(.orange)
                        }
                        if let first = work.plan?.notes.first(where: {
                            $0.hasPrefix("第 \(work.shot?.number ?? 0) 页") && $0.contains("取景")
                        }) {
                            Button(first + " 调整取景…") { work.panel = .scene }.foregroundStyle(.orange)
                        }
                        let cues = work.scene.cues
                        ReorderStack(
                            ids: cues.map(\.id), axis: .vertical, length: FilmRow.height, spacing: 5, scroll: proxy,
                            move: { id, index in work.moveCue(id, to: cues[index].id) }
                        ) { index in
                            FilmRow(work: work, cue: cues[index], index: index)
                        }.id(work.sceneID)
                        if !work.scene.ordered && work.scene.cues.count > 1 && work.ordering == nil {
                            Label("请检查顺序，拖动行可调整。", systemImage: "arrow.up.arrow.down")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Menu("添加发言") {
                                Button("添加旁白…") {
                                    if let text = work.studio?.prompt("旁白内容", initial: "") {
                                        work.add(FilmCue(target: nil, text: text))
                                    }
                                }
                                ForEach(work.availableCues) { line in
                                    Button(String(line.text.prefix(24))) { work.add(line) }
                                }
                            }
                            if !work.checked.isEmpty {
                                Menu("已选 \(work.checked.count) 句") {
                                    ForEach(work.draft.roles) { role in
                                        Button("指定为" + role.name) { work.assign(role.id, to: work.checked) }
                                    }
                                    Button("新建角色…") { work.panel = .roles }
                                    Button("为所选句生成语音…") { work.openSpeech(ids: work.checked) }
                                        .disabled(work.voiceTaskLabel != nil)
                                    Button("为所选句分配录音…") { work.pickAudio(.cue(nil)) }
                                    Button("用一条长录音分句…") { work.pickAudio(.split(work.selectedLines.map(\.id))) }
                                        .disabled(work.selectedLines.count < 2)
                                    Button("取消选择") { work.checked = [] }
                                }
                            }
                        }
                        if let cue = work.cue {
                            Divider()
                            detail(cue).id("detail-" + cue.id.uuidString)
                                .studioReveal(on: cue.id, y: 4, from: 0.65)
                        }
                    }.padding(13)
                }
                .studioScrollFade()
                .onChange(of: work.cueID) { _, id in
                    if let id {
                        withAnimation(reduced ? nil : StudioMotion.change) { proxy.scrollTo(id) }
                    }
                }
            }
            Divider()
            HStack {
                Menu("配音文件") {
                    Button("为所选句导入…") { work.pickAudio(.cue(work.cueID)) }.disabled(work.cueID == nil)
                    Button("按文件名批量分配…") { work.pickAudio(.cue(nil)) }
                    Button("长录音分句…") {
                        let ids = (work.checked.isEmpty ? work.lines : work.selectedLines).map(\.id)
                        work.pickAudio(.split(ids))
                    }.disabled(work.lines.count < 2)
                    Divider()
                    Button("导出全片配音 WAV…") { work.exportSpeech() }
                        .disabled(work.plan?.sounds.isEmpty != false || work.voiceTaskLabel != nil)
                    if let take = work.cue?.active {
                        Button("导出本句 WAV…") { work.exportSpeech(take, number: work.shot?.number) }
                    }
                    if !work.draft.inbox.isEmpty {
                        Divider()
                        Button("收件区（\(work.draft.inbox.count)）") { work.route(work.draft.inbox, target: .cue(nil)) }
                    }
                }
                Button { work.openSpeech() } label: { Label("文本转语音", systemImage: "waveform") }.studioButtons(.borderedProminent)
                    .disabled(work.voiceTaskLabel != nil)
            }.padding(12)
        }
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(hovered ? Color.accentColor : .clear, lineWidth: 2))
        .dropDestination(for: URL.self) { urls, _ in
            work.ingest(urls, into: .cue(nil))
            return true
        } isTargeted: {
            hovered = $0
        }
    }

    private var progress: some View {
        let lines = work.lines
        let pending = lines.filter { $0.pending || $0.stale }.count
        let silent = lines.filter(\.silent).count
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("共 \(lines.count) 句") { work.overview() }.fontWeight(.medium)
                Spacer()
                Button("已配 \(lines.count - pending - silent)") { work.overview(1) }
                Button("静默 \(silent)") { work.overview(2) }
                Button("待处理 \(pending)") { work.overview(3) }.foregroundStyle(Color.accentColor)
            }.font(.callout).studioButtons(.plain)
            ProgressView(value: Double(lines.count - pending), total: Double(max(1, lines.count))).controlSize(.small)
        }.help("按状态筛选全片对白并跳转")
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("怎样为这部漫画配音？").font(.headline)
            Text("拖入录音，或为每个角色选择音色。同一页可以混用两种声音。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("已有录音") { work.pickAudio(.cue(nil)) }
                Button("文本转语音") {
                    work.openSpeech()
                }
                Button("先看无声") {
                    work.modeHint = false
                    work.playPage()
                }
            }.controlSize(.small)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func detail(_ cue: FilmCue) -> some View {
        let role = work.draft.role(cue)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("本句").font(.headline)
                Spacer()
                Text(FilmClock.time(cue.duration)).monospacedDigit().foregroundStyle(.secondary)
                Menu {
                    Button("未指定") { work.assign(nil, to: [cue.id]) }
                    ForEach(work.draft.roles) { role in
                        Button(role.name) { work.assign(role.id, to: [cue.id]) }
                    }
                    Button("新建角色…") { work.panel = .roles }
                } label: {
                    Text(role?.name ?? "指定角色")
                }.frame(maxWidth: 128)
            }
            Text(cue.text).font(.body).lineLimit(4).textSelection(.enabled)
            if !work.playable(cue) {
                Text("原气泡已隐藏、移除或联数改变，当前发言已停用。").font(.callout).foregroundStyle(.orange)
            }
            if cue.stale {
                Button("已核对，保留录音并校准…") {
                    work.editCue(cue.id, "沿用配音") { line in
                        if let index = line.takes.firstIndex(where: { $0.id == line.chosen }) {
                            line.takes[index].transcript = line.reading
                            line.takes[index].requestKey = nil
                        }
                        line.needsReview = false
                    }
                    work.panel = .sync
                }.foregroundStyle(.orange)
            }
            if let failure = work.failures[cue.id] {
                Text(failure).font(.callout).foregroundStyle(.red)
                Button("重新检查本句…") { work.requestJobs(ids: [cue.id], newVersion: true) }
            }
            Picker(
                "出现",
                selection: Binding(
                    get: { cue.display },
                    set: { display in
                        work.editCue(cue.id, "显字方式") { $0.display = display }
                    })
            ) {
                ForEach(FilmDisplay.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented)
            FilmEntranceControls(work: work, cue: cue)
            HStack {
                Toggle(
                    "无声",
                    isOn: Binding(
                        get: { cue.silent },
                        set: { value in
                            work.editCue(cue.id, "无声对白") { $0.silent = value }
                        }))
                Toggle(
                    "说完淡出",
                    isOn: Binding(
                        get: { cue.fadeOut },
                        set: { value in
                            work.editCue(cue.id, "说完淡出") { $0.fadeOut = value }
                        })
                ).disabled(cue.display == .always)
                Spacer()
                Button("校准…") { work.panel = .sync }
            }
            if cue.continuous != nil {
                Button("连续录音 · 解除关联…") {
                    if work.studio?.confirm("解除关联？", "本句将按独立停顿排片，音频片段不变。", action: "解除") == true {
                        work.editCue(cue.id, "解除连续录音") { $0.continuous = nil }
                    }
                }
            } else {
                FilmSlider(
                    "句前停顿",
                    initial: FilmClock.seconds(
                        work.line?.pause ?? cue.pause(first: work.scene.cues.first?.id == cue.id)), range: 0...10
                ) { value in
                    work.editCue(cue.id, "句前停顿") { $0.gap = FilmClock.samples(value) }
                }
            }
            if cue.active == nil {
                FilmSlider("无声时长", initial: FilmClock.seconds(cue.estimatedLength), range: 0.1...30) { value in
                    work.editCue(cue.id, "无声阅读时间") { $0.silentDuration = FilmClock.samples(value) }
                }
            }
            if cue.active != nil {
                FilmSlider("人声音量", initial: cue.gain * 100, range: 0...200, unit: "%") { value in
                    work.editCue(cue.id, "人声音量") { $0.gain = value / 100 }
                }
            }
            HStack {
                Button("录音…") { work.openLocalVoice(cue.id) }.help(work.studio?.shortcuts.help(.recordLine) ?? "本机录音")
                Button("系统试配…") { work.openLocalVoice(cue.id, mode: .system) }
                Button("导入本句") { work.pickAudio(.cue(cue.id)) }
            }.controlSize(.small).disabled(!work.playable(cue) || work.voiceTaskLabel != nil || work.loading)
            HStack {
                Button(cue.take == nil ? "用本句试音…" : "再生成一版…") {
                    work.requestJobs(ids: [cue.id], newVersion: cue.take != nil)
                }.disabled(work.voiceTaskLabel != nil)
                Button("发音…") {
                    if let text = work.studio?.prompt(cue.target == nil ? "修改旁白" : "朗读稿（不改变画面）", initial: cue.reading) {
                        work.editCue(cue.id, "修改朗读稿") { value in
                            if value.target == nil {
                                value.text = text
                                value.anchors = []
                            }
                            value.pronunciation = text == value.text ? nil : text
                        }
                    }
                }
            }.controlSize(.small)
            if let reading = cue.pronunciation { Text("朗读稿　" + reading).font(.callout).foregroundStyle(.secondary) }
            if let voice = work.draft.voice(cue) {
                Label(voice.name + " · " + voice.model, systemImage: "waveform").font(.caption).foregroundStyle(
                    .secondary)
            }
            if !cue.takes.isEmpty { FilmCandidates(work: work, player: work.player, cue: cue) }
            Menu("更多操作") {
                Button("本句文本转语音…") { work.openSpeech(ids: [cue.id]) }
                if cue.voice != nil { Button("恢复角色音色") { work.editCue(cue.id, "恢复角色音色") { $0.voice = nil } } }
                if cue.take != nil {
                    Menu("与另一句交换录音") {
                        ForEach(work.lines.filter { $0.id != cue.id && $0.take != nil }) { other in
                            Button(String(other.text.prefix(20))) { work.swap(cue.id, other.id) }
                        }
                    }
                }
                if cue.target != nil {
                    Button("转为纯旁白") { work.editCue(cue.id, "转为旁白") { $0.target = nil } }
                }
                if !work.availableCues.isEmpty {
                    Menu("改绑到…") {
                        ForEach(work.availableCues) { target in
                            Button(String(target.text.prefix(18))) {
                                work.editCue(cue.id, "重新绑定气泡") { line in
                                    line.target = target.target
                                    line.text = target.text
                                    line.anchors = []
                                    line.needsReview = line.take != nil
                                }
                            }
                        }
                    }
                }
                Menu("移动到其他页…") {
                    ForEach(work.draft.scenes.filter { $0.id != work.sceneID }) { scene in
                        Button("第 \(work.book.pageNumbers[scene.page] ?? 0) 页") { work.rehome(cue.id, to: scene.id) }
                    }
                }
                Divider()
                Button("从视频移除此句", role: .destructive) {
                    work.editScene("移除发言") { $0.cues.removeAll { $0.id == cue.id } }
                }
            }
        }
    }
}

private struct FilmCandidates: View {
    let work: FilmWorkspace
    let player: FilmPlayback
    let cue: FilmCue
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if cue.takes.count > 1 { Text("试听候选").font(.headline) }
            ForEach(Array(cue.takes.enumerated().reversed()), id: \.element.id) { n, take in
                HStack {
                    Button {
                        player.audition(take, store: work.store)
                    } label: {
                        Image(systemName: player.playingTake == take.id ? "stop.fill" : "play.fill")
                    }.help("单独试听此版本")
                    Text("\(n + 1) · " + (take.voice?.name ?? take.clips.first?.source.name ?? "录音")).lineLimit(1)
                    Spacer()
                    Text(FilmClock.time(take.length)).monospacedDigit()
                    if take.id == cue.chosen {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("采用") { work.editCue(cue.id, "采用候选配音") { $0.adopt(take) } }
                        Button {
                            work.editCue(cue.id, "移除候选") { $0.takes.removeAll { $0.id == take.id } }
                        } label: {
                            Image(systemName: "xmark")
                        }.help("从当前草稿移除此候选")
                    }
                }.font(.callout).controlSize(.small)
            }
        }
    }
}

private struct FilmRow: View {
    static let height: CGFloat = 50
    let work: FilmWorkspace
    let cue: FilmCue
    let index: Int
    @State private var targeted = false
    var body: some View {
        let selected = work.cueID == cue.id
        let role = work.draft.role(cue)?.name ?? (cue.target == nil ? "旁白" : "未指定")
        let active = work.playable(cue)
        let status = active ? cue.state : "已停用"
        let tag = FilmStyle.tint(work.draft, cue)
        HStack(spacing: 7) {
            Toggle(
                "选择第 \(index + 1) 句",
                isOn: Binding(
                    get: { work.checked.contains(cue.id) },
                    set: { enabled in
                        if enabled { work.checked.insert(cue.id) } else { work.checked.remove(cue.id) }
                    })
            ).labelsHidden()
            Button {
                work.tap(cue.id)
            } label: {
                HStack(spacing: 7) {
                    Text("\(index + 1)").font(.caption.bold()).foregroundStyle(.white)
                        .frame(width: 23, height: 23).background(tag, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(cue.text).lineLimit(1)
                        HStack {
                            Text(role).lineLimit(1)
                            Text(status).foregroundStyle(cue.stale || !active ? Color.orange : .secondary)
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.985, hover: .none))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel("第 \(work.shot?.number ?? 0) 页第 \(index + 1) 句，\(role)，\(cue.text)，\(status)")
            Button { work.openLocalVoice(cue.id) } label: {
                Image(systemName: "mic")
            }
            .studioButtons(.plain).disabled(!active || work.loading || work.voiceTaskLabel != nil)
            .accessibilityLabel("为第 \(index + 1) 句录音").help(work.studio?.shortcuts.help(.recordLine) ?? "本句录音")
            Button {
                work.playLine(cue.id)
            } label: {
                Image(systemName: "play.fill")
            }
            .studioButtons(.plain).disabled(!active).help("播放本句")
            VStack(spacing: 3) {
                Button {
                    move(-1)
                } label: {
                    Image(systemName: "chevron.up")
                }.disabled(index == 0).help("上移")
                Button {
                    move(1)
                } label: {
                    Image(systemName: "chevron.down")
                }.disabled(index + 1 >= work.scene.cues.count).help("下移")
            }.studioButtons(.plain).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .filmCard(selected: selected, targeted: targeted)
        .dropDestination(for: URL.self) { urls, _ in
            work.ingest(urls, into: .cue(cue.id))
            return true
        } isTargeted: {
            targeted = $0
        }
    }

    func move(_ delta: Int) {
        let destination = index + delta
        if work.scene.cues.indices.contains(destination) { work.moveCue(cue.id, to: work.scene.cues[destination].id) }
    }
}

struct FilmSlider: View {
    let name: String
    let initial: Double
    let range: ClosedRange<Double>
    let unit: String
    let update: (Double) -> Void
    @State private var drag: Double?
    init(
        _ name: String, initial: Double, range: ClosedRange<Double>, unit: String = "秒",
        update: @escaping (Double) -> Void
    ) {
        self.name = name
        self.initial = initial
        self.range = range
        self.unit = unit
        self.update = update
    }
    var body: some View {
        HStack {
            Text(name).font(.callout)
            Slider(
                value: Binding(
                    get: { (drag ?? initial).bounded(range.lowerBound, range.upperBound) },
                    set: { drag = unit == "%" ? $0.rounded() : ($0 * 100).rounded() / 100 }),
                in: range
            ) { editing in
                if !editing, let current = drag {
                    update(current)
                    drag = nil
                }
            }
            .accessibilityLabel(name)
            .accessibilityAdjustableAction { direction in
                let step = unit == "%" ? 1.0 : 0.01
                let next = (initial + (direction == .increment ? step : -step)).bounded(
                    range.lowerBound, range.upperBound)
                update(next)
            }
            Text(String(format: unit == "%" ? "%.0f%%" : "%.2fs", drag ?? initial))
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 50, alignment: .trailing)
        }
    }
}
