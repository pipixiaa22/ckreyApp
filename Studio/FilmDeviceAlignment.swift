import Foundation
import Speech
import os

/// The original take remains in the project. Temporary audio exists only in
/// a private, per-operation directory, also on failure or cancellation.
final class VoiceScratch: Sendable {
    private static let live = OSAllocatedUnfairLock(initialState: Set<URL>())
    let directory: URL
    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("manga-voice-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        _ = Self.live.withLock { $0.insert(directory) }
    }
    deinit {
        if Self.live.withLock({ $0.remove(directory) != nil }) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// AppKit may still retain the last sheet when the application exits.
    /// Restrict cleanup to the directories this process actually created.
    static func removeOnTermination() {
        let remaining = live.withLock { entries in
            defer { entries.removeAll() }
            return entries
        }
        for directory in remaining { try? FileManager.default.removeItem(at: directory) }
    }
}

struct RecognizedWord: Sendable {
    let text: String
    let start: Int
    let end: Int
    let confidence: Double
}

struct DeviceAlignmentProvider: SpeechAlignmentProvider {
    var language = "zh-CN"
    var requestPermission = true

    func align(_ file: URL, text: String) async throws -> FilmAlignment {
        try await Self.alignSections(file, text: text) { section, phrases in
            try await DeviceRecognition.transcribe(section, language: language, phrases: phrases,
                                                   allowPrompt: requestPermission)
        }
    }

    @MainActor static func request(for file: URL, phrases: [String] = []) -> SFSpeechURLRecognitionRequest {
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.contextualStrings = phrases
        return request
    }

    /// An authorized app can still lack Dictation or its language assets.
    /// Speech sometimes wraps the local recognizer error in a process error.
    static func recognitionError(_ error: Error) -> Error {
        var cause = error as NSError
        var fallback = LocalVoiceIssue.recognitionUnavailable
        for _ in 0..<5 {
            switch (cause.domain, cause.code) {
            case ("kLSRErrorDomain", 102): return LocalVoiceIssue.languageMissing
            case ("kLSRErrorDomain", 201): return LocalVoiceIssue.dictationDisabled
            case ("kLSRErrorDomain", 301): return CancellationError()
            case ("kAFAssistantErrorDomain", 1700): return LocalVoiceIssue.speechDenied
            case ("kAFAssistantErrorDomain", 1110): return LocalVoiceIssue.noSpeech
            case ("kAFAssistantErrorDomain", 1101), ("kAFAssistantErrorDomain", 1107):
                fallback = .recognitionInterrupted
            default: break
            }
            guard let inner = cause.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            cause = inner
        }
        return fallback
    }

    // Preserve the original word boundaries when the text matches. For short
    // mismatched cues, try local phrase hints once. Prefer the measured words
    // unless the second pass actually matches more of the script.
    private static func refine(_ words: [RecognizedWord], script: String,
                               retry: ([String]) async throws -> [RecognizedWord]) async throws -> [RecognizedWord] {
        guard !words.isEmpty, script.utf16.count <= 256 else { return words }
        func keys(_ value: String) -> [String] {
            FilmTextTiming.letters(value).map(\.key).filter { !$0.isEmpty }
        }
        let plain = SpeechTags.expression.stringByReplacingMatches(
            in: script, range: NSRange(location: 0, length: script.utf16.count), withTemplate: " ")
        let target = keys(plain)
        func distance(_ candidate: [RecognizedWord]) -> Int {
            let tokens = keys(candidate.map(\.text).joined())
            guard tokens.count <= 512 else { return Int.max }
            return tokens.difference(from: target).count
        }
        let difference = distance(words)
        guard !target.isEmpty, difference > 0 else { return words }
        let hints = plain.split { $0.isPunctuation || $0.isWhitespace }
            .filter { (2...6).contains($0.count) }.prefix(100).map(String.init)
        guard !hints.isEmpty else { return words }
        try Task.checkCancellation()
        do {
            let candidate = try await retry(hints)
            return !candidate.isEmpty && distance(candidate) < difference ? candidate : words
        } catch is CancellationError { throw CancellationError() }
        catch LocalVoiceIssue.speechDenied { throw LocalVoiceIssue.speechDenied }
        catch { return words }
    }

    static func alignSections(_ file: URL, text: String,
                              transcribe: (URL, [String]) async throws -> [RecognizedWord]) async throws -> FilmAlignment {
        let length = try FilmAudioReader(file).length
        let window = 45 * FilmClock.rate
        // Speech can drop the entire first phrase when a recording starts
        // abruptly. Pad only the recognition copy, never the take or export.
        let padding = FilmClock.rate / 2
        let scratch = try VoiceScratch()
        defer { withExtendedLifetime(scratch) {} }
        var words = [RecognizedWord]()
        for start in stride(from: 0, to: length, by: window) {
            try Task.checkCancellation()
            let end = min(length, start + window)
            let section = scratch.directory.appendingPathComponent("part-\(start).wav")
            defer { try? FileManager.default.removeItem(at: section) }
            try FilmAudio.writeWAV(file, range: start..<end, padding: padding, to: section)
            func read(_ phrases: [String]) async throws -> [RecognizedWord] {
                let tokens = try await transcribe(section, phrases)
                return tokens.compactMap { token in
                    guard token.start >= 0, token.start < end - start + padding,
                          token.end > padding, token.end >= token.start else { return nil }
                    return RecognizedWord(text: token.text, start: start + max(0, token.start - padding),
                                          end: start + min(end - start, token.end - padding),
                                          confidence: token.confidence)
                }
            }
            let block = try await read([])
            if length <= window { words = try await refine(block, script: text, retry: read) }
            else { words.append(contentsOf: block) }
        }
        try Task.checkCancellation()
        return try Self.map(words, script: text, length: length)
    }

