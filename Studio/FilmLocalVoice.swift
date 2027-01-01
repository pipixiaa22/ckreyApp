import AVFoundation
import Accelerate
import Foundation

/// A/B preview uses an isolated asset store. Only the range the author
/// explicitly adopts is copied to the project, as a 48 kHz WAV.
struct LocalVoiceSample: Sendable {
    let scratch: VoiceScratch
    let store: AssetStore
    let source: FilmSource
    let peaks: [Float]
    let suggested: Range<Int>?
    var full: Range<Int> { 0..<source.length }

    static func prepare(_ file: URL, scratch: VoiceScratch, name: String) throws -> LocalVoiceSample {
        try Task.checkCancellation()
        let store = try AssetStore(scratch.directory.appendingPathComponent("preview", isDirectory: true))
        var source = try FilmAudio.ingest(file, into: store)
        source.name = name
        let peaks = try FilmAudio.waveform(source, store: store)
        let span = try detectVoice(file)
        return LocalVoiceSample(scratch: scratch, store: store, source: source, peaks: peaks, suggested: span)
    }

    // Ten millisecond RMS windows. Ignore isolated clicks and keep breath
    // room outside the two consecutive windows used to detect speech.
    private static func detectVoice(_ url: URL) throws -> Range<Int>? {
        let reader = try FilmAudioReader(url)
        let step = FilmClock.rate / 100
        var levels = [Float]()
        for at in stride(from: 0, to: reader.length, by: 48000) {
            try Task.checkCancellation()
            let samples = try reader.read(at: at, count: min(48000, reader.length - at))
            samples.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                for i in stride(from: 0, to: samples.count, by: step * 2) {
                    var rms: Float = 0
                    vDSP_rmsqv(base.advanced(by: i), 1, &rms, vDSP_Length(min(step * 2, samples.count - i)))
                    levels.append(rms)
                }
            }
        }
        guard levels.count >= 2 else { return nil }
        let threshold = max(0.0025, min(0.018, (levels.max() ?? 0) * 0.04))
        let pairs = 1..<levels.count
        func voiced(_ index: Int) -> Bool { levels[index - 1] >= threshold && levels[index] >= threshold }
        guard let first = pairs.first(where: voiced), let last = pairs.last(where: voiced) else { return nil }
        return max(0, (first - 1) * step - 2880)..<min(reader.length, (last + 1) * step + 5760)
    }

    func take(_ range: Range<Int>, transcript: String, id: UUID = UUID()) -> FilmTake {
        FilmTake(id: id, clips: [FilmClip(source, from: range.lowerBound, to: range.upperBound)],
                 transcript: transcript, createdAt: Date())
    }
    func adopt(_ range: Range<Int>, transcript: String, into destination: AssetStore) throws -> FilmTake {
        try Task.checkCancellation()
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= source.length else {
            throw StudioError("请检查本句录音的入点和出点。")
        }
        var saved = source
        if range == full {
            _ = try destination.put(store.url(source.ref), expected: source.ref)
        } else {
            let url = scratch.directory.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: url) }
            try FilmAudio.writeWAV([FilmClip(source, from: range.lowerBound, to: range.upperBound)], from: store, to: url)
            try Task.checkCancellation()
            saved = try FilmAudio.ingest(url, into: destination)
            saved.name = source.name
        }
        try Task.checkCancellation()
        return FilmTake(clips: [FilmClip(saved)], transcript: transcript, createdAt: Date())
    }
}

struct SystemVoice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let language: String
    var label: String { name + " · " + language }
    static func inventory() -> [SystemVoice] {
        AVSpeechSynthesisVoice.speechVoices().compactMap { voice -> SystemVoice? in
            guard voice.identifier.hasPrefix("com.apple."), !voice.voiceTraits.contains(.isPersonalVoice)
            else { return nil }
            return SystemVoice(id: voice.identifier, name: voice.name, language: voice.language)
        }.sorted { ($0.language, $0.name, $0.id) < ($1.language, $1.name, $1.id) }
    }
    static func preferred(in voices: [SystemVoice]) -> SystemVoice? {
        voices.first { $0.language == "zh-CN" && $0.id.lowercased().hasSuffix(".tingting") }
            ?? voices.first { $0.language == "zh-CN" } ?? voices.first { $0.language == "en-US" } ?? voices.first
    }
    func synthesize(_ text: String, rate: Double) async throws -> LocalVoiceSample {
        let script = SpeechTags.expression.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !script.isEmpty else { throw StudioError("请先填写本句朗读稿。") }
        try Task.checkCancellation()
        let scratch = try VoiceScratch()
        let url = scratch.directory.appendingPathComponent("placeholder.wav")
        try await SystemSpeech.write(script, voice: id, rate: rate, to: url)
        try Task.checkCancellation()
        return try LocalVoiceSample.prepare(url, scratch: scratch, name: "系统试配 · \(name).wav")
    }
}

/// Synthesizer buffers can be emitted off the main thread, faster than
/// real time. Serialize conversion, completion and cancellation in this sink.
private final class SpeechFileSink: @unchecked Sendable {
    private let lock = NSLock()
    private var writer: VoicePCMWriter?
    private var closed = false
    let url: URL
    init(_ url: URL) { self.url = url }
    func receive(_ buffer: AVAudioBuffer) throws -> Bool {
        try lock.withLock {
            guard !closed else { return false }
            guard let pcm = buffer as? AVAudioPCMBuffer else { throw LocalVoiceIssue.synthesisFailed }
            if pcm.frameLength == 0 {
                guard let writer else { throw LocalVoiceIssue.synthesisFailed }
                try writer.finish()
                closed = true
                return true
            }
            if writer == nil { writer = try VoicePCMWriter(url, format: pcm.format, streaming: false) }
            writer?.append(pcm)
            return false
        }
    }
    func cancel() {
        lock.withLock {
            closed = true
            try? writer?.finish()
            writer = nil
        }
    }
}

@MainActor private final class SystemSpeech {
    private let synth = AVSpeechSynthesizer()
    private var result: CheckedContinuation<Void, Error>?
    private var timeout: Task<Void, Never>?
    private let sink: SpeechFileSink
    private init(_ url: URL) { sink = SpeechFileSink(url) }

    static func write(_ script: String, voice: String, rate: Double, to url: URL) async throws {
        guard voice.hasPrefix("com.apple."), let installed = AVSpeechSynthesisVoice(identifier: voice),
              !installed.voiceTraits.contains(.isPersonalVoice) else { throw LocalVoiceIssue.noVoice }
        let utterance = AVSpeechUtterance(string: script)
        utterance.voice = installed
        utterance.rate = (AVSpeechUtteranceDefaultSpeechRate * Float(rate))
            .bounded(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceMaximumSpeechRate)
        let request = SystemSpeech(url)
        try await request.run(utterance)
    }

    private func run(_ utterance: AVSpeechUtterance) async throws {
        defer { withExtendedLifetime(self) {} }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { reply in
                result = reply
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    self?.finish(.failure(LocalVoiceIssue.synthesisFailed))
                }
                synth.write(utterance) { @Sendable [weak self, sink] buffer in
                    do {
                        if try sink.receive(buffer) { Task { @MainActor in self?.finish(.success(())) } }
                    } catch {
                        Task { @MainActor in self?.finish(.failure(error)) }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ outcome: Result<Void, Error>) {
        guard let result else { return }
        self.result = nil
        timeout?.cancel()
        timeout = nil
        if case .failure = outcome {
            synth.stopSpeaking(at: .immediate)
            sink.cancel()
        }
        result.resume(with: outcome)
    }
}
