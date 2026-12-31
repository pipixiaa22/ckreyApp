import AVFoundation
import AudioToolbox
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

enum MovieExport {
    struct Clip {
        let id: UUID
        let timeline: Timeline
        let decoder: MovieDecoder
        let info: MovieInfo
        let muted: Bool
    }

    static func write(
        _ renderer: Renderer, style: FrameDesign, to destination: URL, progress: @escaping (Double) async -> Void
    ) async throws {
        try renderer.sources.requireOriginals(for: renderer.doc)
        let videos = renderer.doc.videos
        let clips: [Clip] = videos.compactMap { element in
            let m = element.media
            guard let info = renderer.sources.movie(m.video) else { return nil }
            return Clip(
                id: element.id, timeline: Timeline(m, info), decoder: MovieDecoder(info, concurrentClips: videos.count),
                info: info, muted: m.muted ?? false)
        }
        guard let driver = clips.first, driver.timeline.count > 0 else { throw StudioError("没有可导出的视频帧。请检查入点和出点。") }
        let output = destination.deletingLastPathComponent().appendingPathComponent(".manga-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        let audio = try await soundtrack(driver)
        let size = style.outputSize(renderer.doc.rect.size)
        let even = Int(size.width).isMultiple(of: 2) && Int(size.height).isMultiple(of: 2)
        do {
            try await frames(renderer, style: style, clips: clips, url: output, sound: audio,
                             metal: even ? FilmMetal() : nil, progress: progress)
        } catch is FilmMetal.Unavailable {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: output)
            try await frames(renderer, style: style, clips: clips, url: output, sound: audio, metal: nil, progress: progress)
        }
        try Task.checkCancellation()
        guard rename(output.path, destination.path) == 0 else { throw StudioError("无法写入目标文件，请检查权限和磁盘空间。") }
        await progress(1)
    }

