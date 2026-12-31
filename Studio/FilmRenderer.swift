import CoreGraphics
import os
import CoreText
import CoreVideo
import Foundation

/// A compact drawing key. Consecutive frames with identical keys share a
/// bitmap. Glyphs are drawn from their final CTLine, never reflowed prefixes.
struct FilmInk: Equatable {
    var body: CGFloat = 1
    var last = Int.max
    var solid = Int.max
    var opacity: CGFloat = 1
    var scale: CGFloat = 1
    var slide: CGFloat = 0
    private var palette: FilmKaraoke?
    private var current: Range<Int>?
    var hidden: Bool { last < 0 }
    func tint(_ offset: Int) -> String? {
        guard let palette, let current else { return nil }
        if offset < current.lowerBound { return palette.read }
        return current.contains(offset) ? palette.current : nil
    }
    func position(_ bounds: CGRect, in c: CGContext) {
        guard scale != 1 || slide != 0 else { return }
        let anchor = bounds.center
        c.translateBy(x: anchor.x, y: anchor.y + slide * bounds.height)
        c.scaleBy(x: scale, y: scale)
        c.translateBy(x: -anchor.x, y: -anchor.y)
    }
    func alpha(_ offset: Int) -> CGFloat { offset > last ? 0 : ((offset > solid ? 0.5 : 1) * opacity) }

    init(line: FilmPlan.Line, at sample: Int) {
        if line.cue.display == .always { return }
        if sample < line.start {
            body =
                sample < line.box
                ? 0 : CGFloat(sample - line.box + FilmClock.frame) / CGFloat(max(1, line.start - line.box))
            body = min(1, body)
            if sample >= line.box, let transition = line.cue.entrance {
                let frames = max(1, line.start - line.box - FilmClock.frame)
                let t = min(1, CGFloat(sample - line.box) / CGFloat(frames))
                switch transition {
                case .fade: break
                case .pop:
                    scale = t < 0.6 ? 0.88 + 0.15 * FilmEasing.easeOut.value(t / 0.6)
                        : 1 + 0.03 * (1 - FilmEasing.smooth.value((t - 0.6) / 0.4))
                case .slideUp: slide = 0.14 * (1 - FilmEasing.easeOut.value(t))
                }
            }
        } else if line.cue.fadeOut && sample >= line.end {
            body = max(0, 1 - CGFloat(sample - line.end + FilmClock.frame) / 9600)
        }
        let marks = line.timing.marks
        func visible(_ local: Int) -> Int {
            guard local >= 0 else { return -1 }
            if marks.isEmpty || local >= (marks.last?.sample ?? 0) { return Int.max }
            var lo = 0
            var hi = marks.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if marks[mid].sample > local { hi = mid } else { lo = mid + 1 }
            }
            return lo == 0 ? -1 : marks[lo - 1].offset
        }
        last = visible(sample - line.start)
        solid = sample >= line.end ? last : visible(sample - line.start - FilmClock.frame)
        if body == 0 {
            last = -1
            solid = -1
        } else if line.cue.display == .letters, let karaoke = line.cue.karaoke, sample >= line.start {
            last = Int.max
            solid = Int.max
            palette = karaoke
            if sample >= line.end {
                current = Int.max..<Int.max
            } else {
                // Markers sharing one time include punctuation or a multi-
                // character word. Treat the entire group as one visual unit.
                let local = sample - line.start
                func upper(_ time: Int) -> Int {
                    var lo = 0, hi = marks.count
                    while lo < hi {
                        let mid = (lo + hi) / 2
                        if marks[mid].sample > time { hi = mid } else { lo = mid + 1 }
                    }
                    return lo
                }
                let end = upper(local)
                if end > 0 {
                    let start = upper(marks[end - 1].sample - 1)
                    current = marks[start].offset..<(end < marks.count ? marks[end].offset : Int.max)
                }
            }
        }
    }

    struct Glyph: Equatable {
        let opacity: CGFloat
        var tint: String?
    }

    // Reuse Core Text's own drawing transform. Reconstructing glyphs from
    // positions alone would lose vertical substitutions and per-run matrices.
    static func colored(_ tint: String?, bounds: CGRect, in c: CGContext, draw: () -> Void) {
        guard let tint, !bounds.isNull, !bounds.isEmpty else { draw(); return }
        let clip = bounds.padded(4).integral
        c.saved {
            c.clip(to: clip)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            draw()
            c.setBlendMode(.sourceIn)
            c.fill(clip, color: tint.ink)
            c.endTransparencyLayer()
        }
    }

    /// Legacy text is kept in its original typesetter and justification.
    /// Expand case mappings to UTF-16 positions. A custom old fit_display
    /// can contain unrelated text; in that case reveal the entire line.
    func legacy(_ b: Balloon, text: String, lines: [Lettering.Line]) -> [[Glyph]]? {
        if solid == Int.max && opacity == 1 && palette == nil { return nil }
        var map = [(Character, Glyph)]()
        var offset = 0
        for c in text {
            let value = String(c)
            let display =
                b.capitalization == 1 ? value.uppercased() : (b.capitalization == 2 ? value.lowercased() : value)
            for glyph in display where !glyph.isWhitespace { map.append((glyph, Glyph(opacity: alpha(offset), tint: tint(offset)))) }
            offset += c.utf16.count
        }
        var position = 0
        var result = [[Glyph]]()
        for line in lines {
            var opacity = [Glyph]()
            for c in line.text {
                var value = Glyph(opacity: 1)
                if !c.isWhitespace {
                    guard position < map.count, c == map[position].0 else { return nil }
                    value = map[position].1
                    position += 1
                }
                opacity.append(contentsOf: repeatElement(value, count: c.utf16.count))
            }
            result.append(opacity)
        }
        return result
    }

    static func draw(_ line: CTLine, in c: CGContext, alpha: [Glyph]?, colorFace: Bool = true) {
        guard let alpha, let runs = CTLineGetGlyphRuns(line) as? [CTRun] else {
            CTLineDraw(line, c)
            return
        }
        let origin = CTLineGetStringRange(line).location
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            var first = 0
            while first < count {
                let offset = indices[first] - origin
                let a = alpha.indices.contains(offset) ? alpha[offset] : Glyph(opacity: 0)
                var end = first + 1
                while end < count, alpha.indices.contains(indices[end] - origin), alpha[indices[end] - origin] == a {
                    end += 1
                }
                if a.opacity > 0 {
                    c.saved {
                        c.textPosition = .zero
                        c.setAlpha(a.opacity)
                        let range = CFRange(location: first, length: end - first)
                        if let color = a.tint, colorFace {
                            colored(color, bounds: CTRunGetImageBounds(run, c, range), in: c) { CTRunDraw(run, c, range) }
                        } else {
                            CTRunDraw(run, c, range)
                        }
                    }
                }
                first = end
            }
        }
    }
}

