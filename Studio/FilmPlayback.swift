import AVFoundation
import AppKit
import Observation

/// The scheduling loop owns the mixer. Produce small blocks ahead of the
/// device clock and never hold a PCM buffer for the whole episode.
private actor PreviewMix {
    let mixer: FilmMixer
    init(plan: FilmPlan, store: AssetStore) { mixer = FilmMixer(plan, store: store) }
    func samples(_ start: Int, _ count: Int, solo: FilmSolo) throws -> [Float] {
        try mixer.read(at: start, count: count, solo: solo)
    }
}

/// Prepared off the main thread, then controlled only by the main actor.
private final class FilmAudioGraph: @unchecked Sendable {
    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let format: AVAudioFormat

    init() throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else {
            throw StudioError("无法初始化播放设备。")
        }
        self.format = format
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try Task.checkCancellation()
        try engine.start()
    }
    // Scheduling is nonblocking. Awaiting playback here would starve the next block.
    func enqueue(_ buffer: AVAudioPCMBuffer) {
        node.scheduleBuffer(buffer, completionHandler: nil)
    }
    deinit { engine.stop() }
}

/// One output graph per workbench. A new transport, audition or calibration
/// range invalidates suspended schedulers before reusing the same node.
@MainActor final class FilmAudioOutput {
    @ObservationIgnored private var pending: Task<FilmAudioGraph, Error>?
    private var graph: FilmAudioGraph?
    private var session = 0
    private var start = 0
    private var end = 0

    func prewarm() {
        guard pending == nil, graph == nil else { return }
        pending = Task.detached(priority: .userInitiated) { try FilmAudioGraph() }
    }

    func stop() {
        session += 1
        if let node = graph?.node, node.isPlaying { node.stop() }
    }

    func close() {
        stop()
        pending?.cancel()
        pending = nil
        graph?.engine.stop()
        graph = nil
    }

    var position: Int? {
        guard let node = graph?.node, node.isPlaying,
              let render = node.lastRenderTime, let time = node.playerTime(forNodeTime: render) else { return nil }
        return min(end, start + max(0, Int(time.sampleTime)))
    }

    func play(_ range: Range<Int>, read: (Int, Int) async throws -> [Float], tick: (Int) -> Void) async throws {
        try Task.checkCancellation()
        guard !range.isEmpty else { return }
        stop()
        let id = session
        defer { if id == session { stop() } }
        if graph?.engine.isRunning == false { graph = nil }
        prewarm()
        if let pending {
            defer { if id == session { self.pending = nil } }
            let prepared = try await pending.value
            guard id == session else { throw CancellationError() }
            graph = prepared
        }
        guard let graph else { throw StudioError("无法启动播放设备。") }
        start = range.lowerBound
        end = range.upperBound
        var queued = start
        func schedule(_ block: Int) async throws {
            let n = min(block, range.upperBound - queued)
            let samples = try await read(queued, n)
            try Task.checkCancellation()
            guard id == session else { throw CancellationError() }
            guard samples.count == 2 * n,
                  let buffer = AVAudioPCMBuffer(pcmFormat: graph.format, frameCapacity: AVAudioFrameCount(n)),
                  let channels = buffer.floatChannelData else { throw StudioError("播放缓冲不足。") }
            buffer.frameLength = AVAudioFrameCount(n)
            for i in 0..<n {
                channels[0][i] = samples[i * 2]
                channels[1][i] = samples[i * 2 + 1]
            }
            graph.enqueue(buffer)
            queued += n
        }
        // Start with 43 ms of audio; fill the remaining runway while playing.
        try await schedule(2048)
        guard graph.engine.isRunning else { throw StudioError("播放设备已断开，请检查音频输出设置。") }
        graph.node.play()
        var last = start
        var lastTick = ProcessInfo.processInfo.systemUptime
        while id == session {
            try Task.checkCancellation()
            if let time = position, time != last {
                last = time
                lastTick = ProcessInfo.processInfo.systemUptime
                if time >= end { return }
                tick(time)
            }
            while queued < min(end, last + 16384) { try await schedule(4096) }
            if ProcessInfo.processInfo.systemUptime - lastTick > 2 {
                throw StudioError("播放设备未响应，请检查音频输出设置。")
            }
            try await Task.sleep(for: .milliseconds(9))
        }
        throw CancellationError()
    }
}

@MainActor @Observable final class FilmPlayback {
    private(set) var head = 0
    private(set) var image: CGImage?
    // Hold one display frame while an edit rebuilds timing. The old plan,
    // audio and renderer are still discarded immediately.
    private var imageScene: UUID?
    private(set) var placeholder: (scene: UUID, size: CGSize, image: CGImage)?
    private(set) var playing = false
    private(set) var playingTake: UUID?
    private(set) var playingSample: String?
    var solo = FilmSolo.all
    var error: String?
    var looping = false
    private var plan: FilmPlan?
    private(set) var frames: FilmFrames?
    private var mix: PreviewMix?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var playback: Task<Void, Never>?
    @ObservationIgnored private var painter: Task<Void, Never>?
    private var requested: Int?
    let audio = FilmAudioOutput()
    private var audition: AVAudioPlayer?
    @ObservationIgnored private var auditionTask: Task<Void, Never>?
    @ObservationIgnored private var auditionToken = UUID()
    @ObservationIgnored var onAdvance: ((Int) -> Void)?
    private var lastShot: Int?

