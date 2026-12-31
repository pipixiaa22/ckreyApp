import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Each track owns a dedicated writer queue. The rendering task awaits
/// credits without blocking a Swift executor. A credit covers construction,
/// queueing and the append itself, so at most three frames can be outstanding.
final class WriterLane: @unchecked Sendable {
    typealias Append = () throws -> Void
    private let input: AVAssetWriterInput
    private let writer: AVAssetWriter
    private let condition = NSCondition()
    private var jobs = [(append: Append, last: Bool)]()
    private var outstanding = 0
    private var waiting: CheckedContinuation<Void, Error>?
    private var draining = false
    private var result: Result<Void, Error>?
    private var lastActivity = ProcessInfo.processInfo.systemUptime
    private var appendTime = 0.0
    private let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))

    init(_ writer: AVAssetWriter, _ input: AVAssetWriterInput) {
        self.writer = writer
        self.input = input
        watchdog.setEventHandler { [weak self] in self?.checkWriter() }
        watchdog.schedule(deadline: .now() + 1, repeating: 1)
        watchdog.resume()
        input.requestMediaDataWhenReady(on: DispatchQueue(label: "manga.append." + input.mediaType.rawValue,
                                                         qos: .userInitiated)) { [weak self] in self?.consume() }
    }

    private func checkWriter() {
        let stalled = condition.withLock { ProcessInfo.processInfo.systemUptime - lastActivity > 30 }
        if writer.status == .failed || stalled {
            fail(writer.error ?? StudioError("编码器长时间没有响应。"))
        }
    }

    private func resolve(_ value: Result<Void, Error>) {
        condition.lock()
        defer { condition.unlock() }
        guard result == nil else { return }
        result = value
        jobs.removeAll()
        watchdog.cancel()
        waiting?.resume(with: value)
        waiting = nil
        condition.broadcast()
    }
    func fail(_ error: Error) { resolve(.failure(error)) }

    private func consume() {
        while input.isReadyForMoreMediaData {
            condition.lock()
            while jobs.isEmpty && result == nil { condition.wait() }
            guard result == nil else { condition.unlock(); return }
            let job = jobs.removeFirst()
            condition.unlock()
            let t = ProcessInfo.processInfo.systemUptime
            do { try autoreleasepool(invoking: job.append) }
            catch { fail(error); return }
            condition.withLock {
                lastActivity = ProcessInfo.processInfo.systemUptime
                appendTime += lastActivity - t
                outstanding -= 1
                if !draining, let waiting {
                    outstanding += 1
                    self.waiting = nil
                    waiting.resume()
                }
            }
            if job.last {
                input.markAsFinished()
                resolve(.success(()))
                return
            }
        }
    }

    func reserve() async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            condition.withLock {
                if let result { continuation.resume(with: result) }
                else if outstanding < 3 { outstanding += 1; continuation.resume() }
                else { waiting = continuation }
            }
        }
    }

    func submit(last: Bool, _ append: @escaping Append) throws {
        try condition.withLock {
            if let result { return try result.get() }
            jobs.append((append, last))
            condition.signal()
        }
    }

    func submitAudio(_ sample: CMSampleBuffer, last: Bool) throws {
        try submit(last: last) { [input, writer] in
            guard input.append(sample) else { throw writer.error ?? StudioError("音轨写入失败。") }
        }
    }

    func finish() async throws -> Double {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            condition.withLock {
                if let result { continuation.resume(with: result) }
                else { draining = true; waiting = continuation }
            }
        }
        return condition.withLock { appendTime }
    }

    func run<T>(_ produce: () async throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            do { return try await produce() }
            catch { fail(error); throw error }
        } onCancel: { self.fail(CancellationError()) }
    }
}

enum FilmCodec: String, CaseIterable {
    case h264 = "H.264"
    case hevc = "HEVC"
    var type: AVVideoCodecType { self == .hevc ? .hevc : .h264 }
}

struct FilmExportStats {
    var hardware = true
    var metal = false
    var frames = 0
    var surfaces = 0
    var holds = false
    var graphics = FilmRenderMetrics.Counters()
    var rendering = 0.0
    var encoding = 0.0
    var waiting = 0.0
    var mixing = 0.0
    var closing = 0.0
    var elapsed = 0.0
    var peak: Float = 0
    var limited = false
}

struct FilmProgress {
    let phase: String
    let fraction: Double
    var remaining: Double?
}