/// A finished page can pass from a prefetch task to the active cursor.
/// Lock only synchronous surface accesses, never decoding or GPU waits.
private final class FilmPagePainter: Sendable {
    let shot: FilmPlan.Shot
    private let drawing: OSAllocatedUnfairLock<FilmPageDrawing>
    private let outputSize: CGSize
    private let space: CGColorSpace

    init(shot: FilmPlan.Shot, renderer: Renderer, size: CGSize, space: CGColorSpace) throws {
        self.shot = shot
        self.space = space
        self.outputSize = size
        let surface = shot.motion?.surfaceSize(for: size) ?? size
        drawing = try OSAllocatedUnfairLock(uncheckedState:
            FilmPageDrawing(shot: shot, renderer: renderer, size: surface, space: space))
    }
    var cost: Int { drawing.withLockUnchecked { $0.cost } }
    var hasComposite: Bool { drawing.withLockUnchecked { $0.hasComposite } }
    func discardComposite() { drawing.withLockUnchecked { $0.discardComposite() } }
    func image(at time: Int) throws -> CGImage {
        let raw = try drawing.withLockUnchecked { try $0.image(at: time) }
        guard let projection = shot.motion?.projection(at: time, size: outputSize) else { return raw }
        return try projection.apply(raw, size: outputSize, space: space)
    }
    func sharedSurface(at time: Int, metal: FilmMetal) throws -> FilmMetal.Surface {
        try drawing.withLockUnchecked { try $0.sharedSurface(at: time, metal: metal) }
    }
}

