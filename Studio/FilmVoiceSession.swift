import Foundation
import Observation

enum LocalVoiceMode: String, CaseIterable {
    case microphone = "麦克风"
    case system = "系统试配"
}

extension FilmWorkspace {
    func openLocalVoice(_ id: UUID, mode: LocalVoiceMode = .microphone) {
        guard !loading, !localVoiceBusy, voiceTaskLabel == nil, panel == nil, playableID(id) else { return }
        player.pause()
        player.stopAudition()
        selectCue(id, seek: false)
        localVoiceMode = mode
        panel = .record
    }

    func localAligner(_ language: String) -> any SpeechAlignmentProvider {
        #if DEBUG
            if let testAlignment { return testAlignment }
        #endif
        return DeviceAlignmentProvider(language: language)
    }

    /// One document transaction for one adopted take or a complete batch.
    /// Never replace a take or pronunciation that changed during rendering.
    func adoptLocal(_ versions: [(FilmCue, FilmTake)], name: String) throws {
        guard active, let studio, studio.project?.id == projectID, studio.revision == revision, studio.showingFilm,
              studio.filmSession === self, !versions.isEmpty else { throw LocalVoiceIssue.expired }
        let byID = Dictionary(versions.map { ($0.0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard byID.count == versions.count else { throw LocalVoiceIssue.expired }
        var next = draft
        var count = 0
        for i in next.scenes.indices {
            for j in next.scenes[i].cues.indices {
                let line = next.scenes[i].cues[j]
                guard let (old, take) = byID[line.id] else { continue }
                guard line == old, playable(line), take.valid, take.transcript == old.reading
                else { throw LocalVoiceIssue.expired }
                next.scenes[i].cues[j].adopt(take)
                count += 1
            }
        }
        guard count == versions.count, studio.applyProjectChange(.film(next), name: name) else {
            throw LocalVoiceIssue.expired
        }
        sync()
        modeHint = false
        showTimeline = true
        message = "已采用 \(count) 句本机配音，可在候选中试听旧版。"
    }
}

@MainActor @Observable final class LocalVoiceSession {
    enum Phase: Equatable { case idle, requesting, recording, processing, synthesizing, saving }
    let work: FilmWorkspace
    let original: FilmCue
    private let input: any VoiceInput
    private(set) var phase = Phase.idle
    private(set) var meter = VoiceMeter()
    private(set) var sample: LocalVoiceSample?
    private(set) var sampleID = UUID()
    private(set) var selected = 0..<0
    private(set) var applied = false
    private(set) var message = ""
    private(set) var problem: LocalVoiceIssue?
    private(set) var voices = [SystemVoice]()
    private(set) var progress = ""
    private var sampleVoice: String?
    private struct Trial {
        let sound: LocalVoiceSample
        let voice: String?
        let range: Range<Int>
        let id: UUID
    }
    @ObservationIgnored private var parked = [LocalVoiceMode: Trial]()
    private var stopRequested = false
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    var mode: LocalVoiceMode
    var voiceID = ""
    var speed = 1.0
    var busy: Bool { phase != .idle }
    var voice: SystemVoice? { voices.first { $0.id == voiceID } }
    var pending: [FilmCue] {
        work.lines.filter { $0.pending && (work.checked.isEmpty || work.checked.contains($0.id)) }
    }
    var preview: FilmTake? { sample?.take(selected, transcript: original.reading, id: sampleID) }
    var elapsed: String {
        if !busy, let sample { return FilmClock.time(sample.source.length) }
        return FilmClock.time(FilmClock.samples(meter.seconds))
    }
    var activity: String {
        switch phase {
        case .requesting: "正在准备麦克风…"
        case .processing: "正在分析波形和首尾静音…"
        case .saving: "正在保存选中的录音…"
        default: progress
        }
    }

    init(_ work: FilmWorkspace, cue: FilmCue, mode: LocalVoiceMode, input: any VoiceInput = MicrophoneInput()) {
        self.work = work
        original = cue
        self.mode = mode
        #if DEBUG
            self.input = work.testInput ?? input
        #else
            self.input = input
        #endif
    }

    func loadVoices() async {
        guard voices.isEmpty else { return }
        let available = await Task.detached(priority: .userInitiated) { SystemVoice.inventory() }.value
        guard !Task.isCancelled, !closed else { return }
        voices = available
        voiceID = available.first { $0.id == work.systemVoiceID }?.id ?? SystemVoice.preferred(in: available)?.id ?? ""
        if voices.isEmpty { show(LocalVoiceIssue.noVoice) }
    }

    func changeMode(_ value: LocalVoiceMode) {
        guard !busy, mode != value else { return }
        work.player.stopAudition()
        if let sample {
            parked[mode] = Trial(sound: sample, voice: sampleVoice, range: selected, id: sampleID)
        }
        mode = value
        message = ""
        problem = nil
        let previous = parked.removeValue(forKey: value)
        sample = previous?.sound
        sampleVoice = previous?.voice
        sampleID = previous?.id ?? UUID()
        selected = previous?.range ?? 0..<0
    }

    private func show(_ error: Error) {
        problem = error as? LocalVoiceIssue
        message = error.localizedDescription
    }

    private func run(_ stage: Phase, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !closed, !busy, !work.localVoiceBusy else { return }
        work.player.pause()
        work.player.stopAudition()
        work.localVoiceBusy = true
        phase = stage
        message = ""
        problem = nil
        progress = ""
        job = Task {
            defer {
                if !closed { work.localVoiceBusy = false }
                phase = .idle
                progress = ""
                job = nil
            }
            do { try await operation() }
            catch is CancellationError { if !closed { message = "已停止，原有配音保留。" } }
            catch { if !closed { show(error) } }
        }
    }

    func start() {
        guard mode == .microphone else { return }
        run(.requesting) { [self] in
            let scratch = try VoiceScratch()
            let url = scratch.directory.appendingPathComponent("recording.wav")
            meter = VoiceMeter()
            stopRequested = false
            do {
                try Task.checkCancellation()
                try await input.start(url)
                try Task.checkCancellation()
                phase = .recording
                while !stopRequested {
                    try Task.checkCancellation()
                    meter = try await input.meter()
                    // Stop before a 16-bit stereo RIFF reaches its size limit.
                    if meter.seconds >= Double(UInt32.max - 1_048_576) / 192000 { break }
                    try await Task.sleep(for: .milliseconds(40))
                }
                phase = .processing
                try await input.finish()
            } catch {
                await input.cancel()
                throw error
            }
            try Task.checkCancellation()
            let analysis = Task.detached(priority: .userInitiated) {
                try LocalVoiceSample.prepare(url, scratch: scratch, name: "本句录音.wav")
            }
            let captured = try await withTaskCancellationHandler { try await analysis.value } onCancel: { analysis.cancel() }
            try Task.checkCancellation()
            install(captured, voice: nil)
        }
    }
    func stop() {
        if phase == .recording {
            stopRequested = true
            phase = .processing
        }
    }
    private func install(_ value: LocalVoiceSample, voice: String?) {
        sample = value
        sampleVoice = voice
        sampleID = UUID()
        selected = value.suggested ?? value.full
        if value.suggested == nil { message = "没有检测到明显人声，已保留完整录音。请试听后决定是否重录。" }
    }
    func trim(_ range: Range<Int>) {
        guard !busy, let sample, range.lowerBound >= 0, range.upperBound <= sample.full.upperBound,
              !range.isEmpty else { return }
        work.player.stopAudition()
        selected = range
        sampleID = UUID()
    }
    func generate() {
        guard let voice, mode == .system else { return }
        let rate = speed
        run(.synthesizing) { [self] in
            progress = "正在用本机音色试配…"
            let sample = try await voice.synthesize(original.reading, rate: rate)
            try Task.checkCancellation()
            work.systemVoiceID = voice.id
            install(sample, voice: voice.name)
        }
    }
    private static func store(_ sample: LocalVoiceSample, range: Range<Int>, cue: FilmCue,
                              voice: String?, store: AssetStore) async throws -> FilmTake {
        let writer = Task.detached(priority: .userInitiated) {
            var take = try sample.adopt(range, transcript: cue.reading, into: store)
            take.systemVoice = voice
            return take
        }
        let take = try await withTaskCancellationHandler { try await writer.value } onCancel: { writer.cancel() }
        try Task.checkCancellation()
        return take
    }
    func adopt() {
        guard let sample else { return }
        run(.saving) { [self] in
            let take = try await Self.store(sample, range: selected, cue: original, voice: sampleVoice, store: work.store)
            try work.adoptLocal([(original, take)], name: sampleVoice == nil ? "采用本句录音" : "采用系统试配")
            applied = true
        }
    }
    func fillPending() {
        guard let voice, mode == .system else { return }
        let lines = pending, rate = speed
        guard !lines.isEmpty else { return }
        run(.synthesizing) { [self] in
            var versions = [(FilmCue, FilmTake)]()
            for (i, cue) in lines.enumerated() {
                progress = "本机试配 \(i + 1) / \(lines.count)"
                let recording = try await voice.synthesize(cue.reading, rate: rate)
                let take = try await Self.store(recording, range: recording.suggested ?? recording.full,
                                                cue: cue, voice: voice.name, store: work.store)
                versions.append((cue, take))
            }
            try Task.checkCancellation()
            try work.adoptLocal(versions, name: "批量系统试配")
            work.systemVoiceID = voice.id
            applied = true
        }
    }
    func cancel() { job?.cancel() }
    func close() {
        guard !closed else { return }
        closed = true
        job?.cancel()
        work.player.stopAudition()
        work.localVoiceBusy = false
        sample = nil
        parked.removeAll()
    }
}
