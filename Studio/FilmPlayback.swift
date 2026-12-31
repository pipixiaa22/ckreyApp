import AVFoundation
import AppKit
import Combine

/// The scheduling loop owns the mixer. Produce small blocks ahead of the
/// device clock and never hold a PCM buffer for the whole episode.
private actor PreviewMix {
    let mixer: FilmMixer
    init(plan: FilmPlan, store: AssetStore) { mixer = FilmMixer(plan, store: store) }
    func samples(_ start: Int, _ count: Int, solo: FilmSolo) throws -> [Float] {
        try mixer.read(at: start, count: count, solo: solo)
    }
}

@MainActor final class FilmPlayback: ObservableObject {
    @Published private(set) var head = 0
    @Published private(set) var image: CGImage?
    // Hold one display frame while an edit rebuilds timing. The old plan,
    // audio and renderer are still discarded immediately.
    private var imageScene: UUID?
    private(set) var placeholder: (scene: UUID, size: CGSize, image: CGImage)?
    @Published private(set) var playing = false
    @Published private(set) var playingTake: UUID?
    @Published private(set) var playingSample: String?
    @Published var solo = FilmSolo.all
    @Published var error: String?
    @Published var looping = false
    private var plan: FilmPlan?
    private var frames: FilmFrames?
    private var mix: PreviewMix?
    private var generation = UUID()
    private var playback: Task<Void, Never>?
    private var painter: Task<Void, Never>?
    private var requested: Int?
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var audition: AVAudioPlayer?
    private var auditionTask: Task<Void, Never>?
    private var auditionToken = UUID()
    var onAdvance: ((Int) -> Void)?
    private var lastShot: Int?

    func load(_ plan: FilmPlan, store: AssetStore, at sample: Int) {
        reset(keepingPreview: true)
        self.plan = plan
        frames = FilmFrames(plan: plan, store: store, preview: true, space: FilmFrames.videoSpace)
        mix = PreviewMix(plan: plan, store: store)
        seek(sample)
    }
    func reset(keepingPreview: Bool = false) {
        if !keepingPreview {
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
        playback = nil
        node?.stop()
        engine?.stop()
        node = nil
        engine = nil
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
        guard painter == nil else { return }
        let token = generation
        painter = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == token { self.painter = nil } }
            do {
                while let position = self.requested, token == self.generation {
                    self.requested = nil
                    let frame = try await frames.image(at: position)
                    try Task.checkCancellation()
                    guard token == self.generation else { return }
                    if self.playing || self.requested == nil {
                        self.placeholder = nil
                        self.imageScene = plan.shots[plan.shotIndex(at: position)].scene.id
                        self.image = frame
                    }
                }
            } catch is CancellationError {} catch {
                if token == self.generation {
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
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else {
            throw StudioError("无法初始化播放设备。")
        }
        self.node = node
        self.engine = engine
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
        defer {
            node.stop()
            engine.stop()
        }
        var queued = range.lowerBound
        func schedule(until end: Int) async throws {
            while queued < min(end, range.upperBound) {
                let n = min(4096, range.upperBound - queued)
                let samples = try await mix.samples(queued, n, solo: solo)
                try Task.checkCancellation()
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
                    let channels = buffer.floatChannelData
                else { throw StudioError("播放缓冲不足。") }
                buffer.frameLength = AVAudioFrameCount(n)
                for i in 0..<n {
                    channels[0][i] = samples[i * 2]
                    channels[1][i] = samples[i * 2 + 1]
                }
                enqueue(buffer, on: node)
                queued += n
            }
        }
        try await schedule(until: range.lowerBound + 16384)
        node.play()
        var last = -1
        var lastTick = ProcessInfo.processInfo.systemUptime
        while true {
            try Task.checkCancellation()
            if let render = node.lastRenderTime, let time = node.playerTime(forNodeTime: render) {
                let position = range.lowerBound + Int(time.sampleTime)
                if position >= range.upperBound { break }
                if position != last {
                    lastTick = ProcessInfo.processInfo.systemUptime
                    if position / FilmClock.frame != last / FilmClock.frame { show(position) }
                    last = position
                }
                try await schedule(until: position + 16384)
            }
            if ProcessInfo.processInfo.systemUptime - lastTick > 2 {
                throw StudioError("播放设备未响应，请检查音频输出设置。")
            }
            try await Task.sleep(for: .milliseconds(9))
        }
    }

    /// Enqueue without waiting for the device to consume the first buffer.
    private func enqueue(_ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode) {
        player.scheduleBuffer(buffer, completionHandler: nil)
    }
    func stopAudition() {
        auditionToken = UUID()
        auditionTask?.cancel()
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
        auditionTask = Task { [weak self] in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                let task = Task.detached { try FilmAudio.writeWAV(take.clips, from: store, to: file) }
                try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                try Task.checkCancellation()
                guard let self, self.auditionToken == token else { return }
                let player = try AVAudioPlayer(contentsOf: file)
                self.audition = player
                guard player.play() else { throw StudioError("无法播放这段配音。") }
                while player.isPlaying { try await Task.sleep(for: .milliseconds(100)) }
                if self.auditionToken == token { self.stopAudition() }
            } catch is CancellationError {} catch {
                if let self, self.auditionToken == token {
                    self.stopAudition()
                    self.error = error.localizedDescription
                }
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