private final class FilmPageDrawing {
    enum Band {
        case raster(CGImage)
        case layers(Range<Int>)
        case animated(Int, [Int])
        case captions([Int])
    }
    let shot: FilmPlan.Shot
    let size: CGSize
    private var render: Renderer
    let rect: CGRect
    let placement: CGRect
    let space: CGColorSpace
    private var bands = [Band]()
    private var lastKey: [FilmInk]?
    private var lastImage: CGImage?
    private var cachedBytes = 0
    private var surface: CGContext?
    private var metalSurface: FilmMetal.Surface?
    private var needsFullComposite = false
    private var regions = [CGRect]()

    init(shot: FilmPlan.Shot, renderer: Renderer, size: CGSize, space: CGColorSpace) throws {
        self.shot = shot
        self.space = space
        self.size = size
        rect = CGRect(origin: .zero, size: size)
        let art = renderer.doc
        placement = shot.motion == nil ? shot.scene.contentRect(art, size: size) : rect
        var renderer = renderer
        renderer.scale = placement.width / art.rect.width
        self.render = renderer
        var animated = [UUID: [Int]]()
        var captions = [Int]()
        for (index, line) in shot.lines.enumerated() {
            if let target = line.cue.target {
                if let id = target.layer, let item = art.element(.layer(id)) {
                    animated[id, default: []].append(index)
                    let b = item.bubble
                    // Shadows, decorative accents and legacy typesetting
                    // can extend beyond a path's bounds. Use the full clip.
                    if b.shadow.enabled || item.pose.opacity < 1 || !b.usesNewLayout
                        || !b.accents.isEmpty || b.line_bars {
                        needsFullComposite = true
                        regions.append(rect)
                        continue
                    }
                    // Include the actual tail and every lobe, even when only
                    // one lobe changes. The canvas handle halo is much larger.
                    let outline = BalloonPaths.shared.outline(b)
                    var local = outline.boundingBoxOfPath.padded(b.border_width + 3)
                    for lobe in b.textBoxes.indices where !b.string(lobe).isEmpty {
                        let text = Lettering.composed(b, lobe: lobe).ink
                        if !text.isNull { local = local.union(text.padded(3)) }
                    }
                    var shape = local.applying(item.pose.transform)
                    if let entrance = line.cue.entrance, entrance != .fade {
                        // Keep the clip fixed across the entire entrance. The
                        // overshoot and slide can extend beyond the rest pose.
                        let margin = max(shape.size.long, item.bounds.size.long) * 0.16
                        shape = shape.padded(margin)
                    }
                    let bounds = FilmProjection(frame: placement, matte: "").map(shape, from: art.rect)
                    regions.append(bounds.padded(4).integral.intersection(rect))
                } else {
                    captions.append(index)
                    regions.append(rect)
                }
            } else {
                regions.append(.null)
            }
        }
        var first = 0
        while first < art.layers.count && animated[art.layers[first].id] == nil && captions.isEmpty { first += 1 }
        // Image filters, panel masks and redactions are sampled once, with
        // the same underlying media and layer indices as the canvas.
        try Task.checkCancellation()
        let background = try Raster.make(size, space: space) { c in
            c.fill(rect, color: (art.page?.style.page_color ?? "#ff101114").ink)
            placed(c) {
                renderer.drawBackground(c, includeCaptions: captions.isEmpty)
                drawLayers(0..<first, in: c)
            }
        }
        try Task.checkCancellation()
        bands.append(.raster(background))
        cachedBytes = background.bytesPerRow * background.height
        if !captions.isEmpty { bands.append(.captions(captions)) }
        var start = first
        for i in first..<art.layers.count {
            guard let indices = animated[art.layers[i].id] else { continue }
            try appendStatic(start..<i)
            bands.append(.animated(i, indices))
            start = i + 1
        }
        try appendStatic(start..<art.layers.count)
        // All static media was flattened into bands. Do not pin proxy
        // decodes in the painter cache as well as in the resource cache.
        if !bands.contains(where: { if case .layers = $0 { return true }; return false }) {
            let insets = Set(art.layers.compactMap { animated[$0.id] == nil ? nil : $0.bubble.inset })
            let kept = ResourceSet(values: renderer.sources.values.filter { insets.contains($0.key) })
            render = Renderer(doc: art, sources: kept, previewEdge: renderer.previewEdge, scale: renderer.scale)
        }
    }

