import AVFoundation
import Foundation
import UniformTypeIdentifiers

struct Prepared {
    let media: Media
    let source: SourceImage
}

enum MediaImport {
    static func load(_ url: URL, into store: AssetStore, imagesOnly: Bool = false, cache: Bool = true) async throws
        -> Prepared
    {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent
        if movieExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .movie) == true {
            guard !imagesOnly else { throw StudioError("此处只支持图片，请使用「添加图层」导入视频。") }
            let ref: AssetRef
            if movieExtensions.contains(ext) {
                ref = try store.put(url)
            } else {
                let transcode = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
                defer { try? FileManager.default.removeItem(at: transcode) }
                try convert(url, to: transcode)
                ref = try store.put(transcode)
            }
            let source = try await playable(ref, store: store)
            guard let info = source.movie else { throw StudioError("视频缺少画面") }
            let m = Media(
                size: source.image.size, name: name, video: ref, trim: [0, info.count - 1], cuts: [], reverse: false,
                speed: 100, muted: false)
            return Prepared(media: m, source: source)
        }
        let image = try Raster.load(url)
        try Task.checkCancellation()
        return try prepare(image, name: name, store: store, cache: cache)
    }
    static func prepare(_ image: CGImage, name: String, store: AssetStore, cache: Bool = true) throws -> Prepared {
        let ref = try store.putPNG(image.encoded())
        let key = try ResourceKey(store.url(ref), .editing)
        let source = SourceImage(image: image, version: key.cacheID)
        if cache { store.decoded.remember(source, key: key) }
        return Prepared(media: Media(size: image.size, name: name, image: ref, adjustments: .init()), source: source)
    }
    static func open(_ doc: Publication, store: AssetStore, pageID: UUID? = nil) async throws -> ResourceSet {
        let provider = PageResourceProvider(store: store)
        try provider.validate(doc)
        guard let first = doc.pages.first else { throw StudioError("未找到可编辑的页面。") }
        let index = doc.pages.firstIndex { $0.id == (pageID ?? first.id) } ?? 0
        return try await provider.resources(for: doc.pages[index], number: index + 1, purpose: .editing)
    }
    // Retain the original container in the project even when playback
    // requires a compatible cached MP4. Only the original goes into .sbe.
    static func playable(_ ref: AssetRef, store: AssetStore, maximum: Int? = nil) async throws -> SourceImage {
        let url = try store.url(ref)
        guard try url.checkResourceIsReachable() else { throw StudioError("项目视频缺失") }
        do { return try await movie(url, maximum: maximum) } catch {
            try Task.checkCancellation()
            let folder = store.directory.deletingLastPathComponent().appendingPathComponent("Transcodes")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let cache = folder.appendingPathComponent(ref.asset + ".mp4")
            if FileManager.default.fileExists(atPath: cache.path), let ready = try? await movie(cache, maximum: maximum)
            {
                return ready
            }
            try atomicOutput(cache) { try convert(url, to: $0) }
            return try await movie(cache, maximum: maximum)
        }
    }
    static func movie(_ url: URL, maximum: Int? = nil) async throws -> SourceImage {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw StudioError("没有可读取的视频轨道")
        }
        let range = try await track.load(.timeRange)
        let duration = range.duration.seconds
        let start = max(0, range.start.seconds)
        let rate = Double(try await track.load(.nominalFrameRate))
        let fps = rate.isFinite && rate > 0 ? min(480, rate) : 30
        guard duration.isFinite, duration > 0, duration * fps < 100_000_000 else { throw StudioError("无效的视频时长") }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        var pixels: CGSize?
        if let maximum {
            generator.maximumSize = CGSize(width: maximum, height: maximum)
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            pixels = CGRect(origin: .zero, size: size).applying(transform).standardized.size
        }
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let image = try await generator.image(at: CMTime(seconds: start, preferredTimescale: 60000)).image
        let meta = MovieInfo(url: url, fps: fps, count: max(1, Int((duration * fps).rounded())), start: start)
        return SourceImage(image: image, movie: meta, pixelSize: pixels)
    }
    // Legacy containers that AVFoundation can't read are converted once, locally.
    static var transcoder: String? {
        let candidates = [
            Bundle.main.url(forAuxiliaryExecutable: "ffmpeg")?.path,
            "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg",
        ].compactMap { $0 }
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }
    static func convert(_ input: URL, to output: URL) throws {
        guard let program = transcoder else {
            throw StudioError("系统不能解码此视频。导入旧格式需要本机 FFmpeg。")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: program)
        p.arguments = [
            "-nostdin", "-loglevel", "error", "-protocol_whitelist", "file,pipe", "-i", input.path,
            "-map", "0:v:0", "-map", "0:a:0?", "-vf", "setpts=PTS-STARTPTS,pad=ceil(iw/2)*2:ceil(ih/2)*2", "-c:v",
            "libx264",
            "-preset", "veryfast", "-pix_fmt", "yuv420p", "-crf", "17", "-c:a", "aac", "-y", output.path,
        ]
        try p.run()
        while p.isRunning {
            if Task.isCancelled {
                p.terminate()
                p.waitUntilExit()
                throw CancellationError()
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw StudioError("无法转换视频 · \(input.lastPathComponent)") }
    }
}

/// Batch page imports never write into the live store until every input has
/// decoded and the combined publication has passed the file-format limits.
final class StagedPages: @unchecked Sendable {
    let root: URL
    let store: AssetStore
    private(set) var pages = [PublicationPage]()
    private(set) var first: SourceImage?

    init(in target: AssetStore) throws {
        root = target.directory.deletingLastPathComponent().appendingPathComponent(".pages-\(UUID())")
        store = try AssetStore(root.appendingPathComponent("assets"))
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func prepare(_ urls: [URL], imagesOnly: Bool, existing: [PublicationPage]) async throws {
        for (i, url) in urls.enumerated() {
            try Task.checkCancellation()
            do {
                let input = try await MediaImport.load(url, into: store, imagesOnly: imagesOnly, cache: false)
                pages.append(PublicationPage(input))
                if i == 0 && input.media.video == nil { first = input.source }
            } catch is CancellationError { throw CancellationError() } catch {
                throw StudioError("第 \(i + 1) 个素材“\(url.lastPathComponent)”导入失败。\n\(error.localizedDescription)")
            }
        }
        try Task.checkCancellation()
        _ = try Publication(pages: existing + pages).encoded()
    }
}
