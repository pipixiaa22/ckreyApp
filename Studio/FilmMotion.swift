import CoreGraphics
import Foundation

enum FilmEasing: String, Codable, CaseIterable {
    case smooth = "缓入缓出", linear = "匀速", easeIn = "渐快", easeOut = "渐慢"
    func value(_ x: CGFloat) -> CGFloat {
        switch self {
        case .smooth: x * x * (3 - 2 * x)
        case .linear: x
        case .easeIn: x * x
        case .easeOut: x * (2 - x)
        }
    }
}

enum FilmCamera: Codable, Equatable {
    case `static`
    // Fractions of the source page, independent of preview and output sizes.
    case kenBurns(startRect: CGRect, endRect: CGRect, easing: FilmEasing)
    case panelTour

    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    var valid: Bool {
        guard case let .kenBurns(start, end, _) = self else { return true }
        func usable(_ box: CGRect) -> Bool {
            guard box.origin.x.isFinite, box.origin.y.isFinite, box.width.isFinite, box.height.isFinite,
                  box.size.width >= 0.01, box.size.height >= 0.01 else { return false }
            return box.minX >= 0 && box.minY >= 0 && box.maxX <= 1.000001 && box.maxY <= 1.000001
        }
        return usable(start) && usable(end)
    }
}

enum FilmEntrance: String, Codable, CaseIterable {
    case fade = "淡入", pop = "弹入", slideUp = "上移"
}

enum FilmKaraoke: String, Codable, CaseIterable {
    case coral = "蓝字 · 朱红", gold = "白字 · 金黄"
    var read: String { self == .coral ? "#ff2361bc" : "#fff3f5fa" }
    var current: String { self == .coral ? "#ffed413b" : "#ffffc229" }
}

struct FilmEffect: Codable, Identifiable, Equatable {
    var id = UUID()
    var clip: FilmClip
    // Without a cue, offset is an absolute position on the movie clock.
    var cue: UUID?
    var offset = 0
    var gain = 1.0
    var valid: Bool {
        clip.valid && (0...2).contains(gain) && (-FilmClock.limit...FilmClock.limit).contains(offset)
            && (cue != nil || offset >= 0)
    }
}

/// One destination rectangle maps the complete page, including masks,
/// resolved lettering, effects and the underlying artwork.
struct FilmProjection: Equatable {
    let frame: CGRect
    let matte: String

    func map(_ box: CGRect, from page: CGRect) -> CGRect {
        box.offsetBy(dx: -page.minX, dy: -page.minY)
            .applying(.init(scaleX: frame.width / page.width, y: frame.height / page.height))
            .offsetBy(dx: frame.minX, dy: frame.minY)
    }
    func apply(_ source: CGImage, size: CGSize, space: CGColorSpace) throws -> CGImage {
        try Raster.make(size, space: space) { c in
            c.fill(CGRect(origin: .zero, size: size), color: matte.ink)
            c.interpolationQuality = .low
            c.setBlendMode(.copy)
            c.picture(source, in: frame)
        }
    }
}

/// Immutable, sample-clocked keyframes. Construct the tour once when
/// compiling timing, not while drawing each video frame.
struct FilmCameraPath {
    struct Stop {
        let at: Int
        let box: CGRect
        var subject: CGRect?
        var holdUntil: Int?
    }
    let page: CGRect
    let matte: String
    let stops: [Stop]
    let easing: FilmEasing
    let tour: Bool