    var cost: Int {
        let media = render.sources.values.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
        let movies = render.frames.values.reduce(0) { $0 + $1.bytesPerRow * $1.height }
        let buffer = surface.map { $0.bytesPerRow * $0.height } ?? metalSurface?.pixels.length ?? 0
        return cachedBytes + media + movies + buffer
    }

    var hasComposite: Bool { surface != nil || metalSurface != nil }
    func discardComposite() {
        surface = nil
        metalSurface = nil
        lastImage = nil
        lastKey = nil
    }

    private func placed(_ c: CGContext, _ body: () -> Void) {
        let r = render.doc.rect
        c.saved {
            c.clip(to: placement)
            c.translateBy(x: placement.minX, y: placement.minY)
            c.scaleBy(x: placement.width / r.width, y: placement.height / r.height)
            c.translateBy(x: -r.minX, y: -r.minY)
            body()
        }
    }
    private func drawLayers(_ range: Range<Int>, in c: CGContext) {
        for i in range where render.doc.layers[i].pose.visible { render.drawLayer(render.doc.layers[i], i, c) }
    }
    private func appendStatic(_ range: Range<Int>) throws {
        guard !range.isEmpty else { return }
        try Task.checkCancellation()
        // Limit extra surfaces by bytes even for a book with hundreds of
        // interleaved layers. Overflow bands stay as vector display lists.
        guard cachedBytes + Int(size.width * size.height * 4) <= 48 * 1024 * 1024 else {
            // Uncached vector bands can cross an arbitrary dirty boundary.
            needsFullComposite = true
            bands.append(.layers(range))
            return
        }
        let overlay = try Raster.make(size, space: space) { c in placed(c) { drawLayers(range, in: c) } }
        cachedBytes += overlay.bytesPerRow * overlay.height
        bands.append(.raster(overlay))
    }
    private func renderer(for indices: [Int], key: [FilmInk]) -> Renderer {
        var renderer = render
        let alpha = indices.map { key[$0].body }.max() ?? 0
        for i in indices {
            if let target = shot.lines[i].cue.target {
                var ink = key[i]
                if target.layer != nil && alpha > 0 { ink.opacity = ink.body / alpha }
                renderer.filmInk[target.lobe] = ink
            }
        }
        // A linked balloon has one body. Later lobes must not pop it again.
        if let first = indices.first(where: { key[$0].body == alpha }) { renderer.filmEntrance = key[first] }
        renderer.filmOpacity = alpha
        return renderer
    }
    func image(at time: Int) throws -> CGImage {
        let key = shot.lines.map { FilmInk(line: $0, at: time) }
        if let lastImage, lastKey == key { return lastImage }
        if bands.count == 1, case .raster(let image) = bands[0] { return image }
        if surface == nil {
            metalSurface = nil
            lastKey = nil
            surface = try Raster.context(size, space: space)
        }
        guard let c = surface else { throw StudioError("无法创建合成缓冲区。") }
        if !draw(key, into: c), let lastImage { return lastImage }
        guard let image = c.makeImage() else { throw StudioError("无法获取合成帧。") }
        lastImage = image
        return image
    }

    func sharedSurface(at time: Int, metal: FilmMetal) throws -> FilmMetal.Surface {
        if metalSurface == nil {
            surface = nil
            lastImage = nil
            lastKey = nil
            metalSurface = try metal.surface(size: size)
        }
        guard let result = metalSurface else { throw FilmMetal.Unavailable() }
        let key = shot.lines.map { FilmInk(line: $0, at: time) }
        if lastKey != key, draw(key, into: result.context) {
            result.context.flush()
            result.revision += 1
        }
        return result
    }