    func load(_ plan: FilmPlan, store: AssetStore, at sample: Int) {
        reset(keepingPreview: true)
        self.plan = plan
        frames = FilmFrames(plan: plan, store: store, preview: true, space: FilmFrames.videoSpace)
        mix = PreviewMix(plan: plan, store: store)
        if plan.hasSound { audio.prewarm() }
        seek(sample)
    }
    func reset(keepingPreview: Bool = false) {
        if !keepingPreview {
            audio.close()
            placeholder = nil
        } else if let image, let plan, let imageScene {
            placeholder = (imageScene, plan.size, image)
        }
        pause()
        stopAudition()
        generation = UUID()
        painter?.cancel()
        painter = nil
        requested = nil
        lastShot = nil
        plan = nil
        frames = nil
        mix = nil
        imageScene = nil
        image = nil
        error = nil
    }
    func pause() {
        playback?.cancel()
        if playback != nil { audio.stop() }
        playback = nil
        playing = false
    }
    func seek(_ time: Int) {
        if playing { pause() }
        show(time)
    }
    private func show(_ sample: Int) {
        guard let plan, let frames else { return }
        head = sample.bounded(0, plan.duration - 1)
        let index = plan.shotIndex(at: head)
        if index != lastShot {
            lastShot = index
            onAdvance?(index)
        }
        let next = head / FilmClock.frame * FilmClock.frame
        if requested == next { return }
        requested = next
        // During playback keep the device clock moving and coalesce ticks.
        // A scrub, in contrast, cancels decode immediately and invalidates
        // both the result and error paths of the superseded request.
        if playing && painter != nil { return }
        painter?.cancel()
        generation = UUID()
        let token = generation
        painter = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if self.generation == token { self.painter = nil } }
            do {
                while let position = self.requested, token == self.generation {
                    let frame = try await frames.image(at: position)
                    try Task.checkCancellation()
                    guard token == self.generation else { return }
                    self.placeholder = nil
                    self.imageScene = plan.shots[plan.shotIndex(at: position)].scene.id
                    self.image = frame
                    if self.requested == position { return }
                }
            } catch is CancellationError {} catch {
                if token == self.generation {
                    self.requested = nil
                    self.error = error.localizedDescription
                    self.pause()
                }
            }
        }
    }
    func toggle() {
        guard let plan else { return }
        if playing { pause() } else { play((head >= plan.duration - FilmClock.frame ? 0 : head)..<plan.duration) }
    }
    func play(_ range: Range<Int>) {
        guard let plan, let mix, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= plan.duration else {
            return
        }
        pause()
        stopAudition()
        error = nil
        playing = true
        show(range.lowerBound)
        playback = Task { [weak self] in
            guard let self else { return }
            do {
                repeat {
                    try Task.checkCancellation()
                    if plan.hasSound {
                        try await self.playWithSound(range, mix: mix)
                    } else {
                        let start = ProcessInfo.processInfo.systemUptime
                        while true {
                            try Task.checkCancellation()
                            let offset = FilmClock.samples(ProcessInfo.processInfo.systemUptime - start)
                            if offset >= range.count { break }
                            self.show(range.lowerBound + offset)
                            try await Task.sleep(for: .milliseconds(12))
                        }
                    }
                    try Task.checkCancellation()
                } while self.looping
                self.show(range.upperBound - 1)
                self.pause()
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                self.pause()
            }
        }
    }
    private func playWithSound(_ range: Range<Int>, mix: PreviewMix) async throws {
        show(range.lowerBound)
        try await audio.play(range) { at, n in
            try await mix.samples(at, n, solo: self.solo)
        } tick: { position in
            if position / FilmClock.frame != self.head / FilmClock.frame { self.show(position) }
        }
    }

    func stopAudition() {
        auditionToken = UUID()
        auditionTask?.cancel()
        if auditionTask != nil { audio.stop() }
        auditionTask = nil
        audition?.stop()
        audition = nil
        playingTake = nil
        playingSample = nil
    }
    func audition(_ take: FilmTake, store: AssetStore) {
        if playingTake == take.id {
            stopAudition()
            return
        }
        pause()
        stopAudition()
        playingTake = take.id
        let token = auditionToken
        let source = FilmClipSamples(take.clips, store: store)
        auditionTask = Task { [weak self, audio] in
            do {
                try await audio.play(0..<take.length, read: { try await source.samples(at: $0, count: $1) },
                                     tick: { _ in })
            } catch {
                if self?.auditionToken == token && !(error is CancellationError) {
                    self?.error = error.localizedDescription
                }
            }
            if let self, self.auditionToken == token {
                self.playingTake = nil
                self.auditionTask = nil
            }
        }
    }
    func sample(_ data: Data, id: String? = nil) throws {
        pause()
        stopAudition()
        let player = try AVAudioPlayer(data: data)
        audition = player
        guard player.play() else { throw StudioError("试听样本无法播放。") }
        playingSample = id
        let token = auditionToken
        auditionTask = Task { [weak self] in
            while player.isPlaying && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            if self?.auditionToken == token { self?.stopAudition() }
        }
    }
}
