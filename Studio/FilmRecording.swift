import CryptoKit
import Foundation

/// Recording edits never rewrite the original file. A long recording remains
/// one source even when its non-overlapping regions span several scenes.
enum FilmRecording {
    static func bind(_ source: FilmSource, to cue: inout FilmCue) {
        cue.adopt(FilmTake(clips: [FilmClip(source)], transcript: cue.reading))
    }

    static func append(_ clip: FilmClip, at offset: Int, to cue: inout FilmCue) throws {
        guard var version = cue.take, let last = version.clips.last, offset > last.textStart,
            offset < cue.text.utf16.count, cue.text.graphemeBoundaries.contains(offset)
        else {
            throw StudioError("请在上段之后选择新录音的起始字。")
        }
        var clip = clip
        clip.textStart = offset
        version.id = UUID()
        version.clips.append(clip)
        version.voice = nil
        version.requestKey = nil
        version.alignment = nil
        version.transcript = cue.reading
        cue.adopt(version)
    }

    static func trim(_ version: FilmTake, clip index: Int, range: Range<Int>, store: AssetStore) throws -> FilmTake {
        guard version.clips.indices.contains(index), !range.isEmpty, range.lowerBound >= 0,
            range.upperBound <= version.clips[index].source.length
        else { throw StudioError("请检查录音的入点和出点。") }
        var result = version
        result.id = UUID()
        result.requestKey = nil
        result.clips[index].lower = range.lowerBound
        result.clips[index].upper = range.upperBound
        result.alignment = nil
        if let ref = version.alignment, version.clips.count == 1 {
            let original = try FilmAlignment.read(ref, store: store, length: version.length)
            let delta = range.lowerBound - version.clips[0].lower
            let clip = original.slice(delta..<(delta + range.count))
            if !clip.units.isEmpty { result.alignment = try clip.store(in: store, length: range.count) }
        }
        return result
    }

    static func replace(_ source: FilmSource, in version: FilmTake, index: Int) throws -> FilmTake {
        guard version.clips.indices.contains(index) else { throw StudioError("找不到这段录音。") }
        var result = version
        result.id = UUID()
        result.clips[index] = FilmClip(source, textStart: version.clips[index].textStart)
        result.alignment = nil
        result.requestKey = nil
        result.voice = nil
        return result
    }

    static func split(
        _ clip: FilmClip, cues: [FilmCue], cuts: [Int],
        alignment: FilmAlignment?, store: AssetStore
    ) throws -> [FilmCue] {
        let bounds = [0] + cuts + [clip.length]
        guard cuts.count + 1 == cues.count, zip(bounds, bounds.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw StudioError("请按顺序为每句标记分界，不能重叠或超出录音。")
        }
        let group = UUID()
        return try cues.enumerated().map { i, line in
            var cue = line
            let range = bounds[i]..<bounds[i + 1]
            let part = FilmClip(clip.source, from: clip.lower + range.lowerBound, to: clip.lower + range.upperBound)
            var version = FilmTake(clips: [part], transcript: line.reading)
            cue.trailingSilence = 0
            if let alignment {
                let slice = alignment.slice(range)
                if !slice.units.isEmpty {
                    version.alignment = try slice.store(in: store, length: part.length)
                    if let last = slice.units.last(where: { $0.text.contains { !$0.isPunctuation && !$0.isWhitespace } }
                    ) {
                        cue.trailingSilence = max(0, part.length - last.end)
                    }
                }
            }
            cue.adopt(version)
            cue.continuous = group
            return cue
        }
    }

    static func script(_ lines: [FilmCue]) -> String { lines.map(\.reading).joined(separator: "\n") }

    static func boundaries(_ lines: [FilmCue], alignment: FilmAlignment, length: Int) throws -> [Int] {
        try alignment.validate(length: length)
        let text = script(lines)
        let (mapped, _) = FilmTextTiming.match(FilmTextTiming.letters(text), to: alignment)
        var offset = 0
        var cuts = [Int]()
        for (index, line) in lines.enumerated() {
            let letters = FilmTextTiming.letters(line.reading)
            if index > 0 {
                guard let first = letters.first(where: { !$0.key.isEmpty }),
                    let sample = mapped[offset + first.offset], sample > (cuts.last ?? 0), sample < length
                else {
                    throw StudioError("第 \(index + 1) 句起点不明确，请试听后手动分句。")
                }
                cuts.append(sample)
            }
            offset += line.reading.utf16.count + 1
        }
        return cuts
    }

