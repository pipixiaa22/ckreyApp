import AVFoundation
import Foundation
import VideoToolbox

// A decoder belongs to one clip. Sequential preview/export reuses decompression
// state. Reverse playback decodes bounded windows in display order and consumes
// them backwards. Rotated and irregular samples use the system image generator.
actor MovieDecoder {
    private let info: MovieInfo
    private let asset: AVURLAsset
    private let generator: AVAssetImageGenerator
    private lazy var relaxed: AVAssetImageGenerator = {
        let g = info.generator()
        g.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 60000)
        g.requestedTimeToleranceAfter = g.requestedTimeToleranceBefore
        return g
    }()
    private var track: AVAssetTrack?
    private var reader: AVAssetReader?
    private var stream: AVAssetReaderTrackOutput?
    private var next = -1
    private var cached: [Int: CGImage] = [:]
    private var sequential = true
    private var blockSize = 1
    private let limit: Int
    init(_ info: MovieInfo, concurrentClips: Int) {
        self.info = info
        asset = AVURLAsset(url: info.url)
        generator = info.generator()
        limit = 96 * 1024 * 1024 / max(1, concurrentClips)
    }

    func image(_ n: Int, reverse: Bool) async throws -> CGImage {
        try Task.checkCancellation()
        if let hit = cached.removeValue(forKey: n) { return hit }
        if sequential {
            do {
                if track == nil, let video = try await asset.loadTracks(withMediaType: .video).first {
                    let (size, transform) = try await video.load(.naturalSize, .preferredTransform)
                    blockSize = (limit / max(1, Int(size.width * size.height * 4))).bounded(1, 32)
                    if !transform.isIdentity { sequential = false }
                    track = video
                }
                if sequential, let track {
                    let first = reverse ? max(0, n - blockSize + 1) : n
                    if first < next || next < 0 || first - next > 15 {
                        try restart(track, at: first)
                    }
                    cached.removeAll(keepingCapacity: true)
                    while next <= n {
                        try Task.checkCancellation()
                        let (index, bitmap) = try readFrame()
                        next = index + 1
                        if n == index { return bitmap }
                        if index > n { break }
                        if reverse && index >= first { cached[index] = bitmap }
                    }
                }
            } catch is CancellationError { throw CancellationError() } catch { sequential = false }
            if !sequential {
                reader?.cancelReading()
                reader = nil
                stream = nil
                cached.removeAll()
            }
        }
        let at = info.sampleTime(n)
        // A later seek may enter this actor while the previous request is
        // suspended. Never change another request's tolerance across an await.
        do { return try await generated(at, wide: false) } catch {
            try Task.checkCancellation()
            return try await generated(at, wide: true)
        }
    }
    private func generated(_ at: CMTime, wide: Bool) async throws -> CGImage {
        try await withCheckedThrowingContinuation { reply in
            (wide ? relaxed : generator).generateCGImageAsynchronously(for: at) { image, _, error in
                if let image { reply.resume(returning: image) }
                else { reply.resume(throwing: error ?? StudioError("无法读取指定视频帧")) }
            }
        }
    }
    private func restart(_ track: AVAssetTrack, at first: Int) throws {
        reader?.cancelReading()
        let r = try AVAssetReader(asset: asset)
        let config: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: config)
        output.alwaysCopiesSampleData = false
        guard r.canAdd(output) else { throw StudioError("解码器不支持此视频轨道") }
        r.add(output)
        if first > 0 {
            // Seek slightly before the requested display time to include a
            // sample whose PTS lies on the other side of a rounding boundary.
            let start = info.time(first) - CMTime(seconds: 0.25 / info.fps, preferredTimescale: 60000)
            r.timeRange = CMTimeRange(start: start, duration: .positiveInfinity)
        }
        guard r.startReading() else { throw r.error ?? StudioError("无法启动视频读取") }
        reader = r
        stream = output
        next = first
    }
    private func readFrame() throws -> (Int, CGImage) {
        guard let sample = stream?.copyNextSampleBuffer(), let buffer = sample.imageBuffer else {
            throw StudioError("缺少视频帧")
        }
        let fractional = (sample.presentationTimeStamp.seconds - info.start) * info.fps
        guard fractional.isFinite, abs(fractional - fractional.rounded()) < 0.15, abs(fractional) < 100_000_000 else {
            throw StudioError("使用可变帧率解码")
        }
        var frame: CGImage?
        let status = VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &frame)
        guard status == noErr, let frame else { throw StudioError("系统无法转换视频帧") }
        return (Int(fractional.rounded()), frame)
    }
}
