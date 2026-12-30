import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

struct FilmExportStats {
    var hardware = true
    var metal = false
    var frames = 0
    var surfaces = 0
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
        useMetal: Bool = true,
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
        let parent = destination.deletingLastPathComponent()
        if let space = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, space < plan.estimatedBytes * 12 / 10 + 16_777_216
        {
            throw StudioError("导出位置剩余空间不足，请更换目录。")
        }
        var refs = Set(plan.shots.flatMap { $0.page.artwork.visibleRefs })
        refs.formUnion(plan.sounds.map { $0.clip.source.ref })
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
        while true {
            try Task.checkCancellation()
            do {
                stats = try await encode(plan, store: store, to: target, hardware: accelerated,
                                         metal: metal, progress: progress)
                break
            } catch {
                try Task.checkCancellation()
                if metal != nil, error is FilmMetal.Unavailable || error is EncoderFailure {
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
        guard rename(target.path, destination.path) == 0 else { throw StudioError("无法提交成片，请检查写入权限和可用空间。") }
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
        _ plan: FilmPlan, store: AssetStore, to url: URL, hardware: Bool, metal: FilmMetal?,
        progress: @escaping @Sendable (FilmProgress) async -> Void
    ) async throws -> FilmExportStats {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let width = Int(plan.size.width)
        let height = Int(plan.size.height)
        let spec: [String: Any] =
            hardware
            ? [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true]
            : [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false]
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoEncoderSpecificationKey: spec,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: plan.bitrate, AVVideoExpectedSourceFrameRateKey: FilmClock.fps,
                AVVideoMaxKeyFrameIntervalKey: 60, AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw EncoderFailure(underlying: StudioError("此设备不支持当前编码设置。"))
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = false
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
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video, sourcePixelBufferAttributes: attributes)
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
        guard let pool = adaptor.pixelBufferPool else { throw EncoderFailure(underlying: StudioError("无法创建帧缓冲池。")) }
        let frames = FilmFrames(plan: plan, store: store, preview: false, space: FilmFrames.videoSpace)
        let mixer = FilmMixer(plan, store: store)
        let audioFormat = try pcmFormat()
        var stats = FilmExportStats(hardware: hardware, metal: metal != nil)
        var previous: CGImage?
        var buffer: CVPixelBuffer?
        var index = 0
        var sample = audio == nil ? plan.encodedLength : 0
        let begin = now()
        var lastActivity = begin
        var lastUpdate = begin - 1
        // One producer per media stream on a common bounded pump. Service
        // whichever track can accept input; don't deadlock waiting for the
        // video encoder while the muxer is waiting for more audio.
        while index < plan.frames || sample < plan.encodedLength {
            try Task.checkCancellation()
            var didWork = false
            if let audio, sample < plan.encodedLength, audio.isReadyForMoreMediaData,
                sample <= index * FilmClock.frame + FilmClock.rate || !video.isReadyForMoreMediaData
            {
                let count = min(4096, plan.encodedLength - sample)
                let start = now()
                try autoreleasepool {
                    let pcm = try mixer.read(at: sample, count: count)
                    let block = try sampleBuffer(pcm, at: sample, format: audioFormat)
                    guard audio.append(block) else { throw writer.error ?? StudioError("音轨写入失败。") }
                }
                stats.mixing += now() - start
                sample += count
                if sample == plan.encodedLength { audio.markAsFinished() }
                didWork = true
            }
            if index < plan.frames, video.isReadyForMoreMediaData {
                let start = now()
                let time = index * FilmClock.frame
                if let metal {
                    if let rendered = try await frames.pixelBuffer(at: time, metal: metal, pool: pool) {
                        buffer = rendered
                        stats.surfaces += 1
                    }
                } else {
                    let bitmap = try await frames.image(at: time)
                    if bitmap !== previous {
                        buffer = try autoreleasepool { try pixelBuffer(pool, image: bitmap) }
                        previous = bitmap
                        stats.surfaces += 1
                    }
                }
                let drawn = now()
                stats.rendering += drawn - start
                try autoreleasepool {
                    let pts = CMTime(value: Int64(index), timescale: Int32(FilmClock.fps))
                    guard let buffer, adaptor.append(buffer, withPresentationTime: pts) else {
                        let error = writer.error ?? StudioError("无法写入第 \(index + 1) 帧。")
                        if index < 3 { throw EncoderFailure(underlying: error) }
                        throw error
                    }
                }
                stats.encoding += now() - drawn
                index += 1
                if index == plan.frames { video.markAsFinished() }
                didWork = true
            }
            if didWork {
                lastActivity = now()
                if lastActivity - lastUpdate >= 0.12 {
                    lastUpdate = lastActivity
                    let fraction = min(Double(index) / Double(plan.frames), Double(sample) / Double(plan.encodedLength))
                    let eta = fraction > 0.01 ? (lastUpdate - begin) * (1 - fraction) / fraction : nil
                    let phase = metal != nil ? "Metal 渲染与硬件编码" : (hardware ? "渲染与硬件编码" : "渲染与软件编码")
                    await progress(.init(phase: phase, fraction: fraction * 0.97, remaining: eta))
                }
            } else {
                guard writer.status == .writing, now() - lastActivity < 30 else {
                    let error = writer.error ?? StudioError("写入超时，请检查磁盘与编码设置。")
                    if index < 3 { throw EncoderFailure(underlying: error) }
                    throw error
                }
                let idle = now()
                try await Task.sleep(for: .microseconds(800))
                stats.waiting += now() - idle
            }
        }
        try Task.checkCancellation()
        await progress(.init(phase: "正在封装", fraction: 0.98))
        try Task.checkCancellation()
        let closing = now()
        writer.endSession(atSourceTime: CMTime(value: Int64(plan.encodedLength), timescale: Int32(FilmClock.rate)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? StudioError("成片封装失败。") }
        stats.closing = now() - closing
        stats.frames = index
        stats.graphics = frames.metrics.snapshot
        stats.peak = mixer.peak
        stats.limited = mixer.limited
        return stats
    }

    private static func pixelBuffer(_ pool: CVPixelBufferPool, image: CGImage) throws -> CVPixelBuffer {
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

    private static func pcmFormat() throws -> CMAudioFormatDescription {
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

    private static func sampleBuffer(_ pcm: [Float], at sample: Int, format: CMAudioFormatDescription) throws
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