    /// Recognition → pronunciation → displayed text. Retain word boundaries
    /// and confidence, and use the existing grapheme mapper for both passes.
    static func map(_ words: [RecognizedWord], script: String, length: Int) throws -> FilmAlignment {
        guard (1...FilmClock.limit).contains(length), !script.isEmpty else { throw LocalVoiceIssue.noSpeech }
        var tokens = [FilmAlignment.Unit](), spoken = [FilmAlignment.Unit]()
        var previous = 0
        for word in words {
            try Task.checkCancellation()
            guard word.start >= 0, word.end >= word.start, word.start < length,
                  !word.text.isEmpty, (0...1).contains(word.confidence) else { continue }
            let start = max(previous, word.start)
            let end = max(start, min(word.end, length))
            tokens.append(.init(text: word.text, start: start, end: end, confidence: word.confidence))
            let letters = Array(word.text)
            for (index, c) in letters.enumerated() {
                let from = min(length - 1, start + ((end - start) * index / letters.count))
                let to = start + ((end - start) * (index + 1) / letters.count)
                spoken.append(.init(text: String(c), start: from, end: to, confidence: word.confidence))
                previous = from
            }
        }
        guard spoken.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              script.contains(where: { !$0.isWhitespace && !$0.isPunctuation }) else { throw LocalVoiceIssue.noSpeech }
        let recognized = FilmAlignment(units: spoken, words: tokens, onDevice: true)
        try recognized.validate(length: length)
        let cue = FilmCue(text: script, silent: true, silentDuration: length)
        let timing = FilmTextTiming(cue: cue, alignment: recognized)
        let uncertain = Set(timing.uncertain)
        let letters = FilmTextTiming.letters(script)
        guard letters.count == timing.marks.count else { throw LocalVoiceIssue.noSpeech }
        var cursor = 0
        var units = [FilmAlignment.Unit]()
        for (index, mark) in timing.marks.enumerated() {
            while cursor + 1 < spoken.count, spoken[cursor + 1].start <= mark.sample { cursor += 1 }
            let end = index + 1 < timing.marks.count ? timing.marks[index + 1].sample : spoken.last!.end
            units.append(.init(text: String(letters[index].value), start: mark.sample,
                               end: max(mark.sample, end), confidence: spoken[cursor].confidence,
                               review: uncertain.contains(mark.offset) ? true : nil))
        }
        let result = FilmAlignment(units: units, words: tokens, normalized: true, onDevice: true)
        try result.validate(length: length)
        return result
    }
}

/// Keep Speech objects on one actor. A request is never started without
/// device support, and may never fall back to server recognition.
@MainActor private final class DeviceRecognition {
    private let recognizer: SFSpeechRecognizer
    private var task: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var continuation: CheckedContinuation<[RecognizedWord], Error>?

    private init(_ recognizer: SFSpeechRecognizer) { self.recognizer = recognizer }

    static func transcribe(_ file: URL, language: String, phrases: [String],
                           allowPrompt: Bool) async throws -> [RecognizedWord] {
        try Task.checkCancellation()
        var status = SFSpeechRecognizer.authorizationStatus()
        guard status != .denied && status != .restricted else { throw LocalVoiceIssue.speechDenied }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.supportsOnDeviceRecognition else { throw LocalVoiceIssue.recognitionUnavailable }
        if status == .notDetermined && allowPrompt {
            status = await withCheckedContinuation { response in
                SFSpeechRecognizer.requestAuthorization { response.resume(returning: $0) }
            }
        }
        try Task.checkCancellation()
        guard status == .authorized else { throw LocalVoiceIssue.speechDenied }
        guard recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            throw LocalVoiceIssue.recognitionUnavailable
        }
        let session = DeviceRecognition(recognizer)
        return try await session.run(file, phrases: phrases)
    }

    private func run(_ file: URL, phrases: [String]) async throws -> [RecognizedWord] {
        defer { withExtendedLifetime(self) {} }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { response in
                continuation = response
                let request = DeviceAlignmentProvider.request(for: file, phrases: phrases)
                task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
                    if let result, result.isFinal {
                        let words = result.bestTranscription.segments.map { token in
                            RecognizedWord(text: token.substring, start: FilmClock.samples(token.timestamp),
                                           end: FilmClock.samples(token.timestamp + token.duration),
                                           confidence: Double(token.confidence))
                        }
                        Task { @MainActor in self?.finish(.success(words)) }
                    } else if let error {
                        let issue = DeviceAlignmentProvider.recognitionError(error)
                        Task { @MainActor in self?.finish(.failure(issue)) }
                    }
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(90)) } catch { return }
                    self?.finish(.failure(LocalVoiceIssue.recognitionUnavailable))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }
    private func finish(_ result: Result<[RecognizedWord], Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        if case .failure = result { task?.cancel() }
        task = nil
        continuation.resume(with: result)
    }
}
