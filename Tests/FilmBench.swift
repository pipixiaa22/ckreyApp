import AVFoundation
import CryptoKit
import Darwin
import Foundation

enum FilmBench {
    final class Sampler: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0.0
        private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        init() {
            timer.schedule(deadline: .now(), repeating: .milliseconds(25), leeway: .milliseconds(5))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let current = FilmBench.footprint()
                self.lock.withLock { self.value = max(self.value, current) }
            }
            timer.resume()
        }
        var peak: Double { lock.withLock { value } }
        deinit { timer.cancel() }
    }
    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
    private static func fixture(_ count: Int, _ root: URL, _ store: AssetStore) throws -> Publication {
        let url = root.appendingPathComponent("fixture-v4-\(count).json")
        if FileManager.default.fileExists(atPath: url.path) { return try Publication.decode(Data(contentsOf: url)) }
        let pulse = root.appendingPathComponent("cue.wav")
        let bed = root.appendingPathComponent("base.wav")
        try FilmFixture.pulse(pulse, seconds: 0.55)
        try FilmFixture.pulse(bed, seconds: 4.0, bed: true)
        let source = try FilmAudio.ingest(pulse, into: store)
        var pages = [PublicationPage]()
        for n in 0..<count {
            let page = try autoreleasepool {
                try FilmFixture.page(number: n, words: ["等一下。", "怎么了？", "你听。", "是海浪。"], store: store, fourK: true)
            }
            pages.append(page)
        }
        var book = Publication(pages: pages)
        var draft = FilmDraft(pages: book.pages)
        draft.scenes[count - 1].tail += 14400
        for i in draft.scenes.indices {
            for j in draft.scenes[i].cues.indices {
                var cue = draft.scenes[i].cues[j]
                cue.adopt(FilmTake(clips: [FilmClip(source)], transcript: cue.text))
                cue.anchors = [FilmMark(offset: 0, sample: 0), FilmMark(offset: 1, sample: 12000)]
                draft.scenes[i].cues[j] = cue
            }
        }
        draft.music = FilmMusic(clip: FilmClip(try FilmAudio.ingest(bed, into: store)), loop: true)
        book.film = draft
        try book.encoded().write(to: url, options: .atomic)
        return book
    }

    /// Decode a complete CFR movie and compare all three video-range planes
    /// to the same uncompressed Metal compositor. No full-length raw file.
    static func quality(_ url: URL, plan: FilmPlan, store: AssetStore) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first, let metal = FilmMetal() else {
            throw StudioError("PSNR 对照缺少视频或 Metal 设备")
        }
        let reader = try AVAssetReader(asset: asset)
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: format])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? StudioError("解码失败") }
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferWidthKey as String: Int(plan.size.width), kCVPixelBufferHeightKey as String: Int(plan.size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        var pool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool) == noErr, let pool else {
            throw StudioError("无法分配对照帧")
        }
        let frames = FilmFrames(plan: plan, store: store, preview: false, space: FilmFrames.videoSpace)
        var previous: CVPixelBuffer?
        var sum = 0.0, count = 0.0
        for i in 0..<plan.frames {
            if let buffer = try await frames.pixelBuffer(at: i * FilmClock.frame, metal: metal, pool: pool) {
                previous = buffer
            }
            try autoreleasepool {
                guard let previous, let sample = output.copyNextSampleBuffer(),
                      let decoded = CMSampleBufferGetImageBuffer(sample),
                      CVPixelBufferGetWidth(decoded) == Int(plan.size.width),
                      CVPixelBufferGetHeight(decoded) == Int(plan.size.height),
                      abs(sample.presentationTimeStamp.seconds - Double(i) / 30) < 0.0001 else {
                    throw StudioError("画面尺寸或时间戳异常 \(i)")
                }
                CVPixelBufferLockBaseAddress(previous, .readOnly)
                CVPixelBufferLockBaseAddress(decoded, .readOnly)
                defer {
                    CVPixelBufferUnlockBaseAddress(decoded, .readOnly)
                    CVPixelBufferUnlockBaseAddress(previous, .readOnly)
                }
                for plane in 0..<2 {
                    let width = Int(plan.size.width), rows = CVPixelBufferGetHeightOfPlane(previous, plane)
                    guard let a = CVPixelBufferGetBaseAddressOfPlane(previous, plane)?.assumingMemoryBound(to: UInt8.self),
                          let b = CVPixelBufferGetBaseAddressOfPlane(decoded, plane)?.assumingMemoryBound(to: UInt8.self)
                    else { throw StudioError("缺少视频通道") }
                    let sa = CVPixelBufferGetBytesPerRowOfPlane(previous, plane)
                    let sb = CVPixelBufferGetBytesPerRowOfPlane(decoded, plane)
                    var error: UInt64 = 0
                    for y in 0..<rows {
                        let p = a + y * sa, q = b + y * sb
                        for x in 0..<width {
                            let delta = Int(p[x]) &- Int(q[x])
                            error &+= UInt64(truncatingIfNeeded: delta &* delta)
                        }
                    }
                    sum += Double(error)
                    count += Double(rows * width)
                }
            }
        }
        try check(output.copyNextSampleBuffer() == nil && reader.status == .completed)
        print("PSNR \(url.lastPathComponent) \(plan.frames) frames \(10 * log10(255 * 255 * count / sum)) dB")
    }

    static func run(_ root: URL) async throws {
        let env = ProcessInfo.processInfo.environment
        let count = Int(env["FILM_PAGES"] ?? "") ?? 12
        let runs = Int(env["FILM_RUNS"] ?? "") ?? 1
        let store = try AssetStore(root.appendingPathComponent("assets"))
        let baseBook = try fixture(count, root, store)
        let book = env["FILM_MOTION"] == "1"
            ? try MotionFixture.animate(baseBook, store: store, root: root) : baseBook
        let digest = SHA256.hash(data: try book.encoded()).map { String(format: "%02x", $0) }.joined()
        print("fixture \(digest), \(count) distinct 4K pages, \(count * 4) lines, \(count * 5)s")
        if env["FILM_PREPARE"] == "1" { return }
        if let path = env["FILM_QUALITY"] {
            let plan = try FilmPlan(book: book, draft: book.film!, store: store, edge: Int(env["FILM_EDGE"] ?? "") ?? 3840)
            try await quality(URL(fileURLWithPath: path), plan: plan, store: store)
            return
        }
        let base = footprint()
        print("thermal \(ProcessInfo.processInfo.thermalState.rawValue), baseline \(base) MiB")
        let now = { ProcessInfo.processInfo.systemUptime }
        if env["FILM_CANCEL"] == "1" {
            let plan = try FilmPlan(book: book, draft: book.film!, store: store, edge: 3840)
            let scratch = root.appendingPathComponent("cancel-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let url = scratch.appendingPathComponent("test.mp4")
            let task = Task { try await FilmExport.write(plan, store: store, to: url) }
            try await Task.sleep(for: .milliseconds(900))
            let t = now()
            task.cancel()
            do {
                _ = try await task.value
                throw StudioError("取消未阻止提交")
            } catch is CancellationError {}
            let elapsed = (now() - t) * 1000
            print("cancel ms", elapsed)
            try check(elapsed <= 200 && (try FileManager.default.contentsOfDirectory(atPath: scratch.path)).isEmpty)
            return
        }
        if env["FILM_PREVIEW"] == "1" {
            let plan = try FilmPlan(book: book, draft: book.film!, store: store, edge: 1280)
            let frames = FilmFrames(plan: plan, store: store, preview: true, space: FilmFrames.videoSpace)
            let audio = FilmMixer(plan, store: store)
            var latency = [Double]()
            for index in 0...100 {
                let time = now()
                let point = ((index * 19001) % plan.frames) * FilmClock.frame
                _ = try await frames.image(at: point)
                _ = try audio.read(at: point, count: 1600)
                if index > 0 { latency.append((now() - time) * 1000) }
            }
            latency.sort()
            print("preview seeks 100 p50 \(latency[49]) ms p95 \(latency[94]) ms max \(latency[99]) ms")
            var late = 0
            let start = now()
            for index in 0..<plan.frames {
                let time = index * FilmClock.frame
                _ = try await frames.image(at: time)
                _ = try audio.read(at: time, count: FilmClock.frame)
                let remaining = start + Double(index + 1) / 30 - now()
                if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
                else {
                    if late < 12 { print("preview late frame", index, "ms", -remaining * 1000) }
                    late += 1
                }
            }
            print("preview missed deadlines \(late) / \(plan.frames)")
            return
        }
        for n in 0..<runs {
            let memory = Sampler()
            let start = now()
            let plan = try FilmPlan(
                book: book, draft: book.film!, store: store, edge: Int(env["FILM_EDGE"] ?? "") ?? 1920)
            try check(plan.duration == 240000 * count)
            let target = root.appendingPathComponent("bench-\(count).mp4")
            let stats = try await FilmExport.write(
                plan, store: store, to: target, useMetal: env["FILM_METAL"] != "0",
                codec: env["FILM_HEVC"] == "1" ? .hevc : .h264
            ) { p in
                if count >= 120 {
                    print(String(format: "sample,%.3f,%.3f,%.3f", now() - start, p.fraction, footprint() - base))
                }
            }
            let elapsed = now() - start
            print("codec", env["FILM_HEVC"] == "1" ? "HEVC" : "H264", "CFR hold optimization", stats.holds)
            print("compositor," + (stats.metal ? "metal" : "quartz"))
            if env["FILM_METAL"] == "1" { try check(stats.metal, "Metal 渲染未启用") }
            print(String(format: "memory,%.3f,%.3f,%.3f", base, memory.peak, memory.peak - base))
            print(
                String(
                    format: "graphics,%.3f,%.3f,%.3f,thermal,%d", stats.graphics.sources, stats.graphics.setup,
                    stats.graphics.composition, ProcessInfo.processInfo.thermalState.rawValue))
            print(
                String(
                    format: "run,%d,%.3f,%d,%d,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%@",
                    n + 1, elapsed, stats.frames, stats.surfaces, stats.rendering, stats.encoding, stats.waiting,
                    stats.mixing,
                    stats.closing, base, footprint() - base, stats.hardware ? "hardware" : "software"))
            fflush(stdout)
        }
    }
}

