import AVFoundation
import Accelerate
import AudioToolbox
import Foundation

/// Seek positions are source frames in ExtAudioFile, while the public interface
/// always uses stereo 48 kHz. The system converter keeps its filter state
/// across reads. Only a discontinuity (seek, clip change or loop) resets it.
final class FilmAudioReader {
    private let handle: ExtAudioFileRef
    private let rate: Double
    let length: Int
    private var position = 0

    static var format: AudioStreamBasicDescription {
        .init(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    }
    init(_ url: URL) throws {
        var file: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &file) == noErr, let file else {
            throw StudioError("无法读取音频「\(url.lastPathComponent)」，请尝试 WAV 或 M4A。")
        }
        var format = AudioStreamBasicDescription()
        var total = Int64(0)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var totalSize = UInt32(MemoryLayout<Int64>.size)
        var client = Self.format
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &format) == noErr,
            ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &totalSize, &total) == noErr,
            (8000...384000).contains(format.mSampleRate), (1...8).contains(format.mChannelsPerFrame),
            total > 0, Double(total) / format.mSampleRate <= 43200,
            ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, size, &client) == noErr
        else {
            ExtAudioFileDispose(file)
            throw StudioError("音频采样率、声道或时长无效。请检查「\(url.lastPathComponent)」。")
        }
        handle = file
        rate = format.mSampleRate
        length = max(1, FilmClock.samples(Double(total) / format.mSampleRate))
    }
    deinit { ExtAudioFileDispose(handle) }

    func read(at start: Int, count: Int) throws -> [Float] {
        try Task.checkCancellation()
        guard start >= 0, start <= length, count >= 0, count <= 262144 else { throw StudioError("录音读取区间无效。") }
        if position != start {
            guard ExtAudioFileSeek(handle, Int64((Double(start) * rate / 48000).rounded(.down))) == noErr else {
                throw StudioError("无法定位到所选录音片段。")
            }
            position = start
        }
        var result = [Float](repeating: 0, count: count * 2)
        var remaining = min(count, length - start)
        let startPosition = position
        try result.withUnsafeMutableBytes { raw in
            while remaining > 0 {
                var frames = UInt32(remaining)
                let buffer = AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: frames * 8,
                    mData: raw.baseAddress?.advanced(by: (position - startPosition) * 8))
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
                guard ExtAudioFileRead(handle, &frames, &list) == noErr else { throw StudioError("录音解码失败。") }
                if frames == 0 {
                    guard length - position <= 2048 else { throw StudioError("录音比记录的时长短，请重新导入。") }
                    position += remaining
                    break
                }
                remaining -= Int(frames)
                position += Int(frames)
            }
        }
        return result
    }
}

enum FilmAudio {
    static func ingest(_ url: URL, into store: AssetStore) throws -> FilmSource {
        guard url.isFileURL, AssetRef.audioExtensions.contains(url.pathExtension.lowercased()),
            try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else {
            throw StudioError("请选择本地 WAV、M4A、MP3、AIFF、AAC、CAF 或 FLAC 文件。")
        }
        let audio = try FilmAudioReader(url)
        _ = try audio.read(at: 0, count: min(audio.length, 4096))
        return FilmSource(ref: try store.put(url), name: url.lastPathComponent, length: audio.length)
    }

    static func waveform(_ source: FilmSource, store: AssetStore, bins: Int = 1200) throws -> [Float] {
        let file = try FilmAudioReader(store.url(source.ref))
        let count = max(1, min(file.length, bins))
        var peaks = [Float](repeating: 0, count: count)
        for at in stride(from: 0, to: file.length, by: 32768) {
            let samples = try file.read(at: at, count: min(32768, file.length - at))
            for i in 0..<(samples.count / 2) {
                let bin = (at + i) * count / file.length
                peaks[bin] = max(peaks[bin], abs(samples[2 * i]), abs(samples[2 * i + 1]))
            }
        }
        return peaks
    }