    private func draw(_ key: [FilmInk], into c: CGContext) -> Bool {
        var dirty = rect
        if let previous = lastKey, !needsFullComposite {
            dirty = .null
            for i in key.indices where previous[i] != key[i] {
                dirty = dirty.union(regions[i])
            }
            if dirty.isEmpty {
                lastKey = key
                return false
            }
            // A union can reach another balloon, including one whose key
            // didn't change. Never cut through its antialiased outline.
            var previousRect: CGRect
            repeat {
                previousRect = dirty
                for i in key.indices where regions[i].intersects(dirty) {
                    dirty = dirty.union(regions[i])
                }
            } while dirty != rect && dirty != previousRect
        }
        lastImage = nil
        c.saved {
            c.clip(to: dirty)
            c.interpolationQuality = .none
            for band in bands {
                switch band {
                case .raster(let bitmap): c.picture(bitmap, in: rect)
                case .layers(let range): placed(c) { drawLayers(range, in: c) }
                case .captions(let ids): placed(c) { renderer(for: ids, key: key).drawMeme(c) }
                case .animated(let index, let ids):
                    guard let first = ids.first else { continue }
                    let bounds = regions[first]
                    guard needsFullComposite || bounds.intersects(dirty) else { continue }
                    let r = renderer(for: ids, key: key)
                    if r.filmOpacity > 0 {
                        // Quartz derives transparency-group dimensions from
                        // the clip. Give fades and half-lit glyphs exactly
                        // the same device-space clip on cold and warm draws.
                        c.saved {
                            if !needsFullComposite { c.clip(to: bounds) }
                            placed(c) { r.drawLayer(render.doc.layers[index], index, c) }
                        }
                    }
                }
            }
        }
        lastKey = key
        return true
    }
}

/// An idle painter owns only static bands and any required insets.
/// Retain the active surface and, only during a moving transition, its
/// partner. Both count towards the same memory limit.
private final class FilmPreviewCache: @unchecked Sendable {
    static let limit = 48 * 1024 * 1024
    private struct Entry {
        let index: Int
        let painter: FilmPagePainter
        var bytes: Int
    }
    private let lock = NSLock()
    private var entries = [Entry]()
    private var bytes = 0
    private var warmer: Task<Void, Never>?
    private var upcoming: Int?
    private var observation: NSObjectProtocol?
    private let memory: ImageMemory

    init(_ memory: ImageMemory) {
        self.memory = memory
        observation = NotificationCenter.default.addObserver(forName: ImageMemory.purge, object: nil, queue: nil) {
            [weak self] note in
            guard let self, note.object as? ImageMemory === self.memory else { return }
            self.clear()
        }
    }
    deinit { if let observation { NotificationCenter.default.removeObserver(observation) } }

    func clear() {
        lock.withLock {
            warmer?.cancel()
            warmer = nil
            upcoming = nil
            entries.removeAll()
            bytes = 0
        }
    }

    // Initially fill spare capacity. On longer films retain the original
    // one-second lookahead as the playhead leaves the initial window.
    func startWarming(next: Int?, _ work: @escaping @Sendable (_ rolling: Bool) async -> Void) {
        lock.withLock {
            guard memory.canPrefetch else { return }
            let rolling = warmer != nil
            if rolling {
                guard let next, upcoming != next, !entries.contains(where: { $0.index == next }) else { return }
                warmer?.cancel()
            }
            upcoming = next
            warmer = Task.detached(priority: .utility) { await work(rolling) }
        }
    }
    func waitForWarmup() async {
        let task = lock.withLock { warmer }
        await task?.value
    }

    var usage: (count: Int, bytes: Int) { lock.withLock { (entries.count, bytes) } }
    func contains(_ index: Int) -> Bool { lock.withLock { entries.contains { $0.index == index } } }

    // Take exclusive ownership while drawing. Neither the background warmer
    // nor a pressure notification can mutate an in-flight surface.
    func take(_ index: Int) -> FilmPagePainter? {
        lock.withLock {
            guard let i = entries.firstIndex(where: { $0.index == index }) else { return nil }
            bytes -= entries[i].bytes
            return entries.remove(at: i).painter
        }
    }