extension FilmBench {
    /// Stable per-frame oracles across two checkouts. Do not include padding
    /// at the ends of surface rows or encoder container creation timestamps.
    static func compatibility(_ folder: URL) async throws {
        let store = try AssetStore(folder.appendingPathComponent("assets"))
        let sample = URL(fileURLWithPath: "Examples/望潮岬 · 视频工作台.sbe")
        let original = try Portable.read(sample, into: store).publication
        guard let draft = original.film else { throw StudioError("样稿没有 v4 剪辑") }
        try original.encoded().write(to: folder.appendingPathComponent("v4.json"))
        func digest(_ hash: SHA256.Digest) -> String { hash.map { String(format: "%02x", $0) }.joined() }
        func hashPlane(_ buffer: CVPixelBuffer) throws -> String {
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
                throw StudioError("无法读取帧平面")
            }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            var hash = SHA256()
            for i in 0..<2 {
                guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, i) else { throw StudioError("缺失帧平面") }
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, i)
                for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, i) {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base.advanced(by: y * stride),
                                                                      count: CVPixelBufferGetWidth(buffer)))
                }
            }
            return digest(hash.finalize())
        }
        var log = [String]()
        for preview in [true, false] {
            let plan = try FilmPlan(book: original, draft: draft, store: store, edge: preview ? 1280 : 1920)
            let frames = FilmFrames(plan: plan, store: store, preview: preview, space: FilmFrames.videoSpace)
            for i in 0..<plan.frames {
                let image = try await frames.image(at: i * FilmClock.frame)
                let value = try autoreleasepool {
                    guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else {
                        throw StudioError("缺少预览数据")
                    }
                    var hash = SHA256()
                    for row in 0..<image.height {
                        hash.update(bufferPointer: UnsafeRawBufferPointer(start: ptr + row * image.bytesPerRow,
                                                                          count: image.width * 4))
                    }
                    return digest(hash.finalize())
                }
                log.append("\(preview ? "preview" : "export") \(i) \(value)")
            }
            if preview { continue }
            let mix = FilmMixer(plan, store: store)
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: Int(plan.size.width), kCVPixelBufferHeightKey as String: Int(plan.size.height),
                kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
            var raw: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &raw) == kCVReturnSuccess,
                  let pool = raw, let metal = FilmMetal() else { throw StudioError("无法创建 Metal 对照") }
            let gpu = FilmFrames(plan: plan, store: store, preview: false, space: FilmFrames.videoSpace)
            var previous: CVPixelBuffer?
            for i in 0..<plan.frames {
                let time = i * FilmClock.frame
                let value = try await gpu.pixelBuffer(at: time, metal: metal, pool: pool)
                previous = value ?? previous
                guard let previous else { throw StudioError("缺少第一帧") }
                log.append("metal \(i) \(try hashPlane(previous))")
                let samples = try mix.read(at: time, count: FilmClock.frame)
                let hash = samples.withUnsafeBytes { SHA256.hash(data: Data($0)) }
                log.append("pcm \(i) \(digest(hash))")
            }
            let url = folder.appendingPathComponent("legacy.mp4")
            try await FilmExport.write(plan, store: store, to: url)
            let asset = AVURLAsset(url: url)
            let reader = try AVAssetReader(asset: asset)
            let video = try await asset.loadTracks(withMediaType: .video)[0]
            let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            reader.add(output)
            guard reader.startReading() else { throw StudioError("无法读取旧样稿成片") }
            for i in 0..<plan.frames {
                try autoreleasepool {
                    guard let sample = output.copyNextSampleBuffer(), let buffer = sample.imageBuffer,
                          abs(sample.presentationTimeStamp.seconds - Double(i) / 30) < 0.0001 else {
                        throw StudioError("旧样稿成片帧序不符")
                    }
                    log.append("decoded \(i) \(try hashPlane(buffer))")
                }
            }
            try check(output.copyNextSampleBuffer() == nil && reader.status == .completed)
            print("v4 sample", plan.frames, "frames", plan.duration, "samples")
        }
        try Data(log.joined(separator: "\n").utf8).write(to: folder.appendingPathComponent("frames.txt"))
    }
}