    /// Export a clean, selected region without any original tags, paths or
    /// unselected audio. Only for operations that require a WAV file.
    static func writeWAV(_ clips: [FilmClip], from store: AssetStore, to url: URL) throws {
        try writeBlocks(to: url, frames: clips.reduce(0) { $0 + $1.length }) { write in
            for clip in clips {
                let audio = try FilmAudioReader(store.url(clip.source.ref))
                for at in stride(from: clip.lower, to: clip.upper, by: 16384) {
                    try write(audio.read(at: at, count: min(16384, clip.upper - at)))
                }
            }
        }
    }

    static func writeWAV(_ source: URL, range: Range<Int>, padding: Int, to url: URL) throws {
        let reader = try FilmAudioReader(source)
        guard range.lowerBound >= 0, range.upperBound <= reader.length, !range.isEmpty,
              (0...FilmClock.rate).contains(padding) else {
            throw StudioError("录音区间无效。")
        }
        let silence = [Float](repeating: 0, count: padding * 2)
        try writeBlocks(to: url, frames: range.count + padding * 2) { write in
            if padding > 0 { try write(silence) }
            for at in stride(from: range.lowerBound, to: range.upperBound, by: 16384) {
                try Task.checkCancellation()
                try write(reader.read(at: at, count: min(16384, range.upperBound - at)))
            }
            if padding > 0 { try write(silence) }
        }
    }

    static func writeVoices(_ plan: FilmPlan, from store: AssetStore, to url: URL) throws {
        let mix = FilmMixer(plan, store: store)
        try writeBlocks(to: url, frames: plan.encodedLength) { write in
            for at in stride(from: 0, to: plan.encodedLength, by: 16384) {
                try write(mix.read(at: at, count: min(16384, plan.encodedLength - at), solo: .voice))
            }
        }
    }

    private static func writeBlocks(to url: URL, frames: Int, produce: (([Float]) throws -> Void) throws -> Void) throws {
        guard frames > 0 && frames * 4 + 4096 < Int(UInt32.max) else {
            throw StudioError("WAV 文件须小于 4 GB，请缩短导出范围。")
        }
        var file: ExtAudioFileRef?
        var pcm = FilmAudioReader.format
        var wave = pcm
        wave.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
        wave.mBytesPerFrame = 4
        wave.mBytesPerPacket = 4
        wave.mBitsPerChannel = 16
        guard
            ExtAudioFileCreateWithURL(
                url as CFURL, kAudioFileWAVEType, &wave, nil,
                AudioFileFlags.eraseFile.rawValue, &file) == noErr, let file
        else {
            throw StudioError("无法创建试听文件。")
        }
        defer { ExtAudioFileDispose(file) }
        guard
            ExtAudioFileSetProperty(
                file, kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout.size(ofValue: pcm)), &pcm) == noErr
        else { throw StudioError("录音转换失败。") }
        try produce { samples in
            try Task.checkCancellation()
            try samples.withUnsafeBytes { raw in
                let buffer = AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(raw.count),
                    mData: UnsafeMutableRawPointer(mutating: raw.baseAddress))
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
                guard ExtAudioFileWrite(file, UInt32(samples.count / 2), &list) == noErr else {
                    throw StudioError("无法写入录音片段。")
                }
            }
        }
    }
}

enum FilmSolo: String, CaseIterable {
    case all = "合听"
    case voice = "对白"
    case music = "配乐"
    case effects = "音效"
}

/// Confined to the owning mixer or clip actor. Keep music and voice
/// converters independent even when they point at the same source.
private final class FilmReaders {
    private let store: AssetStore
    private var recent = [(ref: AssetRef, music: Bool, reader: FilmAudioReader)]()
    init(_ store: AssetStore) { self.store = store }
    func reader(_ source: FilmSource, music: Bool = false) throws -> FilmAudioReader {
        let file: FilmAudioReader
        if let i = recent.firstIndex(where: { $0.ref == source.ref && $0.music == music }) {
            file = recent.remove(at: i).reader
        } else {
            if recent.count == 4 { recent.removeFirst() }
            file = try FilmAudioReader(store.url(source.ref))
        }
        guard abs(file.length - source.length) <= 2 else {
            throw StudioError("「\(source.name)」时长与工程记录不同。")
        }
        recent.append((source.ref, music, file))
        return file
    }
}