    private static func frames(
        _ renderer: Renderer, style: FrameDesign, clips: [Clip], url: URL, sound: AVComposition?, metal: FilmMetal?, progress: @escaping (Double) async -> Void
    ) async throws {
        let plan = clips[0].timeline
        let doc = renderer.doc
        let frame = style.geometry(doc.rect.size)
        let size = style.outputSize(doc.rect.size)
        let w = max(2, Int(size.width))
        let h = max(2, Int(size.height))
        guard max(w, h) <= 8192, w * h <= 36_000_000 else { throw StudioError("视频尺寸过大，请选择较小的导出尺寸。") }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(1_500_000, min(64_000_000, w * h * 7)),
                AVVideoMaxKeyFrameIntervalKey: 60,
            ],
        ]
        if metal != nil {
            videoSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: metal == nil ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        guard writer.canAdd(input) else { throw StudioError("无法创建 H.264 视频轨道") }
        writer.add(input)
        let audio = sound.map { _ in
            AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000])
        }
        if let audio {
            guard writer.canAdd(audio) else { throw StudioError("无法添加 AAC 轨道") }
            writer.add(audio)
        }
        guard writer.startWriting() else { throw writer.error ?? StudioError("无法启动视频编码器") }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        guard let pool = adapter.pixelBufferPool else { throw StudioError("无法创建视频缓存") }
        let rate = plan.fps * plan.rate
        // Cache the suffix that does not depend on video frames or redaction samples.
        var render = renderer
        let split =
            (doc.layers.lastIndex { $0.kind == .redaction || ($0.kind == .media && $0.media.video != nil) } ?? -1) + 1
        let staticItems = Array(doc.layers.dropFirst(split))
        var backdrop = doc
        backdrop.layers = Array(doc.layers.prefix(split))
        render = Renderer(doc: backdrop, sources: renderer.sources, scale: size.width / frame.size.width)
        let overlay: CGImage?
        if staticItems.isEmpty {
            overlay = nil
        } else {
            let native = frame.content.size.scaled(size.width / frame.size.width)
            var foreground = renderer
            foreground.scale = native.width / doc.rect.width
            overlay = try Raster.make(native) { ctx in
                ctx.scaleBy(x: CGFloat(ctx.width) / doc.rect.width, y: CGFloat(ctx.height) / doc.rect.height)
                ctx.translateBy(x: -doc.rect.minX, y: -doc.rect.minY)
                for (i, e) in staticItems.enumerated() where e.pose.visible { foreground.drawLayer(e, i + split, ctx) }
            }
        }
        let surface = try metal?.surface(size: CGSize(width: w, height: h))
        let lane = WriterLane(writer, input)
        let initial = render
        try await withThrowingTaskGroup(of: Void.self) { group in
            if let sound, let audio {
                let track = WriterLane(writer, audio)
                group.addTask {
                    try await track.run { try await appendSound(sound, plan, writer, audio, track) }
                }
            }
            group.addTask {
                try await lane.run {
                    var render = initial
                    var previous = [UUID: Int]()
                    var cached: CVPixelBuffer?
                    for index in 0..<plan.count {
                        try await lane.reserve()
                        let t = Double(index) / rate
                        var changed = false
                        for clip in clips {
                            let source = clip.timeline.frame(at: t)
                            if previous[clip.id] == source { continue }
                            render.frames[clip.id] = try await clip.decoder.image(source, reverse: clip.timeline.reverse)
                            previous[clip.id] = source
                            changed = true
                        }
                        if changed || cached == nil {
                            func paint(_ ctx: CGContext) {
                                ctx.saved {
                                    ctx.scaleBy(x: CGFloat(w) / frame.size.width, y: CGFloat(h) / frame.size.height)
                                    ctx.fill(CGRect(origin: .zero, size: frame.size), color: "#000000".ink)
                                    ctx.interpolationQuality = .medium
                                    style.draw(frame, ctx) {
                                        ctx.scaleBy(x: frame.content.width / doc.rect.width, y: frame.content.height / doc.rect.height)
                                        ctx.translateBy(x: -doc.rect.minX, y: -doc.rect.minY)
                                        render.draw(ctx)
                                        if let overlay { ctx.picture(overlay, in: doc.rect) }
                                    }
                                }
                            }
                            if let metal, let surface {
                                autoreleasepool { paint(surface.context) }
                                surface.context.flush()
                                surface.revision += 1
                                cached = try await metal.render(surface, next: nil, amount: 0, black: false, pool: pool)
                            } else {
                                cached = try autoreleasepool {
                                    let image = try Raster.make(CGSize(width: w, height: h), draw: paint)
                                    return try FilmExport.pixelBuffer(pool, image: image)
                                }
                            }
                        }
                        guard let buffer = cached else { throw StudioError("视频缓存不足") }
                        let pts = CMTime(seconds: t, preferredTimescale: 60000)
                        try lane.submit(last: index == plan.count - 1) {
                            guard adapter.append(buffer, withPresentationTime: pts) else {
                                throw writer.error ?? StudioError("视频编码失败")
                            }
                        }
                        if index % 4 == 0 { await progress(Double(index + 1) / Double(plan.count) * 0.95) }
                    }
                    _ = try await lane.finish()
                }
            }
            for try await _ in group {}
        }
        try Task.checkCancellation()
        await progress(0.97)
        writer.endSession(atSourceTime: CMTime(seconds: plan.duration, preferredTimescale: 60000))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? StudioError("视频写入失败") }
    }

    private static func soundtrack(_ clip: Clip) async throws -> AVComposition? {
        guard !clip.muted else { return nil }
        let asset = AVURLAsset(url: clip.info.url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let mix = AVMutableComposition()
        guard let audio = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw StudioError("无法添加声音轨道") }
        let available = try await track.load(.timeRange)
        var pos = CMTime.zero
        for interval in clip.timeline.ranges {
            let start = clip.info.time(interval.lowerBound)
            let span = CMTime(seconds: Double(interval.count) / clip.info.fps, preferredTimescale: 60000)
            let actual = CMTimeRange(start: start, duration: span).intersection(available)
            if !actual.isEmpty && actual.isValid {
                try audio.insertTimeRange(actual, of: track, at: pos + (actual.start - start))
            }
            pos = pos + span
        }
        guard pos.seconds > 0 else { return nil }
        if clip.timeline.rate != 1 {
            let scaled = CMTime(seconds: clip.timeline.duration, preferredTimescale: 60000)
            audio.scaleTimeRange(.init(start: .zero, duration: pos), toDuration: scaled)
        }
        return mix
    }

    // Read the edited composition directly into the AAC input. Reverse
    // playback visits bounded time windows backwards, never the entire file.
    private static func appendSound(_ asset: AVComposition, _ plan: Timeline, _ writer: AVAssetWriter,
                                    _ input: AVAssetWriterInput, _ lane: WriterLane) async throws {
        let format = try FilmExport.pcmFormat()
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let total = max(1, FilmClock.samples(plan.duration))
        var sent = 0
        while sent < total {
            try Task.checkCancellation()
            let length = min(48000 * 8, total - sent)
            let offset = plan.reverse ? total - sent - length : sent
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
            output.audioTimePitchAlgorithm = .timeDomain
            guard reader.canAdd(output) else { throw StudioError("无法读取剪切音轨") }
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(value: Int64(offset), timescale: 48000),
                                          duration: CMTime(value: Int64(length), timescale: 48000))
            guard reader.startReading() else { throw reader.error ?? StudioError("无法开始读取音轨") }
            var block = [Float](repeating: 0, count: length * 2)
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let data = CMSampleBufferGetDataBuffer(sample) else { throw StudioError("缺少音频数据") }
                let at = Int(CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(sample), timescale: 48000,
                                               method: .default).value) - offset
                let count = min(CMBlockBufferGetDataLength(data) / 8, length - at) - max(0, -at)
                if count <= 0 { continue }
                let status = block.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(data, atOffset: max(0, -at) * 8, dataLength: count * 8,
                                               destination: $0.baseAddress!.advanced(by: max(0, at) * 8))
                }
                guard status == noErr else { throw StudioError("无法解码声音") }
            }
            guard reader.status == .completed else { throw reader.error ?? StudioError("读入声音失败") }
            if plan.reverse {
                for i in 0..<(length / 2) {
                    let j = length - 1 - i
                    block.swapAt(i * 2, j * 2)
                    block.swapAt(i * 2 + 1, j * 2 + 1)
                }
            }
            for i in stride(from: 0, to: length, by: 4096) {
                try await lane.reserve()
                let n = min(4096, length - i)
                let sample = try FilmExport.sampleBuffer(Array(block[i * 2..<(i + n) * 2]), at: sent, format: format)
                sent += n
                try lane.submit(last: sent == total) {
                    guard input.append(sample) else { throw writer.error ?? StudioError("写入音轨失败") }
                }
            }
        }
        _ = try await lane.finish()
    }
}
