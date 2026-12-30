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
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".manga-\(UUID())")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let picture = temp.appendingPathComponent("picture.mp4")
        try await frames(renderer, style: style, clips: clips, url: picture, progress: progress)
        try Task.checkCancellation()
        let audio = try await soundtrack(driver, temp: temp)
        await progress(0.97)
        var output = picture
        if let audio {
            output = temp.appendingPathComponent("finished.mp4")
            try await mux(picture, audio, output)
        }
        try Task.checkCancellation()
        guard rename(output.path, destination.path) == 0 else { throw StudioError("无法写入目标文件，请检查权限和磁盘空间。") }
        await progress(1)
    }

    private static func frames(
        _ renderer: Renderer, style: FrameDesign, clips: [Clip], url: URL, progress: @escaping (Double) async -> Void
    ) async throws {
        let plan = clips[0].timeline
        let doc = renderer.doc
        let frame = style.geometry(doc.rect.size)
        let size = style.outputSize(doc.rect.size)
        let w = max(2, Int(size.width))
        let h = max(2, Int(size.height))
        guard max(w, h) <= 8192, w * h <= 36_000_000 else { throw StudioError("视频尺寸过大，请选择较小的导出尺寸。") }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(1_500_000, min(64_000_000, w * h * 7)),
                AVVideoMaxKeyFrameIntervalKey: 60,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
        guard writer.canAdd(input) else { throw StudioError("无法创建 H.264 视频轨道") }
        writer.add(input)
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
        var previous = [UUID: Int]()
        for index in 0..<plan.count {
            try Task.checkCancellation()
            let t = Double(index) / rate
            for clip in clips {
                let source = clip.timeline.frame(at: t)
                if previous[clip.id] == source { continue }
                render.frames[clip.id] = try await clip.decoder.image(source, reverse: clip.timeline.reverse)
                previous[clip.id] = source
            }
            let start = Date()
            while !input.isReadyForMoreMediaData {
                if writer.status != .writing || Date().timeIntervalSince(start) > 30 {
                    throw writer.error ?? StudioError("视频编码超时，请检查导出尺寸。")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            try autoreleasepool {
                var raw: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw) == kCVReturnSuccess, let buffer = raw else {
                    throw StudioError("视频缓存不足")
                }
                CVPixelBufferLockBaseAddress(buffer, [])
                do {
                    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                    guard
                        let ctx = CGContext(
                            data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: Raster.rgb,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                | CGBitmapInfo.byteOrder32Little.rawValue)
                    else {
                        throw StudioError("视频帧绘制失败")
                    }
                    ctx.translateBy(x: 0, y: CGFloat(h))
                    ctx.scaleBy(x: CGFloat(w) / frame.size.width, y: -CGFloat(h) / frame.size.height)
                    ctx.fill(CGRect(origin: .zero, size: frame.size), color: "#000000".ink)
                    ctx.interpolationQuality = .medium
                    style.draw(frame, ctx) {
                        ctx.scaleBy(x: frame.content.width / doc.rect.width, y: frame.content.height / doc.rect.height)
                        ctx.translateBy(x: -doc.rect.minX, y: -doc.rect.minY)
                        render.draw(ctx)
                        if let overlay { ctx.picture(overlay, in: doc.rect) }
                    }
                }
                guard adapter.append(buffer, withPresentationTime: CMTime(seconds: t, preferredTimescale: 60000)) else {
                    throw writer.error ?? StudioError("视频编码失败")
                }
            }
            if index % 4 == 0 || index == plan.count - 1 {
                await progress(Double(index + 1) / Double(plan.count) * 0.9)
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: plan.duration, preferredTimescale: 60000))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? StudioError("视频写入失败") }
    }

    private static func soundtrack(_ clip: Clip, temp: URL) async throws -> URL? {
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
        let output = temp.appendingPathComponent("sound.m4a")
        if clip.timeline.rate != 1 {
            let scaled = CMTime(seconds: clip.timeline.duration, preferredTimescale: 60000)
            audio.scaleTimeRange(.init(start: .zero, duration: pos), toDuration: scaled)
        }
        guard let session = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetAppleM4A) else {
            throw StudioError("无法创建音频导出器")
        }
        session.audioTimePitchAlgorithm = .timeDomain
        try await session.export(to: output, as: .m4a)
        if clip.timeline.reverse {
            let backwards = temp.appendingPathComponent("reversed.m4a")
            try reverseSound(output, to: backwards)
            return backwards
        }
        return output
    }

    // Reverse bounded PCM chunks, keeping the channel order within each frame.
    private static func reverseSound(_ url: URL, to output: URL) throws {
        let source = try AVAudioFile(forReading: url)
        let format = source.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount, AVEncoderBitRateKey: 192000,
        ]
        let dest = try AVAudioFile(forWriting: output, settings: settings)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768) else { throw StudioError("无法分配音频缓存") }
        var end = source.length
        while end > 0 {
            try Task.checkCancellation()
            let n = min(end, 32768)
            end -= n
            source.framePosition = end
            try source.read(into: buf, frameCount: AVAudioFrameCount(n))
            guard let data = buf.floatChannelData else { throw StudioError("音轨不支持倒放") }
            for i in 0..<Int(format.channelCount) {
                let ptr = data[i]
                let length = Int(buf.frameLength)
                for j in 0..<(length / 2) {
                    let v = ptr[j]
                    ptr[j] = ptr[length - 1 - j]
                    ptr[length - 1 - j] = v
                }
            }
            if buf.frameLength > 0 { try dest.write(from: buf) }
        }
    }

    private static func mux(_ movie: URL, _ audio: URL, _ output: URL) async throws {
        let video = AVURLAsset(url: movie)
        let music = AVURLAsset(url: audio)
        let composition = AVMutableComposition()
        let duration = try await video.load(.duration)
        for (asset, kind) in [(video, AVMediaType.video), (music, AVMediaType.audio)] {
            guard let source = try await asset.loadTracks(withMediaType: kind).first,
                let dest = composition.addMutableTrack(
                    withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw StudioError("合并音视频失败") }
            let range = try await source.load(.timeRange)
            try dest.insertTimeRange(
                .init(start: range.start, duration: min(duration, range.duration)), of: source, at: .zero)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw StudioError("无法合并音视频")
        }
        try await export.export(to: output, as: .mp4)
    }
}