/// Concatenate only the selected intervals. Short calibration sessions
/// play from the exact samples used for peaks; long recordings stay streamed.
actor FilmClipSamples {
    private let readers: FilmReaders
    private let clips: [FilmClip]
    private let length: Int
    private var pcm: [Float]?

    init(_ clips: [FilmClip], store: AssetStore) {
        readers = FilmReaders(store)
        self.clips = clips
        length = clips.reduce(0) { $0 + $1.length }
    }

    func samples(at start: Int, count: Int) throws -> [Float] {
        try Task.checkCancellation()
        guard start >= 0, (0...262144).contains(count), start <= length - count else {
            throw StudioError("试听区间无效。")
        }
        if let pcm { return Array(pcm[(2 * start)..<(2 * (start + count))]) }
        var result = [Float]()
        var skip = start
        for clip in clips {
            if skip >= clip.length { skip -= clip.length; continue }
            let n = min(count - result.count / 2, clip.length - skip)
            let reader = try readers.reader(clip.source)
            result += try reader.read(at: clip.lower + skip, count: n)
            if result.count == 2 * count { break }
            skip = 0
        }
        return result
    }

    func waveform() throws -> [Float] {
        var peaks = [Float](repeating: 0, count: 1200)
        let retain = length <= 16 * 1024 * 1024 / (2 * MemoryLayout<Float>.stride)
        var decoded = [Float]()
        if retain { decoded.reserveCapacity(length * 2) }
        for at in stride(from: 0, to: length, by: 16384) {
            let block = try samples(at: at, count: min(16384, length - at))
            if retain { decoded += block }
            for i in 0..<(block.count / 2) {
                let bin = (at + i) * peaks.count / length
                peaks[bin] = max(peaks[bin], abs(block[2 * i]), abs(block[2 * i + 1]))
            }
        }
        if retain { pcm = decoded }
        return peaks
    }
}

/// Preview and export use the same limiter and duck envelope.
final class FilmMixer {
    private let plan: FilmPlan
    private let readers: FilmReaders
    private let spans: [Range<Int>]
    // Ends are not sorted when effects overlap. Prefix maxima permit
    // logarithmic seeking without dropping an earlier, longer sound.
    private let effectEnds: [Int]
    private(set) var peak: Float = 0
    private(set) var limited = false
    static let attack = 3840, release = 14400
    static let floor: Float = 0.31622777

    init(_ plan: FilmPlan, store: AssetStore) {
        self.plan = plan
        readers = FilmReaders(store)
        var latest = 0
        effectEnds = plan.effects.map { latest = max(latest, $0.end); return latest }
        var combined = [Range<Int>]()
        for sound in plan.sounds where sound.gain > 0 {
            if let last = combined.last, sound.start - last.upperBound <= Self.attack + Self.release {
                combined[combined.count - 1] = last.lowerBound..<sound.end
            } else {
                combined.append(sound.start..<sound.end)
            }
        }
        spans = combined
    }

    private func firstIndex(_ count: Int, before: (Int) -> Bool) -> Int {
        var left = 0
        var right = count
        while left < right {
            let mid = (left + right) / 2
            if before(mid) { left = mid + 1 } else { right = mid }
        }
        return left
    }