enum FilmExport {
    private struct EncoderFailure: Error { let underlying: Error }
    private static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    @discardableResult
    static func write(
        _ plan: FilmPlan, store: AssetStore, to destination: URL, hardware: Bool = true,
        useMetal: Bool = true, codec: FilmCodec = .h264, platform: Bool = false, subtitles: FilmSubtitles? = nil,
        progress: @escaping @Sendable (FilmProgress) async -> Void = { _ in }
    ) async throws -> FilmExportStats {
        let started = now()
        guard plan.blockers.isEmpty else { throw StudioError(plan.blockers.joined(separator: "\n")) }
        guard plan.size.short >= 2, plan.size.long <= 4096, plan.size.width * plan.size.height <= 9_000_000 else {
            throw StudioError("输出尺寸不支持，请调整画幅。")
        }
        try Task.checkCancellation()
        await progress(.init(phase: "准备素材", fraction: 0))
        guard plan.fonts == RenderFonts.shared.snapshot else {
            throw StudioError("可用字体已发生变化，请重新检查视频预览。")
        }
        let subtitleData = try subtitles.map { _ in try FilmSubtitles.data(plan) }
        let parent = destination.deletingLastPathComponent()
        if let space = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, space < plan.estimatedBytes * 12 / 10 + 16_777_216
        {
            throw StudioError("导出位置剩余空间不足，请更换目录。")
        }
        var refs = Set(plan.shots.flatMap { $0.page.artwork.visibleRefs })
        refs.formUnion(plan.sounds.map { $0.clip.source.ref })
        refs.formUnion(plan.effects.map { $0.sound.clip.source.ref })
        if let music = plan.music { refs.insert(music.clip.source.ref) }
        for ref in refs {
            try Task.checkCancellation()
            _ = try ResourceKey(store.url(ref), .output)
        }
        let target = parent.appendingPathComponent(".manga-film-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: target) }
        var stats: FilmExportStats
        var metal = useMetal && hardware ? FilmMetal() : nil
        var accelerated = hardware
        var holds = !platform && hardware && useMetal
        while true {
            try Task.checkCancellation()
            do {
                stats = try await encode(plan, store: store, to: target, hardware: accelerated,
                                         metal: metal, codec: platform ? .h264 : codec, platform: platform, holds: holds, progress: progress)
                if stats.holds {
                    let size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard Int64(size) <= plan.estimatedBytes * 11 / 10 + 1_048_576 else {
                        throw FilmHoldEncoder.Unsupported()
                    }
                }
                break
            } catch {
                try Task.checkCancellation()
                if holds, error is FilmHoldEncoder.Unsupported || error is EncoderFailure {
                    holds = false
                    await progress(.init(phase: "改用常规逐帧编码", fraction: 0))
                } else if metal != nil, error is FilmMetal.Unavailable || error is EncoderFailure {
                    holds = false
                    metal = nil
                    await progress(.init(phase: "切换到常规渲染", fraction: 0))
                } else if let failure = error as? EncoderFailure {
                    guard accelerated else { throw failure.underlying }
                    accelerated = false
                    await progress(.init(phase: "硬件编码未能启动，切换软件编码", fraction: 0))
                } else {
                    throw error
                }
                try? FileManager.default.removeItem(at: target)
            }
        }
        try Task.checkCancellation()
        await progress(.init(phase: "检查画面与音轨", fraction: 0.99))
        try await verify(target, plan: plan)
        try Task.checkCancellation()
        guard plan.fonts == RenderFonts.shared.snapshot else {
            throw StudioError("导出期间字体列表已更改，为避免前后画面不同，请核对后重试。")
        }
        func publishMovie() throws {
            guard rename(target.path, destination.path) == 0 else { throw StudioError("无法提交成片，请检查写入权限和可用空间。") }
        }
        if let subtitles, let subtitleData {
            try subtitles.publish(subtitleData, beside: destination, commitMovie: publishMovie)
        } else {
            try publishMovie()
        }
        stats.elapsed = now() - started
        await progress(.init(phase: "成片已就绪", fraction: 1))
        return stats
    }

    private static func verify(_ url: URL, plan: FilmPlan) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let length = FilmClock.seconds(plan.encodedLength)
        let tolerance = 1.0 / Double(FilmClock.fps) + 0.00001
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard let track = videos.first, videos.count == 1, try await track.load(.naturalSize) == plan.size,
            abs(try await track.load(.timeRange).duration.seconds - length) < tolerance,
            audio.count == (plan.hasSound ? 1 : 0)
        else { throw StudioError("成片画幅、时长或音轨不完整。") }
        if let sound = audio.first {
            let span = try await sound.load(.timeRange)
            guard abs(span.start.seconds) < tolerance, abs(span.end.seconds - length) < tolerance else {
                throw StudioError("音轨未覆盖成片，请检查源录音。")
            }
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 128, height: 128)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for frame in [0, plan.frames - 1] {
            try Task.checkCancellation()
            _ = try await generator.image(at: CMTime(value: Int64(frame), timescale: Int32(FilmClock.fps)))
        }
    }

