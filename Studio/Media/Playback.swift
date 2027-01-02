import AVFoundation
import AppKit
import CoreImage

// Keep cut ranges as intervals, rather than allocating an array per frame.
struct Timeline {
    let ranges: [Range<Int>]
    let reverse: Bool
    let rate: Double
    let fps: Double
    let count: Int
    var duration: Double { Double(count) / (fps * rate) }
    init(_ media: Media, _ info: MovieInfo) {
        let total = max(1, info.count)
        let trim = media.trim ?? [0, total - 1]
        let low = trim[0].bounded(0, total - 1)
        let high = trim[1].bounded(low, total - 1)
        var intervals = [Range<Int>]()
        var next = low
        for cut in (media.cuts ?? []).sorted(by: { $0[0] < $1[0] }) {
            if cut[0] <= low && cut[1] >= high { continue }
            if cut[0] > high { break }
            if cut[0] > next { intervals.append(next..<cut[0]) }
            next = max(next, cut[1] + 1)
        }
        if next <= high { intervals.append(next..<(high + 1)) }
        ranges = intervals
        count = intervals.reduce(0) { $0 + $1.count }
        reverse = media.reverse ?? false
        rate = Double(media.speed ?? 100) / 100
        fps = info.fps
    }
    func frame(at seconds: Double) -> Int {
        let index = Int(max(0, seconds) * fps * rate + 0.000001).bounded(0, max(0, count - 1))
        return source(index)
    }
    func source(_ index: Int) -> Int {
        var offset = reverse ? count - 1 - index : index
        for range in ranges {
            if offset < range.count { return max(range.lowerBound, range.lowerBound + offset) }
            offset -= range.count
        }
        return ranges.last?.last ?? 0
    }
    func position(_ frame: Int) -> Double {
        var offset = 0
        for range in ranges {
            if range.contains(frame) {
                offset += frame - range.lowerBound
                return Double(reverse ? count - 1 - offset : offset) / (fps * rate)
            }
            offset += range.count
        }
        return 0
    }
}
extension MovieInfo {
    func time(_ i: Int) -> CMTime {
        let ticks = ((start + Double(i.bounded(0, max(0, count - 1))) / fps) * 60000).rounded()
        return CMTime(value: Int64(ticks), timescale: 60000)
    }
    // Sample within the frame. Truncating an exact boundary can seek one
    // tick before the intended sample, even for a constant 24 fps stream.
    func sampleTime(_ i: Int) -> CMTime {
        time(i) + CMTime(seconds: 0.25 / fps, preferredTimescale: 60000)
    }
    func generator() -> AVAssetImageGenerator {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = CMTime(seconds: 0.5 / fps, preferredTimescale: 60000)
        g.requestedTimeToleranceAfter = g.requestedTimeToleranceBefore
        return g
    }
}

