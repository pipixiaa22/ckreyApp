import AppKit
import SwiftUI

struct VoiceSettingsLink: View {
    let issue: LocalVoiceIssue?
    var body: some View {
        if let url = issue?.settings {
            Button("打开系统设置") { NSWorkspace.shared.open(url) }.buttonStyle(.link)
        }
    }
}

struct FilmRecordingSheet: View {
    @State private var session: LocalVoiceSession
    @Environment(\.dismiss) private var dismiss
    @State private var confirmBatch = false

    init(work: FilmWorkspace, cue: FilmCue, mode: LocalVoiceMode) {
        _session = State(initialValue: LocalVoiceSession(work, cue: cue, mode: mode))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("本机配音").font(.title2.bold())
                Spacer()
                Label("本地处理", systemImage: "lock.fill").font(.callout).foregroundStyle(.secondary)
            }
            Text(session.original.reading).font(.title3).lineLimit(3).textSelection(.enabled)
                .help(session.original.reading)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            StudioTabs(title: "配音方式", options: LocalVoiceMode.allCases,
                       selection: Binding(get: { session.mode }, set: { session.changeMode($0) })) { $0.rawValue }
                .disabled(session.busy)
            if session.mode == .microphone { microphone } else { synthesis }
            if session.busy && session.phase != .recording {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(session.activity).font(.callout)
                }
            }
            if !session.message.isEmpty {
                Text(session.message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                VoiceSettingsLink(issue: session.problem)
            }
            if let sample = session.sample, !session.busy {
                Divider()
                review(sample)
            }
            Divider()
            HStack {
                Button(session.busy ? "取消本次操作" : "关闭") {
                    if session.busy { session.cancel() } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("采用本句") { session.adopt() }
                    .keyboardShortcut(.defaultAction).disabled(session.sample == nil || session.busy)
            }
        }
        .padding(22).frame(width: 574)
        .interactiveDismissDisabled(session.busy)
        .task(id: session.mode) { if session.mode == .system { await session.loadVoices() } }
        .onChange(of: session.applied) { _, applied in if applied { dismiss() } }
        .onDisappear { session.close() }
        .confirmationDialog("为 \(session.pending.count) 句待配音对白生成系统试配？", isPresented: $confirmBatch) {
            Button("生成并采用") { session.fillPending() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只处理待配音句，跳过已有录音与静默句。本机生成，不上传、不计费，整批可一次撤销。")
        }
    }

    private var microphone: some View {
        let recording = session.phase == .recording
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button {
                    if let event = NSApp.currentEvent, event.type == .keyDown && event.isARepeat { return }
                    if recording { session.stop() } else { session.start() }
                } label: {
                    Label(recording ? "停止录音" : session.sample == nil ? "开始录音" : "重新录音",
                          systemImage: recording ? "stop.fill" : "mic.fill")
                }
                .tint(.red).buttonStyle(.borderedProminent)
                .keyboardShortcut(session.work.studio?.shortcuts[.recordLine]?.menuShortcut)
                .disabled(session.busy && !recording)
                Text(session.elapsed).monospacedDigit().frame(minWidth: 70)
                ProgressView(value: recording ? session.meter.fraction : 0, total: 1)
                    .tint(session.meter.peak >= 0.98 ? .red : .green)
                    .accessibilityLabel("麦克风电平")
            }
            let hint = session.work.studio?.shortcuts[.recordLine].map { "按 \($0.label) 开始或停止。" } ?? ""
            Text(hint + "采用时仅保存选中区间为 48 kHz WAV，关闭后丢弃未采用的试录。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var synthesis: some View {
        @Bindable var model = session
        return VStack(alignment: .leading, spacing: 10) {
            if !session.voices.isEmpty {
                SystemVoicePicker(voices: session.voices, selection: $model.voiceID)
                HStack {
                    Text("语速")
                    Slider(value: $model.speed, in: 0.6...1.5, step: 0.05)
                    Text(String(format: "%.2f×", session.speed)).monospacedDigit()
                }
            }
            HStack {
                Button("生成本句试听") { session.generate() }.disabled(session.voice == nil)
                let scope = session.work.checked.isEmpty ? "全片" : "勾选"
                Button("填入\(scope)待配音句（\(session.pending.count)）…") { confirmBatch = true }
                    .disabled(session.voice == nil || session.pending.isEmpty)
            }
            Text("仅使用本机系统音色排练节奏。方括号提示不朗读。输出成片前请确认音色使用权或换成正式配音。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.disabled(session.busy)
    }

    private func review(_ sample: LocalVoiceSample) -> some View {
        let player = session.work.player
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(sample.source.name).font(.headline).lineLimit(1)
                Spacer()
                Button("自动修剪首尾") {
                    if let range = sample.suggested { session.trim(range) }
                }.disabled(sample.suggested == nil || session.selected == sample.suggested)
            }
            FilmTrimView(source: sample.source, peaks: sample.peaks, lower: session.selected.lowerBound,
                         upper: session.selected.upperBound, speech: true) { session.trim($0) }
            HStack {
                if let original = session.original.take {
                    Button(player.playingTake == original.id ? "停止 A" : "A · 试听旧版") {
                        player.audition(original, store: session.work.store)
                    }
                }
                if let version = session.preview {
                    Button(player.playingTake == version.id ? "停止 B" : "B · 试听本次") {
                        player.audition(version, store: sample.store)
                    }
                }
                Spacer()
                Text("选中 " + FilmClock.time(session.selected.count)).monospacedDigit()
            }
            Text("采用后旧版留在候选中，新录音需重新校准。⌘Z 可撤销本次采用。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