    enum Use { case display, upcoming, speculative }
    func insert(_ painter: FilmPagePainter, at index: Int, use: Use, partner: Int? = nil) {
        let cost = painter.cost
        guard cost <= Self.limit else { return }
        lock.withLock {
            guard memory.canPrefetch, !Task.isCancelled else { return }
            if let i = entries.firstIndex(where: { $0.index == index }) {
                if use != .display { return }
                bytes -= entries.remove(at: i).bytes
            }
            if use == .speculative && bytes + cost > Self.limit { return }
            if use == .display {
                for i in entries.indices where entries[i].index != partner && entries[i].painter.hasComposite {
                    let old = entries[i].bytes
                    entries[i].painter.discardComposite()
                    entries[i].bytes = entries[i].painter.cost
                    bytes -= old - entries[i].bytes
                }
            }
            while bytes + cost > Self.limit { bytes -= entries.removeFirst().bytes }
            entries.append(Entry(index: index, painter: painter, bytes: cost))
            bytes += cost
        }
    }
}

/// Loading the next shot overlaps encoding of the current one. These
/// independent counters are useful for attribution, not an elapsed sum.
final class FilmRenderMetrics: @unchecked Sendable {
    struct Counters {
        var sources = 0.0
        var setup = 0.0
        var composition = 0.0
    }
    private let lock = NSLock()
    private var counters = Counters()
    var snapshot: Counters { lock.withLock { counters } }
    func add(_ field: WritableKeyPath<Counters, Double>, since start: Double) {
        let seconds = ProcessInfo.processInfo.systemUptime - start
        lock.withLock { counters[keyPath: field] += seconds }
    }
}

