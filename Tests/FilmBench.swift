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

    static func run(_ root: URL) async throws {
        let env = ProcessInfo.processInfo.environment
        let count = Int(env["FILM_PAGES"] ?? "") ?? 12
        let runs = Int(env["FILM_RUNS"] ?? "") ?? 1
        let store = try AssetStore(root.appendingPathComponent("assets"))
        let book = try fixture(count, root, store)
        let digest = SHA256.hash(data: try book.encoded()).map { String(format: "%02x", $0) }.joined()
        print("fixture \(digest), \(count) distinct 4K pages, \(count * 4) lines, \(count * 5)s")
        if env["FILM_PREPARE"] == "1" { return }
        let base = footprint()
        print("thermal \(ProcessInfo.processInfo.thermalState.rawValue), baseline \(base) MiB")
        let now = { ProcessInfo.processInfo.systemUptime }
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
                if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) } else { late += 1 }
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
                plan, store: store, to: target, useMetal: env["FILM_METAL"] != "0"
            ) { p in
                if count >= 120 {
                    print(String(format: "sample,%.3f,%.3f,%.3f", now() - start, p.fraction, footprint() - base))
                }
            }
            let elapsed = now() - start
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