    private static func encode(
        _ plan: FilmPlan, store: AssetStore, to url: URL, hardware: Bool, metal: FilmMetal?, codec: FilmCodec, platform: Bool, holds: Bool,
        progress: @escaping @Sendable (FilmProgress) async -> Void
    ) async throws -> FilmExportStats {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let width = Int(plan.size.width)
        let height = Int(plan.size.height)
        let spec: [String: Any] =
            hardware
            ? [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true]
            : [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false]
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: plan.bitrate, AVVideoExpectedSourceFrameRateKey: FilmClock.fps,
            AVVideoMaxKeyFrameIntervalKey: platform ? 60 : 120, AVVideoAllowFrameReorderingKey: false,
        ]
        if hardware && codec == .hevc {
            compression[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String] = true
            compression[kVTCompressionPropertyKey_RealTime as String] = true
        }
        let settings: [String: Any] = [
            AVVideoCodecKey: codec.type, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoEncoderSpecificationKey: spec,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compression,
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw EncoderFailure(underlying: StudioError("此设备不支持当前编码设置。"))
        }
        let format = metal == nil ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        var attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        if metal == nil {
            attributes[kCVPixelBufferCGBitmapContextCompatibilityKey as String] = true
        } else {
            attributes[kCVPixelBufferMetalCompatibilityKey as String] = true
        }
        let frames = FilmFrames(plan: plan, store: store, preview: false, space: FilmFrames.videoSpace)
        let video: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor?
        let customPool: CVPixelBufferPool?
        let hold: FilmHoldEncoder?
        let seed: (CVPixelBuffer, CMSampleBuffer)?
        if holds, let metal {
            var rawPool: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &rawPool) == kCVReturnSuccess,
                  let rawPool, let first = try await frames.pixelBuffer(at: 0, metal: metal, pool: rawPool)
            else { throw FilmHoldEncoder.Unsupported() }
            let encoder = try FilmHoldEncoder.make(width: width, height: height, bitrate: plan.bitrate,
                codec: codec, pool: rawPool, moving: plan.shots.contains { $0.motion != nil })
            let sample = try encoder.prepare(first, at: 0, changed: true)()
            video = AVAssetWriterInput(mediaType: .video, outputSettings: nil,
                                       sourceFormatHint: CMSampleBufferGetFormatDescription(sample))
            customPool = rawPool
            hold = encoder
            seed = (first, sample)
            adaptor = nil
        } else {
            video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: attributes)
            customPool = nil
            hold = nil
            seed = nil
        }
        video.expectsMediaDataInRealTime = false
        guard writer.canAdd(video) else { throw EncoderFailure(underlying: StudioError("无法创建视频轨道。")) }
        writer.add(video)
        let audio: AVAssetWriterInput?
        if plan.hasSound {
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: FilmClock.rate,
                    AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000,
                ])
            guard writer.canAdd(input) else { throw StudioError("无法创建 AAC 音轨。") }
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audio = input
        } else {
            audio = nil
        }
        guard writer.startWriting() else {
            throw EncoderFailure(underlying: writer.error ?? StudioError("无法启动 MP4 编码器。"))
        }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = customPool ?? adaptor?.pixelBufferPool else { throw EncoderFailure(underlying: StudioError("无法创建帧缓冲池。")) }
        let begin = now()
        let videoLane = WriterLane(writer, video)
        let audioLane = audio.map { WriterLane(writer, $0) }
        let phase = metal != nil ? "Metal 渲染与硬件编码" : (hardware ? "渲染与硬件编码" : "渲染与软件编码")
        let result = try await withThrowingTaskGroup(of: FilmExportStats.self) { group in
            if let audioLane {
                group.addTask {
                    do {
                        return try await audioLane.run {
                            let mixer = FilmMixer(plan, store: store)
                            let audioFormat = try pcmFormat()
                            var result = FilmExportStats()
                            var sample = 0
                            while sample < plan.encodedLength {
                                try await audioLane.reserve()
                                let count = min(4096, plan.encodedLength - sample)
                                let start = now()
                                let block = try autoreleasepool {
                                    try sampleBuffer(mixer.read(at: sample, count: count), at: sample, format: audioFormat)
                                }
                                result.mixing += now() - start
                                sample += count
                                try audioLane.submitAudio(block, last: sample == plan.encodedLength)
                            }
                            _ = try await audioLane.finish()
                            result.peak = mixer.peak
                            result.limited = mixer.limited
                            return result
                        }
                    } catch {
                        videoLane.fail(error)
                        throw error
                    }
                }
            }
            // Keep the encoder, Metal surfaces and adaptor on this task. Only
            // the independent mixer runs in a child task.
            var stats = try await videoLane.run {
                var result = FilmExportStats(hardware: hardware, metal: metal != nil)
                var previous: CGImage?
                var buffer: CVPixelBuffer?
                var lastUpdate = begin - 1
                for index in 0..<plan.frames {
                    let idle = now()
                    try await videoLane.reserve()
                    let start = now()
                    result.waiting += start - idle
                    let time = index * FilmClock.frame
                    let previousCount = result.surfaces
                    if index == 0, let seed {
                        buffer = seed.0
                        result.surfaces += 1
                    } else if let metal {
                        if let rendered = try await frames.pixelBuffer(at: time, metal: metal, pool: pool) {
                            buffer = rendered
                            result.surfaces += 1
                        }
                    } else {
                        let bitmap = try await frames.image(at: time)
                        if bitmap !== previous {
                            buffer = try autoreleasepool { try pixelBuffer(pool, image: bitmap) }
                            previous = bitmap
                            result.surfaces += 1
                        }
                    }
                    result.rendering += now() - start
                    try Task.checkCancellation()
                    guard let ready = buffer else { throw StudioError("缺少首帧") }
                    let pts = CMTime(value: Int64(index), timescale: Int32(FilmClock.fps))
                    let changed = result.surfaces != previousCount
                    let compressed: (() throws -> CMSampleBuffer)?
                    if index == 0, let seed { compressed = { seed.1 } }
                    else { compressed = try hold?.prepare(ready, at: index, changed: changed) }
                    try videoLane.submit(last: index == plan.frames - 1) {
                        let written: Bool
                        if let compressed {
                            written = try video.append(compressed())
                        } else {
                            written = adaptor?.append(ready, withPresentationTime: pts) == true
                        }
                        guard written else {
                            let error = writer.error ?? StudioError("无法写入第 \(index + 1) 帧。")
                            if index < 3 { throw EncoderFailure(underlying: error) }
                            throw error
                        }
                    }
                    if now() - lastUpdate >= 0.12 {
                        lastUpdate = now()
                        let fraction = Double(index + 1) / Double(plan.frames)
                        let eta = fraction > 0.01 ? (lastUpdate - begin) * (1 - fraction) / fraction : nil
                        await progress(.init(phase: phase, fraction: fraction * 0.97, remaining: eta))
                        try Task.checkCancellation()
                    }
                }
                result.encoding = try await videoLane.finish()
                result.holds = hold != nil
                result.frames = plan.frames
                result.graphics = frames.metrics.snapshot
                return result
            }
            let sound = try await group.next() ?? FilmExportStats()
            stats.mixing = sound.mixing
            stats.peak = sound.peak
            stats.limited = sound.limited
            return stats
        }
        var stats = result
        try Task.checkCancellation()
        await progress(.init(phase: "正在封装", fraction: 0.98))
        try Task.checkCancellation()
        let closing = now()
        writer.endSession(atSourceTime: CMTime(value: Int64(plan.encodedLength), timescale: Int32(FilmClock.rate)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? StudioError("成片封装失败。") }
        stats.closing = now() - closing
        return stats
    }

    static func pixelBuffer(_ pool: CVPixelBufferPool, image: CGImage) throws -> CVPixelBuffer {
        var raw: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw) == kCVReturnSuccess, let buffer = raw,
            CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
        else { throw StudioError("帧缓冲内存不足。") }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: FilmFrames.videoSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw StudioError("无法创建视频画布。") }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(origin: .zero, size: image.size))
        return buffer
    }

    static func pcmFormat() throws -> CMAudioFormatDescription {
        var desc: CMAudioFormatDescription?
        var format = FilmAudioReader.format
        guard
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &format, layoutSize: 0, layout: nil,
                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc) == noErr,
            let desc
        else { throw StudioError("无法配置 PCM 音频格式。") }
        return desc
    }

    static func sampleBuffer(_ pcm: [Float], at sample: Int, format: CMAudioFormatDescription) throws
        -> CMSampleBuffer
    {
        var block: CMBlockBuffer?
        let size = pcm.count * 4
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: size,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: size,
                flags: 0, blockBufferOut: &block) == noErr, let block
        else { throw StudioError("音频缓冲分配失败。") }
        let status = pcm.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: size)
        }
        let time = CMTime(value: Int64(sample), timescale: Int32(FilmClock.rate))
        var result: CMSampleBuffer?
        guard status == noErr,
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: block, formatDescription: format, sampleCount: pcm.count / 2, presentationTimeStamp: time,
                packetDescriptions: nil, sampleBufferOut: &result) == noErr, let result
        else { throw StudioError("音轨封装失败。") }
        return result
    }
}