    func read(at start: Int, count: Int, solo: FilmSolo = .all) throws -> [Float] {
        try Task.checkCancellation()
        guard start >= 0, start <= plan.encodedLength, (0...262144).contains(count) else {
            throw StudioError("混音区间无效。")
        }
        let end = min(plan.duration, start + count)
        var out = [Float](repeating: 0, count: count * 2)
        guard end > start else { return out }
        if solo == .all || solo == .voice {
            var index = firstIndex(plan.sounds.count) { plan.sounds[$0].end <= start }
            while index < plan.sounds.count {
                let sound = plan.sounds[index]
                if sound.start >= end { break }
                let lo = max(sound.start, start)
                let hi = min(sound.end, end)
                let file = try readers.reader(sound.clip.source)
                let samples = try file.read(at: sound.clip.lower + lo - sound.start, count: hi - lo)
                var gain = Float(sound.gain)
                out.withUnsafeMutableBufferPointer { dst in
                    vDSP_vsmul(
                        samples, 1, &gain, dst.baseAddress!.advanced(by: (lo - start) * 2), 1,
                        vDSP_Length(samples.count))
                }
                index += 1
            }
        }
        if solo == .all || solo == .effects {
            var index = firstIndex(effectEnds.count) { effectEnds[$0] <= start }
            while index < plan.effects.count {
                let effect = plan.effects[index]
                if effect.start >= end { break }
                index += 1
                guard effect.end > start && effect.sound.gain > 0 else { continue }
                try Task.checkCancellation()
                let lo = max(start, effect.start), hi = min(end, effect.end)
                let clip = effect.sound.clip
                let samples = try readers.reader(clip.source).read(at: clip.lower + lo - effect.start, count: hi - lo)
                let gain = Float(effect.sound.gain)
                let offset = 2 * (lo - start)
                for i in samples.indices { out[offset + i] += samples[i] * gain }
            }
        }
        if let music = plan.music, solo == .all || solo == .music, end > music.start {
            let file = try readers.reader(music.clip.source, music: true)
            let stop = min(plan.duration, music.loop ? plan.duration : music.start + music.clip.length)
            var at = max(start, music.start)
            var span = firstIndex(spans.count) { spans[$0].upperBound + Self.release <= at }
            while at < min(stop, end) {
                let offset = (at - music.start) % music.clip.length
                let n = min(music.clip.length - offset, min(stop, end) - at)
                let samples = try file.read(at: offset + music.clip.lower, count: n)
                for i in 0..<n {
                    let t = at + i
                    var g = Float(music.gain)
                    if music.fadeIn > 0 { g *= min(1, Float(t - music.start) / Float(music.fadeIn)) }
                    if music.fadeOut > 0 { g *= min(1, Float(stop - t) / Float(music.fadeOut)) }
                    if music.duck && solo == .all {
                        while span < spans.count && spans[span].upperBound + Self.release <= t { span += 1 }
                        if span < spans.count {
                            let window = spans[span]
                            let ramp = max(
                                Float(window.lowerBound - t) / Float(Self.attack),
                                Float(t - window.upperBound) / Float(Self.release)
                            ).bounded(0, 1)
                            g *= Self.floor + (1 - Self.floor) * ramp
                        }
                    }
                    let p = (t - start) * 2
                    out[p] += samples[i * 2] * g
                    out[p + 1] += samples[i * 2 + 1] * g
                }
                at += n
            }
        }
        for i in out.indices {
            let x = out[i]
            guard x.isFinite else { throw StudioError("录音样本无效。") }
            let level = abs(x)
            peak = max(peak, level)
            if level > 0.90 {
                limited = true
                out[i] = (x < 0 ? -1 : 1) * (0.90 + 0.08 * tanhf((level - 0.90) / 0.08))
            }
        }
        return out
    }
}

extension FilmDraft {
    /// Validate a portable project at the trust boundary without retaining
    /// decoded waveforms. The same long source can occur in many segments.
    func validateFiles(_ store: AssetStore) throws {
        var inspected = [AssetRef: Int]()
        var tables = [AssetRef: Int]()
        func verify(_ source: FilmSource) throws {
            try Task.checkCancellation()
            if let length = inspected[source.ref] {
                guard length == source.length else { throw StudioError("同一录音的长度记录不一致。") }
                return
            }
            let file = try FilmAudioReader(store.url(source.ref))
            guard abs(file.length - source.length) <= 2 else { throw StudioError("录音长度与工程记录不符。") }
            _ = try file.read(at: 0, count: min(4096, file.length))
            inspected[source.ref] = source.length
        }
        if let music { try verify(music.clip.source) }
        for effect in effects ?? [] { try verify(effect.clip.source) }
        for source in inbox { try verify(source) }
        for line in cues {
            for take in line.takes {
                for clip in take.clips { try verify(clip.source) }
                if let table = take.alignment, take.length < tables[table, default: Int.max] {
                    _ = try FilmAlignment.read(table, store: store, length: take.length)
                    tables[table] = take.length
                }
            }
        }
    }
}