    init?(_ shot: FilmPlan.Shot) {
        let art = shot.page.artwork
        let canvas = art.rect
        page = canvas
        matte = art.page?.style.page_color ?? "#ff101114"
        switch shot.scene.camera {
        case nil, .static: return nil
        case .kenBurns(let start, let end, let curve):
            func source(_ rect: CGRect) -> CGRect {
                rect.applying(.init(scaleX: canvas.width, y: canvas.height))
                    .offsetBy(dx: canvas.minX, dy: canvas.minY)
            }
            let last = max(shot.start + 1, shot.end - FilmClock.frame)
            stops = [Stop(at: shot.start, box: source(start)), Stop(at: last, box: source(end))]
            easing = curve
            tour = false
        case .panelTour:
            guard let grid = art.page, !grid.panels.isEmpty else { return nil }
            easing = .smooth
            tour = true
            var visits = [Stop](), spoken = Set<Int>()
            var idle = [Range<Int>]()
            var cursor = shot.start
            let boxes = grid.panels.indices.map { grid.path($0).boundingBoxOfPath.intersection(canvas) }
            func padded(_ rect: CGRect) -> CGRect {
                rect.padded(rect.size.short * 0.025).intersection(canvas)
            }
            for line in shot.lines {
                guard let target = line.cue.target?.lookup(art) else { continue }
                let center = target.box.center
                let panel = grid.hit(center) ?? boxes.indices.min {
                    (boxes[$0].center - center).length < (boxes[$1].center - center).length
                }
                guard let panel, !boxes[panel].isEmpty else { continue }
                spoken.insert(panel)
                let box = padded(boxes[panel].union(target.box))
                if cursor < line.box { idle.append(cursor..<line.box) }
                cursor = line.end
                visits.append(Stop(at: line.start, box: box, subject: target.box.intersection(canvas), holdUntil: line.end))
            }
            if cursor < shot.end { idle.append(cursor..<shot.end) }
            // Page.rebuild already places the panels in the author's
            // reading direction, including right-to-left rows.
            let silent = boxes.indices.filter { !spoken.contains($0) && !boxes[$0].isEmpty }
            // Use reading order within the unvoiced portions. In a gapless
            // take, use intervening time without inserting audio gaps.
            if idle.isEmpty { idle.append(shot.start..<shot.end) }
            let available = idle.reduce(0) { $0 + $1.count }
            for (n, index) in silent.enumerated() {
                var position = available * (2 * n + 1) / (2 * silent.count)
                for interval in idle {
                    if position < interval.count {
                        visits.append(Stop(at: interval.lowerBound + position, box: padded(boxes[index])))
                        break
                    }
                    position -= interval.count
                }
            }
            guard !visits.isEmpty else { return nil }
            visits.sort { $0.at < $1.at }
            if !spoken.isEmpty && visits[0].at > shot.start {
                visits.insert(Stop(at: shot.start, box: canvas), at: 0)
            }
            stops = visits
        }
    }

    /// Preserve page aspect while bounding the backing-store area to the
    /// output budget. Retain source pixels outside any previous fill crop.
    func surfaceSize(for output: CGSize) -> CGSize {
        let scale = min(8192 / page.size.long, sqrt(output.width * output.height / (page.width * page.height)))
        func even(_ n: CGFloat) -> CGFloat { max(2, floor(n * scale / 2) * 2) }
        return CGSize(width: even(page.width), height: even(page.height))
    }

    func projection(at time: Int, size: CGSize) -> FilmProjection {
        func place(_ stop: Stop) -> CGRect {
            let box = stop.box
            var scale = box.size.fit(size)
            var focus = box.center
            if tour && box != page {
                // A full-width horizontal strip still needs a push-in. Match
                // area, then constrain the zoom and centre to keep text legible.
                let base = page.size.fit(size)
                scale = min(base * 4, sqrt(size.width * size.height / (box.width * box.height)))
                if let subject = stop.subject, !subject.isEmpty {
                    let safe = subject.padded(subject.size.short * 0.08).intersection(page)
                    scale = min(scale, safe.size.fit(size))
                    let dx = size.width / (scale * 2), dy = size.height / (scale * 2)
                    focus.x = min(safe.minX + dx, max(safe.maxX - dx, focus.x))
                    focus.y = min(safe.minY + dy, max(safe.maxY - dy, focus.y))
                }
            }
            let scaled = page.size.scaled(scale)
            func origin(_ center: CGFloat, _ length: CGFloat, _ total: CGFloat) -> CGFloat {
                if length <= total { return (total - length) / 2 }
                return (total / 2 - center * scale).bounded(total - length, 0)
            }
            return CGRect(x: origin(focus.x - page.minX, scaled.width, size.width),
                          y: origin(focus.y - page.minY, scaled.height, size.height),
                          width: scaled.width, height: scaled.height)
        }
        var low = 0, high = stops.count
        while low < high {
            let middle = (low + high) / 2
            if stops[middle].at > time { high = middle } else { low = middle + 1 }
        }
        let previous = stops[max(0, low - 1)]
        let a = place(previous)
        guard low > 0 && low < stops.count else { return FilmProjection(frame: a, matte: matte) }
        let next = stops[low]
        var start = tour ? max(previous.at, next.at - FilmClock.samples(0.28)) : previous.at
        if let end = previous.holdUntil, end < next.at { start = max(start, end) }
        guard time > start else { return FilmProjection(frame: a, matte: matte) }
        let b = place(next)
        let f = easing.value(CGFloat(time - start) / CGFloat(max(1, next.at - start)))
        return FilmProjection(frame: CGRect(x: a.minX + (b.minX - a.minX) * f, y: a.minY + (b.minY - a.minY) * f,
                                            width: a.width + (b.width - a.width) * f, height: a.height + (b.height - a.height) * f),
                              matte: matte)
    }
}

extension FilmPlan.Shot {
    func map(_ box: CGRect, at sample: Int, size: CGSize) -> CGRect {
        motion?.projection(at: sample, size: size).map(box, from: page.artwork.rect)
            ?? scene.map(box, art: page.artwork, size: size)
    }
}