/// Confined to one sequential render loop. The next shot is prepared off
/// thread while the last part of the current page is on screen.
actor FilmFrames {
    // Convert the source once, as it enters each static band. In particular
    // avoid a full sRGB -> BT.709 conversion on every small text change.
    static let videoSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? Raster.rgb
    private let space: CGColorSpace
    static func reference(_ shot: FilmPlan.Shot, store: AssetStore, size: CGSize) async throws -> CGImage {
        let all = FilmPlan.Shot(
            scene: shot.scene, page: shot.page, number: shot.number,
            start: shot.start, end: shot.end, next: shot.next, lines: [])
        let painter = try await prepare(all, provider: PageResourceProvider(store: store), size: size, preview: true)
        return try painter.image(at: 0)
    }
    let plan: FilmPlan
    let provider: PageResourceProvider
    let preview: Bool
    let metrics = FilmRenderMetrics()
    private let cache: FilmPreviewCache?
    private lazy var previewMetal: FilmMetal? = FilmMetal()
    nonisolated var previewUsage: (count: Int, bytes: Int) { cache?.usage ?? (0, 0) }
    private var current: (Int, FilmPagePainter)?
    private var ahead: (Int, Task<FilmPagePainter, Error>)?
    init(plan: FilmPlan, store: AssetStore, preview: Bool, space: CGColorSpace = Raster.rgb) {
        self.space = space
        self.plan = plan
        self.provider = PageResourceProvider(store: store)
        self.preview = preview
        cache = preview ? FilmPreviewCache(store.decoded) : nil
    }
    deinit {
        ahead?.1.cancel()
        cache?.clear()
    }
    func waitForWarmup() async { await cache?.waitForWarmup() }
    private static func prepare(
        _ shot: FilmPlan.Shot, provider: PageResourceProvider, size: CGSize, preview: Bool,
        metrics: FilmRenderMetrics? = nil, space: CGColorSpace = Raster.rgb, speculative: Bool = false
    )
        async throws -> FilmPagePainter
    {
        let started = ProcessInfo.processInfo.systemUptime
        let edge = preview ? Int(size.long.rounded(.up)) : 0
        let bank = try await provider.resources(
            for: shot.page, number: shot.number, purpose: preview ? .film(edge) : .output, speculative: speculative)
        if !preview { try bank.requireOriginals(for: shot.page.artwork) }
        var renderer = Renderer(doc: shot.page.artwork, sources: bank, previewEdge: edge)
        for element in renderer.doc.videos {
            guard let info = bank.movie(element.media.video) else { throw StudioError("视频静帧不可用") }
            let timeline = Timeline(element.media, info)
            let frame = timeline.frame(at: FilmClock.seconds(shot.scene.stillTime ?? 0))
            renderer.frames[element.id] = try await MovieDecoder(info, concurrentClips: 1).image(frame, reverse: false)
        }
        try Task.checkCancellation()
        metrics?.add(\.sources, since: started)
        let setup = ProcessInfo.processInfo.systemUptime
        defer { metrics?.add(\.setup, since: setup) }
        return try autoreleasepool { try FilmPagePainter(shot: shot, renderer: renderer, size: size, space: space) }
    }
    /// Start alongside the requested page, never await the lookahead from
    /// the display path. The shared decoder gives user requests priority.
    private func warmPreview(after first: Int, at time: Int, cache: FilmPreviewCache) {
        let minimum = Int(plan.size.width * plan.size.height) * 4
        let count = min(plan.shots.count, FilmPreviewCache.limit / max(1, minimum) - 1)
        guard count > 1 else { return }
        let remaining = plan.shots[first].end - time
        let next = (0...FilmClock.rate).contains(remaining) && first + 1 < plan.shots.count ? first + 1 : nil
        cache.startWarming(next: next) { [plan, provider, space, metrics, weak cache] rolling in
            await withTaskGroup(of: Void.self) { group in
                for offset in 1..<(rolling ? 2 : count) {
                    if offset > 2 { await group.next() }
                    guard !Task.isCancelled, provider.store.decoded.canPrefetch, let cache,
                          rolling || cache.usage.bytes + minimum <= FilmPreviewCache.limit else { break }
                    let index = (first + offset) % plan.shots.count
                    group.addTask {
                        guard !cache.contains(index), !Task.isCancelled else { return }
                        if let painter = try? await Self.prepare(plan.shots[index], provider: provider, size: plan.size,
                                preview: true, metrics: metrics, space: space, speculative: true) {
                            cache.insert(painter, at: index, use: rolling ? .upcoming : .speculative)
                        }
                    }
                }
            }
        }
    }

    private var lastPreviewTime: Int?
    private func previewImage(_ index: Int, at time: Int, cache: FilmPreviewCache, partner: Int? = nil)
        async throws -> CGImage
    {
        try Task.checkCancellation()
        let painter: FilmPagePainter
        if let hit = cache.take(index) {
            painter = hit
        } else {
            painter = try await Self.prepare(plan.shots[index], provider: provider, size: plan.size,
                                            preview: true, metrics: metrics, space: space)
        }
        try Task.checkCancellation()
        let start = ProcessInfo.processInfo.systemUptime
        defer { metrics.add(\.composition, since: start) }
        let image: CGImage
        if let position = plan.shots[index].motion?.projection(at: time, size: plan.size),
           space == Self.videoSpace, let metal = previewMetal {
            do {
                let page = try painter.sharedSurface(at: time, metal: metal)
                let request = try metal.preview(page, at: position, size: plan.size)
                image = try await request.image()
            } catch is FilmMetal.Unavailable {
                previewMetal = nil
                image = try autoreleasepool { try painter.image(at: time) }
            }
        } else {
            image = try autoreleasepool { try painter.image(at: time) }
        }
        cache.insert(painter, at: index, use: .display, partner: partner)
        try Task.checkCancellation()
        return image
    }

    private func preload(_ index: Int) {
        guard ahead?.0 != index, plan.shots.indices.contains(index) else { return }
        ahead?.1.cancel()
        let next = plan.shots[index]
        ahead = (
            index,
            Task.detached(priority: .userInitiated) { [provider, size = plan.size, preview, metrics, space] in
                try await Self.prepare(
                    next, provider: provider, size: size, preview: preview, metrics: metrics, space: space)
            }
        )
    }
    private func loaded(_ job: Task<FilmPagePainter, Error>) async throws -> FilmPagePainter {
        try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
    }
    private struct Inputs {
        let page: FilmPagePainter
        let time: Int
        let next: FilmPagePainter?
        let amount: CGFloat
    }

    private func inputs(at sample: Int) async throws -> Inputs {
        try Task.checkCancellation()
        let time = sample.bounded(0, plan.duration - 1)
        let index = plan.shotIndex(at: time)
        if current?.0 != index {
            current = nil
            if let (id, task) = ahead, id == index {
                ahead = nil
                current = (index, try await loaded(task))
            } else {
                ahead?.1.cancel()
                ahead = nil
                current = (
                    index,
                    try await Self.prepare(
                        plan.shots[index], provider: provider, size: plan.size,
                        preview: preview, metrics: metrics, space: space)
                )
            }
        }
        guard let painter = current?.1 else { throw StudioError("无法读取镜头。") }
        let shot = plan.shots[index]
        if time < shot.end || index + 1 == plan.shots.count {
            if !provider.store.decoded.canPrefetch {
                ahead?.1.cancel()
                ahead = nil
            } else if !preview || shot.end - time <= 48_000 {
                preload(index + 1)
            }
            return Inputs(page: painter, time: time, next: nil, amount: 0)
        }
        preload(index + 1)
        guard let task = ahead?.1 else { throw StudioError("无法预取下一页。") }
        let next = try await loaded(task)
        let amount = CGFloat(time - shot.end) / CGFloat(max(1, shot.transitionDuration))
        return Inputs(page: painter, time: shot.end - 1, next: next, amount: amount)
    }

    nonisolated func pixelBuffer(at sample: Int, metal: FilmMetal, pool: CVPixelBufferPool) async throws -> CVPixelBuffer? {
        let input = try await inputs(at: sample)
        let start = ProcessInfo.processInfo.systemUptime
        defer { metrics.add(\.composition, since: start) }
        let shot = input.page.shot
        let (page, next) = try autoreleasepool {
            (try input.page.sharedSurface(at: input.time, metal: metal),
             try input.next?.sharedSurface(at: shot.next - 1, metal: metal))
        }
        let camera = shot.motion?.projection(at: input.time, size: plan.size)
        let following = input.next?.shot.motion?.projection(at: shot.next - 1, size: plan.size)
        return try await metal.render(page, next: next, amount: input.amount,
                                      black: shot.scene.transition == .black, pool: pool,
                                      camera: camera, following: following)
    }

    func image(at sample: Int) async throws -> CGImage {
        if let cache {
            try Task.checkCancellation()
            let time = sample.bounded(0, plan.duration - 1)
            let index = plan.shotIndex(at: time)
            let shot = plan.shots[index]
            warmPreview(after: index, at: time, cache: cache)
            let blending = time >= shot.end && index + 1 < plan.shots.count
            let successive = lastPreviewTime.map { abs(time - $0) <= 2 * FilmClock.frame } ?? false
            lastPreviewTime = time
            let keepBoth = blending && successive && (shot.motion != nil || plan.shots[index + 1].motion != nil)
            let page = try await previewImage(index, at: min(time, shot.end - 1), cache: cache,
                                              partner: keepBoth ? index + 1 : nil)
            guard blending else { return page }
            let next = try await previewImage(index + 1, at: shot.next - 1, cache: cache,
                                              partner: keepBoth ? index : nil)
            let amount = CGFloat(time - shot.end) / CGFloat(max(1, shot.transitionDuration))
            return try composite(page, next, shot: shot, amount: amount)
        }
        let input = try await inputs(at: sample)
        let start = ProcessInfo.processInfo.systemUptime
        defer { metrics.add(\.composition, since: start) }
        return try autoreleasepool {
            let a = try input.page.image(at: input.time)
            guard let next = input.next else { return a }
            let shot = input.page.shot
            let b = try next.image(at: shot.next - 1)
            return try composite(a, b, shot: shot, amount: input.amount)
        }
    }

    private func composite(_ a: CGImage, _ b: CGImage, shot: FilmPlan.Shot, amount: CGFloat) throws -> CGImage {
        return try Raster.make(plan.size, space: space) { c in
            c.interpolationQuality = .none
            let rect = CGRect(origin: .zero, size: plan.size)
            if shot.scene.transition == .black {
                c.fill(rect, color: "#ff000000".ink)
                c.setAlpha(abs(2 * amount - 1))
                c.picture(amount < 0.5 ? a : b, in: rect)
            } else {
                c.picture(a, in: rect)
                c.setAlpha(amount)
                c.picture(b, in: rect)
            }
        }
    }
}