@MainActor final class PreviewPlayer: ObservableObject {
    @Published var frame = 0
    @Published var playing = false
    private(set) var frames: [UUID: CGImage] = [:]
    private weak var owner: Studio?
    private var decoders: [UUID: MovieDecoder] = [:]
    private var audio: AVPlayer?
    private var timer: Timer?
    private var started: TimeInterval = 0
    private var pending: Task<Void, Never>?
    private var queued: (Double, Int?)?
    private var token = UUID()
    private var currentID: UUID?
    private var lastSource = -1
    private var plans: [(UUID, Timeline, MovieInfo)] = []
    var active: Element? { owner?.doc.videos.first { $0.id == currentID } }
    var info: MovieInfo? { owner?.sources.movie(active?.media.video) }
    var media: Media? { active?.media }
    var timeline: Timeline? {
        guard let info, let media else { return nil }
        return Timeline(media, info)
    }
    func reload(_ studio: Studio, reset: Bool = false) {
        stop(clear: true)
        owner = studio
        let videos = studio.doc.videos
        let item = videos.first(where: { $0.id == studio.playingID }) ?? videos.first
        let changed = item?.id != currentID
        currentID = item?.id
        if studio.playingID != currentID { studio.playingID = currentID }
        plans = videos.compactMap { e in
            guard let meta = studio.sources.movie(e.media.video) else { return nil }
            decoders[e.id] = MovieDecoder(meta, concurrentClips: videos.count)
            return (e.id, Timeline(e.media, meta), meta)
        }
        guard let timeline, let info else {
            frame = 0
            return
        }
        if changed || reset { frame = timeline.source(0) }
        frame = frame.bounded(0, info.count - 1)
        seek(frame)
    }
    func stop(clear: Bool = false) {
        timer?.invalidate()
        timer = nil
        audio?.pause()
        audio = nil
        if playing { playing = false }
        if clear {
            token = UUID()
            pending?.cancel()
            pending = nil
            queued = nil
            decoders = [:]
            frames = [:]
            plans = []
            owner?.canvas?.updateFrame()
        }
    }
    func toggle() {
        if playing {
            stop()
            return
        }
        guard let t = timeline, let info, t.count > 0 else { return }
        var offset = t.position(frame)
        if offset >= t.duration - 0.5 / (t.rate * t.fps) || frame == t.source(t.count - 1) { offset = 0 }
        started = CACurrentMediaTime() - offset
        playing = true
        lastSource = -1
        if media?.muted != true {
            let a = AVPlayer(url: info.url)
            a.automaticallyWaitsToMinimizeStalling = false
            audio = a
        }
        tick()
        let timer = Timer(timeInterval: 1 / min(60, max(8, t.fps * t.rate)), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func tick() {
        guard let t = timeline, let info, playing else { return }
        let seconds = CACurrentMediaTime() - started
        let index = t.frame(at: seconds)
        if seconds >= t.duration {
            stop()
            seek(t.source(t.count - 1))
            return
        }
        if lastSource == index { return }
        if lastSource == -1 || abs(index - lastSource) > 2 {
            audio?.seek(to: info.time(index), toleranceBefore: .zero, toleranceAfter: .zero)
            audio?.rate = Float(t.rate) * (t.reverse ? -1 : 1)
        }
        frame = index
        lastSource = index
        request(seconds, nil)
    }
    func seek(_ frame: Int) {
        guard let t = timeline, let info else { return }
        self.frame = frame.bounded(0, info.count - 1)
        let at = t.position(self.frame)
        if playing {
            started = CACurrentMediaTime() - at
            lastSource = -1
        }
        request(at, self.frame)
    }
    private func request(_ seconds: Double, _ exact: Int?) {
        if pending != nil {
            queued = (seconds, exact)
            return
        }
        let id = token
        pending = Task { [weak self] in
            guard let self else { return }
            var next = self.frames
            for (key, plan, _) in self.plans {
                guard id == self.token, let g = self.decoders[key] else { return }
                let frame = (self.currentID == key ? exact : nil) ?? plan.frame(at: seconds)
                do {
                    next[key] = try await g.image(frame, reverse: plan.reverse)
                } catch {
                    if !Task.isCancelled && !self.playing { self.owner?.status = "此帧暂时无法解码" }
                }
            }
            guard id == self.token else { return }
            self.frames = next
            self.owner?.canvas?.updateFrame()
            self.pending = nil
            if let q = self.queued {
                self.queued = nil
                self.request(q.0, q.1)
            }
        }
    }
    func modify(_ action: String, reset: Bool = false, _ body: (inout Media, MovieInfo) -> Void) {
        guard let owner, var e = active, let info else { return }
        body(&e.media, info)
        owner.change(action, merge: action) { $0.replace(e) }
        reload(owner, reset: reset)
    }
    func mark(_ start: Bool, at value: Int? = nil) {
        let index = value ?? frame
        modify(start ? "设置入点" : "设置出点") { media, meta in
            var trim = media.trim ?? [0, meta.count - 1]
            if start { trim[0] = index.bounded(0, trim[1]) } else { trim[1] = index.bounded(trim[0], meta.count - 1) }
            media.trim = trim
        }
    }
    func cut() {
        guard let trim = media?.trim, let info, trim[1] > trim[0] else { return }
        if trim == [0, info.count - 1] {
            owner?.warning = "请先设置要剪掉的片段入点和出点。"
            return
        }
        modify("剪掉片段") { m, meta in
            var proposed = m
            proposed.cuts = (m.cuts ?? []) + [trim]
            proposed.trim = [0, meta.count - 1]
            if Timeline(proposed, meta).count > 0 { m = proposed } else { owner?.warning = "请至少保留一帧画面。" }
        }
        seek(trim[1] + 1 < info.count ? trim[1] + 1 : 0)
    }
    func reset() {
        modify("还原视频", reset: true) { m, info in
            m.trim = [0, info.count - 1]
            m.cuts = []
            m.speed = 100
            m.reverse = false
            m.muted = false
        }
    }
}
