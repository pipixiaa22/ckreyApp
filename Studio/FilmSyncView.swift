import AVFoundation
import SwiftUI

struct FilmTrimView: View {
    let source: FilmSource
    let peaks: [Float]
    let lower: Int
    let upper: Int
    var speech = false
    let commit: (Range<Int>) -> Void
    @State private var drag: Range<Int>?
    var body: some View {
        let range = drag ?? lower..<upper
        VStack(spacing: 6) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let x0 = width * CGFloat(range.lowerBound) / CGFloat(source.length)
                let x1 = width * CGFloat(range.upperBound) / CGFloat(source.length)
                ZStack(alignment: .leading) {
                    Color.secondary.opacity(0.08)
                    Rectangle().fill(Color.accentColor.opacity(0.16)).frame(width: x1 - x0).offset(x: x0)
                    FilmWave(peaks: peaks, tint: .secondary, speech: speech)
                    handle(left: true, width: width).offset(x: x0 - 6)
                    handle(left: false, width: width).offset(x: x1 - 6)
                }.coordinateSpace(name: "trim-" + source.ref.asset)
            }.frame(height: 44).padding(.horizontal, 6)
            HStack {
                Text("入点 " + FilmClock.time(range.lowerBound))
                Spacer()
                Button("恢复全长") { commit(0..<source.length) }.controlSize(.small)
                Spacer()
                Text("出点 " + FilmClock.time(range.upperBound))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
    private func handle(left: Bool, width: CGFloat) -> some View {
        Capsule().fill(Color.accentColor).frame(width: 5).padding(.horizontal, 3.5).contentShape(Rectangle())
            .help(left ? "拖动入点" : "拖动出点")
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("trim-" + source.ref.asset))
                    .onChanged { value in
                        let sample = Int(Double(source.length) * value.location.x / max(1, width))
                        let minimum = min(480, upper - lower)
                        drag =
                            left
                            ? sample.bounded(0, upper - minimum)..<upper
                            : lower..<sample.bounded(lower + minimum, source.length)
                    }
                    .onEnded { _ in
                        if let drag { commit(drag) }
                        drag = nil
                    })
    }
}

/// Local player for a *selected* waveform. The waveform, audition and
/// alignment upload all use the identical PCM interval.
@MainActor private final class MarkPlayer: ObservableObject {
    @Published var head = 0
    @Published var length = 0
    @Published var playing = false
    @Published var peaks = [Float]()
    @Published var issue: String?
    @Published var loop = false
    private var source: FilmClipSamples?
    private weak var output: FilmAudioOutput?
    private var ticker: Task<Void, Never>?
    private var region: Range<Int>?
    private var token = UUID()