    static func align(
        _ clips: [FilmClip], transcript: String, service: any FilmSpeech,
        store: AssetStore
    ) async throws -> FilmAlignment {
        let length = clips.reduce(0) { $0 + $1.length }
        guard length > 0, length * 4 + 4096 < 1_000_000_000, !transcript.isEmpty else {
            throw StudioError("请填写朗读稿，所选录音转换为 WAV 后须小于 1 GB。")
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: temp) }
        try FilmAudio.writeWAV(clips, from: store, to: temp)
        let result = try await service.align(temp, text: transcript)
        try result.validate(length: length)
        return result
    }
}

struct FilmSpeechJob: Identifiable, Equatable {
    let id: UUID
    let expectedTake: UUID?
    let silent: Bool
    let roleName: String
    let voice: FilmVoice
    let reading: String
    let key: String
    let chunks: [String]
    var characters: Int { reading.unicodeScalars.count }

    init(_ cue: FilmCue, role: FilmRole?, voice: FilmVoice, limit: Int) throws {
        id = cue.id
        expectedTake = cue.chosen
        silent = cue.silent
        roleName = role?.name ?? "单句"
        self.voice = voice
        reading = cue.reading
        guard !reading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, voice.valid, limit > 0 else {
            throw StudioError("请检查朗读内容和音色。")
        }
        struct Input: Encodable {
            let provider = "elevenlabs-v1"
            let format = ElevenSpeech.format
            let voice: FilmVoice
            let text: String
            let limit: Int
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var identity = voice
        identity.name = ""
        let data = try encoder.encode(Input(voice: identity, text: reading, limit: limit))
        key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        var parts = [String]()
        var remaining = reading[...]
        while !remaining.isEmpty {
            var boundary = remaining.startIndex
            var best: String.Index?
            var count = 0
            for ch in remaining {
                let n = ch.unicodeScalars.count
                if count + n > limit { break }
                count += n
                boundary = remaining.index(after: boundary)
                if ch.isPunctuation || ch.isWhitespace { best = boundary }
            }
            guard boundary > remaining.startIndex else { throw StudioError("当前模型无法容纳此字符，请换用其他模型。") }
            if boundary != remaining.endIndex, let best { boundary = best }
            parts.append(String(remaining[..<boundary]))
            remaining = remaining[boundary...]
        }
        chunks = parts
    }

    func render(_ service: any FilmSpeech, into store: AssetStore) async throws -> FilmTake {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        var units = [FilmAlignment.Unit]()
        var complete = true
        var offset = 0
        var normalized = false
        var parts = [FilmClip]()
        for (i, text) in chunks.enumerated() {
            try Task.checkCancellation()
            let result = try await service.synthesize(text, voice: voice)
            let ext = result.data.starts(with: Data("RIFF".utf8)) ? "wav" : "mp3"
            let path = folder.appendingPathComponent("配音-\(i + 1).\(ext)")
            try result.data.write(to: path)
            let audio = try FilmAudio.ingest(path, into: store)
            parts.append(FilmClip(audio))
            if let timing = result.timing, (try? timing.validate(length: audio.length)) != nil {
                for u in timing.units {
                    units.append(
                        .init(
                            text: u.text, start: offset + min(u.start, audio.length - 1),
                            end: offset + min(u.end, audio.length), loss: u.loss))
                }
                normalized = normalized || timing.normalized
            } else {
                complete = false
            }
            offset += audio.length
        }
        if parts.count > 1 {
            let path = folder.appendingPathComponent("合并配音.wav")
            try FilmAudio.writeWAV(parts, from: store, to: path)
            parts = [FilmClip(try FilmAudio.ingest(path, into: store))]
        }
        var version = FilmTake(clips: parts, transcript: reading, voice: voice, requestKey: key)
        if complete, !units.isEmpty {
            version.alignment = try? FilmAlignment(units: units, normalized: normalized).store(
                in: store, length: version.length)
        }
        return version
    }
}