    func release() {
        token = UUID()
        stop()
        source = nil
        output = nil
    }
    func prepare(_ clips: [FilmClip], store: AssetStore, output: FilmAudioOutput) async {
        release()
        head = 0
        issue = nil
        peaks = []
        length = clips.reduce(0) { $0 + $1.length }
        guard length > 0 else { return }
        self.output = output
        output.prewarm()
        let request = token
        let pcm = FilmClipSamples(clips, store: store)
        do {
            let waveform = try await pcm.waveform()
            guard !Task.isCancelled, request == token else { return }
            source = pcm
            peaks = waveform
        } catch {
            if !Task.isCancelled && request == token { issue = error.localizedDescription }
        }
    }
    func stop() {
        ticker?.cancel()
        ticker = nil
        if playing {
            head = current
            output?.stop()
        }
        playing = false
    }
    func seek(_ at: Int) {
        let resume = playing
        stop()
        head = at.bounded(0, max(0, length - 1))
        if resume { start(region?.contains(head) == true ? region : nil) }
    }
    var current: Int { playing ? output?.position ?? head : head }
    func play(_ selected: Range<Int>? = nil) {
        if playing && selected == nil {
            stop()
            return
        }
        stop()
        if let selected { head = selected.lowerBound }
        else if head >= length - 1 { head = 0 }
        start(selected)
    }
    private func start(_ selected: Range<Int>?) {
        let span = selected ?? 0..<length
        guard let output, let source, span.contains(head), span.upperBound <= length else { return }
        region = selected
        playing = true
        ticker = Task { [weak self] in
            do {
                while let self, !Task.isCancelled {
                    try await output.play(self.head..<span.upperBound, read: {
                        try await source.samples(at: $0, count: $1)
                    }, tick: { self.head = $0 })
                    try Task.checkCancellation()
                    if !self.loop {
                        self.playing = false
                        self.head = span.upperBound
                        return
                    }
                    self.head = span.lowerBound
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.playing = false
                if !(error is CancellationError) { self?.issue = error.localizedDescription }
            }
        }
    }
}

private struct MarkWave: View {
    @ObservedObject var local: MarkPlayer
    @Binding var values: [Int]
    let maxMarks: Int
    let label: String
    var selection: Int?
    var mark: (Int) -> Void
    @State private var moving: Int?
    @State private var monitor: Any?
    var body: some View {
        VStack(spacing: 9) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                ZStack(alignment: .leading) {
                    Color.secondary.opacity(0.06)
                    FilmWave(peaks: local.peaks, speech: true)
                    if local.peaks.isEmpty && local.issue == nil { ProgressView().frame(width: width) }
                    Canvas { context, size in
                        for (i, value) in values.enumerated() {
                            let x = width * Double(value) / Double(max(1, local.length))
                            context.fill(
                                Path(CGRect(x: x, y: 0, width: 2, height: size.height)),
                                with: .color(i == selection ? .pink : .orange))
                        }
                    }
                    Rectangle().fill(.red).frame(width: 1.5).offset(
                        x: width * Double(local.head) / Double(max(1, local.length)))
                }.clipShape(RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { input in
                                if moving == nil {
                                    moving =
                                        values.indices.first(where: {
                                            abs(
                                                width * Double(values[$0]) / Double(max(1, local.length))
                                                    - input.startLocation.x) < 6
                                        }) ?? -1
                                }
                                let time = Int(Double(local.length) * input.location.x / width)
                                if let i = moving, values.indices.contains(i) {
                                    let lo = i == 0 ? 0 : values[i - 1] + 1
                                    let hi = i + 1 == values.count ? local.length - 1 : values[i + 1] - 1
                                    if hi >= lo { values[i] = time.bounded(lo, hi) }
                                }
                                local.seek(time)
                            }.onEnded { _ in moving = nil })
            }.frame(height: 82)
            HStack {
                Button {
                    local.play()
                } label: {
                    Image(systemName: local.playing ? "pause.fill" : "play.fill")
                }
                Button {
                    local.seek(0)
                } label: {
                    Image(systemName: "backward.end.fill")
                }.help("回到开头")
                Text("\(FilmClock.time(local.head)) / \(FilmClock.time(local.length))").monospacedDigit()
                Toggle("循环", isOn: $local.loop)
                Spacer()
                Button(label + "  M") { mark(local.current) }.disabled(values.count >= maxMarks)
                    .buttonStyle(.borderedProminent)
            }.disabled(local.peaks.isEmpty)
            if let issue = local.issue { Text(issue).foregroundStyle(.red) }
        }
        .onAppear {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard !(event.window?.firstResponder is NSTextView), event.window?.isKeyWindow == true,
                    event.window?.sheetParent?.sheetParent == nil,
                    event.modifierFlags.intersection([.command, .control, .option]).isEmpty, !event.isARepeat
                else { return event }
                if event.keyCode == 49 {
                    local.play()
                    return nil
                }
                if event.keyCode == 46, values.count < maxMarks {
                    mark(local.current)
                    return nil
                }
                return event
            }
        }
        .onDisappear {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

struct LocalAlignmentMenu: View {
    @AppStorage("film-alignment-language") private var language = "zh-CN"
    let title: String
    let action: (String) -> Void
    private let choices = ["zh-CN", "zh-TW", "zh-HK", "en-US", "ja-JP", "ko-KR", "fr-FR", "es-ES", "de-DE"]
    var body: some View {
        Menu {
            ForEach(choices, id: \.self) { code in
                Button {
                    language = code
                    action(code)
                } label: {
                    let label = Locale.current.localizedString(forIdentifier: code) ?? code
                    if language == code { Label(label, systemImage: "checkmark") } else { Text(label) }
                }
            }
        } label: { Text(title) } primaryAction: { action(language) }
            .fixedSize()
            .help("在本机识别当前录音，不上传。当前语言为 " + (Locale.current.localizedString(forIdentifier: language) ?? language))
    }
}

struct FilmSyncSheet: View {
    let work: FilmWorkspace
    @StateObject private var local = MarkPlayer()
    @State private var clipIndex = 0
    @State private var chosenOffset = 0
    @State private var offsets = [Int]()
    @State private var values = [Int]()
    @State private var shift = 0.0
    @State private var question = false
    @State private var running = false
    @State private var issue = ""
    @State private var recording = false
    @State private var deviceIssue: LocalVoiceIssue?
    @State private var stagedTiming: FilmTextTiming?
    @State private var alignmentJob: Task<Void, Never>?
    @State private var newAlignment: AssetRef?
    @State private var originalID: UUID?
    @State private var originalClips: [FilmClip] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let cue = work.cue {
                HStack {
                    Text("校准配音与显字").font(.title2.bold())
                    Spacer()
                    if work.playable(cue) {
                        Button("录音…") {
                            local.stop()
                            recording = true
                        }.keyboardShortcut(work.studio?.shortcuts[.recordLine]?.menuShortcut)
                            .disabled(running || work.loading || work.voiceTaskLabel != nil)
                    }
                    if cue.active != nil && work.playable(cue) {
                        LocalAlignmentMenu(title: "本机对齐") { align(cue, language: $0) }.disabled(running)
                        Button("在线对齐…") { question = true }.disabled(running)
                    }
                }
                if let take = cue.active {
                    clipEditor(cue, take: take)
                    MarkWave(
                        local: local, values: $values, maxMarks: max(1, meaningful(cue).count),
                        label: "标记当前字", selection: offsets.firstIndex(of: chosenOffset)
                    ) { at in
                        insert(cue, at: at)
                    }
                    Text("点选字或词组的首字，播放时按 M 打点。拖动橙线修正时间，点波形跳转。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("当前按阅读时长估算节奏。导入配音后可跟随录音打点。")
                }
                letterBox(cue)
                HStack {
                    Button("撤销上一点") {
                        if !values.isEmpty {
                            values.removeLast()
                            chosenOffset = offsets.removeLast()
                        }
                    }.disabled(values.isEmpty)
                    Button("清除手动点") {
                        offsets = []
                        values = []
                        chosenOffset = 0
                    }
                    Button("试听选中词组") {
                        if let i = offsets.firstIndex(of: chosenOffset), values.indices.contains(i) {
                            let end = i + 1 < values.count ? values[i + 1] : local.length
                            if values[i] < end { local.play(values[i]..<end) }
                        }
                    }.disabled(!offsets.contains(chosenOffset))
                    Spacer()
                    Text("\(values.count) 个手动点").foregroundStyle(.secondary)
                }
                FilmSlider("显字整体偏移", initial: shift, range: -2...2) { shift = $0 }
                if running { ProgressView("正在对齐选中的录音…") }
                if !issue.isEmpty {
                    Text(issue).foregroundStyle(.orange).lineLimit(3)
                    VoiceSettingsLink(issue: deviceIssue)
                }
                Divider()
                HStack {
                    Button(running ? "停止对齐" : "取消校准") {
                        if running { alignmentJob?.cancel() } else { work.panel = nil }
                    }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("应用校准") { apply(cue) }.keyboardShortcut(.defaultAction).disabled(running)
                }
            } else {
                Text("对白已更改。")
                Button("关闭") { work.panel = nil }
            }
        }
        .padding(20).frame(width: 636)
        .sheet(isPresented: $recording) {
            if let cue = work.cue { FilmRecordingSheet(work: work, cue: cue, mode: .microphone) }
        }
        .task(id: work.cue?.active?.id) {
            guard let cue = work.cue else { return }
            alignmentJob?.cancel()
            stagedTiming = nil
            deviceIssue = nil
            issue = ""
            clipIndex = 0
            originalID = cue.active?.id
            originalClips = cue.active?.clips ?? []
            offsets = cue.anchors.map(\.offset)
            values = cue.anchors.map(\.sample)
            chosenOffset = meaningful(cue).first?.offset ?? 0
            shift = FilmClock.seconds(cue.offset)
            newAlignment = nil
            await local.prepare(originalClips, store: work.store, output: work.player.audio)
        }
        .alert("向 ElevenLabs 发送本句录音和朗读稿？", isPresented: $question) {
            Button("取消", role: .cancel) {}
            Button("确认对齐") { if let cue = work.cue { align(cue) } }
        } message: {
            Text("仅上传已选录音区间。可能计费，留存以账号设置为准。\n" + (work.cue?.reading ?? ""))
        }
        .onDisappear {
            local.release()
            alignmentJob?.cancel()
        }
    }

    private func meaningful(_ cue: FilmCue) -> [FilmTextTiming.Letter] {
        FilmTextTiming.letters(cue.text).filter { !$0.key.isEmpty }
    }

    private func letterBox(_ cue: FilmCue) -> some View {
        let letters = meaningful(cue)
        let uncertain = Set(stagedTiming?.uncertain ?? work.line?.timing.uncertain ?? [])
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 4) {
                ForEach(letters, id: \.offset) { item in
                    let index = offsets.firstIndex(of: item.offset)
                    Button {
                        chosenOffset = item.offset
                    } label: {
                        VStack(spacing: 4) {
                            Text(String(item.value)).font(.title3)
                            if let index, values.indices.contains(index) {
                                Text(String(format: "%.2f", FilmClock.seconds(values[index]))).font(
                                    .caption2.monospacedDigit())
                            } else if uncertain.contains(item.offset) {
                                Text("需核对").font(.caption2).foregroundStyle(.orange)
                            } else {
                                Text("自动").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .frame(minWidth: 35).padding(4)
                        .background(
                            item.offset == chosenOffset ? Color.accentColor.opacity(0.2) : .secondary.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
            }
        }.frame(height: 58)
    }

    private func insert(_ cue: FilmCue, at time: Int) {
        let at = min(max(0, local.length - 1), time)
        let index = offsets.firstIndex { $0 >= chosenOffset } ?? offsets.count
        let existing = offsets.indices.contains(index) && offsets[index] == chosenOffset
        let next = index + (existing ? 1 : 0)
        guard (index == 0 || values[index - 1] < at) && (next >= values.count || at < values[next]) else {
            issue = "请按朗读顺序设置时间，或拖动已有标记。"
            return
        }
        if existing {
            values[index] = at
        } else {
            values.insert(at, at: index)
            offsets.insert(chosenOffset, at: index)
        }
        if let following = meaningful(cue).first(where: { $0.offset > chosenOffset }) {
            chosenOffset = following.offset
        }
        issue = ""
    }

    @ViewBuilder private func clipEditor(_ cue: FilmCue, take: FilmTake) -> some View {
        if take.clips.indices.contains(clipIndex) {
            let clip = take.clips[clipIndex]
            HStack {
                Picker("片段", selection: $clipIndex) {
                    ForEach(Array(take.clips.enumerated()), id: \.element.id) { i, part in
                        Text("\(i + 1) · " + part.source.name).tag(i)
                    }
                }.frame(maxWidth: 235)
                Button("替换此段…") { work.pickAudio(.replace(cue.id, clipIndex)) }
                Button("从选中字追加录音…") { work.pickAudio(.append(cue.id, chosenOffset)) }
                    .disabled(chosenOffset <= (take.clips.last?.textStart ?? 0))
            }.disabled(running)
            FilmTrimView(
                source: clip.source, peaks: work.waveforms[clip.source.ref] ?? [],
                lower: clip.lower, upper: clip.upper, speech: true
            ) { span in
                if span.lowerBound > clip.lower || span.upperBound < clip.upper {
                    guard work.studio?.confirm("确认裁剪录音？", "可能截断发音。旧版会留在候选中，原件不会改变。", action: "裁剪") == true else {
                        return
                    }
                }
                do {
                    let trimmed = try FilmRecording.trim(take, clip: clipIndex, range: span, store: work.store)
                    work.editCue(cue.id, "裁剪录音") { $0.adopt(trimmed) }
                } catch { issue = error.localizedDescription }
            }.disabled(running)
        }
    }

    private func align(_ cue: FilmCue, language: String? = nil) {
        guard work.playable(cue), let take = cue.active, !running else {
            issue = "该对白已停用或没有可用录音。"
            return
        }
        deviceIssue = nil
        let service: any SpeechAlignmentProvider
        if let language { service = work.localAligner(language) }
        else if let online = work.service { service = online }
        else { issue = "请先连接 ElevenLabs，或选择本机对齐。"; return }
        local.stop()
        issue = ""
        running = true
        alignmentJob = Task {
            defer { running = false }
            do {
                let alignment = try await FilmRecording.align(
                    take.clips, transcript: cue.reading, service: service, store: work.store)
                try Task.checkCancellation()
                let result = try await Task.detached(priority: .userInitiated) { [store = work.store] in
                    (try alignment.store(in: store, length: take.length), FilmTextTiming(cue: cue, alignment: alignment))
                }.value
                try Task.checkCancellation()
                guard work.cue == cue, work.panel == .sync else { throw LocalVoiceIssue.expired }
                newAlignment = result.0
                stagedTiming = result.1
                let uncertain = result.1.uncertain.count
                let label = language == nil ? "在线" : "本机"
                issue = "\(label)对齐完成。"
                    + (uncertain > 0 ? "\(uncertain) 处需核对，请试听并按 M 修正。" : "请试听后应用。")
                    + "手动点优先。"
            } catch is CancellationError {
                issue = language == nil ? "已停止，已提交的对齐请求可能计费。" : "已停止本机对齐。"
            } catch {
                deviceIssue = error as? LocalVoiceIssue
                issue = error.localizedDescription
            }
        }
    }
    private func apply(_ cue: FilmCue) {
        guard cue.active?.id == originalID, cue.active?.clips ?? [] == originalClips else {
            issue = "录音已更改，请重新载入。"
            return
        }
        work.editCue(cue.id, "校准显字") { line in
            line.anchors = zip(offsets, values).map { FilmMark(offset: $0, sample: $1) }
            line.offset = FilmClock.samples(shift)
            if let ref = newAlignment, let i = line.takes.firstIndex(where: { $0.id == originalID }) {
                line.takes[i].alignment = ref
            }
        }
        work.panel = nil
    }
}

struct FilmSplitSheet: View {
    let work: FilmWorkspace
    @StateObject private var local = MarkPlayer()
    @State private var cuts = [Int]()
    @State private var alignment: FilmAlignment?
    @State private var clip: FilmClip?
    @State private var lines = [FilmCue]()
    @State private var question = false
    @State private var running = false
    @State private var error = ""
    @State private var deviceIssue: LocalVoiceIssue?
    @State private var job: Task<Void, Never>?
    @State private var peaks: [Float] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("把一段录音分给多句对白").font(.title2.bold())
            if let clip {
                Text(clip.source.name).lineLimit(1)
                FilmTrimView(source: clip.source, peaks: peaks, lower: clip.lower, upper: clip.upper, speech: true) { range in
                    cuts = []
                    alignment = nil
                    self.clip = FilmClip(clip.source, from: range.lowerBound, to: range.upperBound)
                }.disabled(running)
                MarkWave(local: local, values: $cuts, maxMarks: lines.count - 1, label: "下一句") { sample in
                    if sample > (cuts.last ?? 0) && sample < clip.length { cuts.append(sample) }
                }
                HStack {
                    Button("撤销上一点") { if !cuts.isEmpty { cuts.removeLast() } }.disabled(cuts.isEmpty)
                    Button("清空") {
                        cuts = []
                        alignment = nil
                    }
                    Spacer()
                    LocalAlignmentMenu(title: "本机分句") { align(clip, language: $0) }
                        .disabled(running || lines.isEmpty)
                    Button("在线分句…") { question = true }.disabled(running || lines.isEmpty)
                }
                List(Array(lines.enumerated()), id: \.element.id) { i, line in
                    HStack {
                        Text("\(i + 1)").monospacedDigit().frame(width: 22)
                        if i <= cuts.count {
                            let from = i == 0 ? 0 : cuts[i - 1]
                            let to = i < cuts.count ? cuts[i] : clip.length
                            Button {
                                if from < to { local.play(from..<to) }
                            } label: {
                                Image(systemName: "play.circle")
                            }
                            .buttonStyle(.borderless)
                            Text(FilmClock.time(from)).monospacedDigit()
                        } else {
                            Text("待标记").foregroundStyle(.secondary)
                        }
                        Text(work.draft.role(line)?.name ?? "旁白").foregroundStyle(.secondary)
                        Text(line.reading).lineLimit(2)
                    }
                }.frame(height: 136)
                Text("每到下一句按 M，拖动橙色分界线微调。已标 \(cuts.count) / \(max(0, lines.count - 1)) 处。")
                    .font(.callout).foregroundStyle(.secondary)
                if !error.isEmpty {
                    Text(error).foregroundStyle(.orange).lineLimit(2)
                    VoiceSettingsLink(issue: deviceIssue)
                }
                Divider()
                HStack {
                    Button(running ? "停止对齐" : "取消") { if running { job?.cancel() } else { work.panel = nil } }
                    if running { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("应用连续配音") { apply(clip) }.disabled(cuts.count != lines.count - 1 || running)
                        .buttonStyle(.borderedProminent)
                }
            }
        }.padding(20).frame(width: 618)
            .onAppear {
                if let source = work.splitSource { clip = FilmClip(source) }
                let selected = Set(work.splitIDs)
                lines = work.lines.filter { selected.contains($0.id) }
            }
            .task(id: clip) {
                guard let clip else { return }
                await local.prepare([clip], store: work.store, output: work.player.audio)
                if clip.lower == 0 && clip.upper == clip.source.length { peaks = local.peaks }
            }
            .onDisappear {
                local.release()
                job?.cancel()
            }
            .alert("向 ElevenLabs 发送所选区间？", isPresented: $question) {
                Button("取消", role: .cancel) {}
                Button("确认对齐") { if let clip { align(clip) } }
            } message: {
                Text(
                    "将发送 \(FilmClock.time(clip?.length ?? 0)) 的音频和上方 \(lines.count) 句朗读稿。请核对原声与文字。此操作可能计费，数据留存以服务商账号为准。"
                )
            }
    }
    private func align(_ clip: FilmClip, language: String? = nil) {
        deviceIssue = nil
        let service: any SpeechAlignmentProvider
        if let language { service = work.localAligner(language) }
        else if let online = work.service { service = online }
        else { error = "请先连接 ElevenLabs，或选择本机分句。"; return }
        guard lines.allSatisfy(work.playable) else {
            error = "对白已隐藏或移除，请重新选取。"
            return
        }
        local.stop()
        running = true
        job = Task {
            defer { running = false }
            do {
                let result = try await FilmRecording.align(
                    [clip], transcript: FilmRecording.script(lines),
                    service: service, store: work.store)
                try Task.checkCancellation()
                guard self.clip == clip, work.panel == .split else { throw LocalVoiceIssue.expired }
                cuts = try FilmRecording.boundaries(lines, alignment: result, length: clip.length)
                alignment = result
                error = "已根据朗读稿建议分界，请试听核对。"
            } catch is CancellationError {
                error = language == nil ? "请求已取消，已提交的操作可能计费。" : "已停止本机分句。"
            } catch {
                deviceIssue = error as? LocalVoiceIssue
                self.error = error.localizedDescription
            }
        }
    }
    private func apply(_ clip: FilmClip) {
        do {
            let selected = Set(lines.map(\.id))
            guard lines == work.lines.filter({ selected.contains($0.id) }) else {
                error = "对白或录音已更改，请重新选取。"
                return
            }
            let parts = try FilmRecording.split(clip, cues: lines, cuts: cuts, alignment: alignment, store: work.store)
            work.edit("连续录音分句") { draft in
                for part in parts { draft.edit(part.id) { $0 = part } }
                draft.inbox.removeAll { $0.ref == clip.source.ref }
            }
            work.panel = nil
        } catch { self.error = error.localizedDescription }
    }
}
