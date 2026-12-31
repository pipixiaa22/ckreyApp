import CoreGraphics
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
    var hidden: Bool { last < 0 }
    func alpha(_ offset: Int) -> CGFloat { offset > last ? 0 : ((offset > solid ? 0.5 : 1) * opacity) }

    init(line: FilmPlan.Line, at sample: Int) {
        if line.cue.display == .always { return }
        if sample < line.start {
            body =
                sample < line.box
                ? 0 : CGFloat(sample - line.box + FilmClock.frame) / CGFloat(max(1, line.start - line.box))
            body = min(1, body)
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
        }
    }

    /// Legacy text is kept in its original typesetter and justification.
    /// Expand case mappings to UTF-16 positions. A custom old fit_display
    /// can contain unrelated text; in that case reveal the entire line.
    func legacy(_ b: Balloon, text: String, lines: [Lettering.Line]) -> [[CGFloat]]? {
        if solid == Int.max && opacity == 1 { return nil }
        var map = [(Character, CGFloat)]()
        var offset = 0
        for c in text {
            let value = String(c)
            let display =
                b.capitalization == 1 ? value.uppercased() : (b.capitalization == 2 ? value.lowercased() : value)
            for glyph in display where !glyph.isWhitespace { map.append((glyph, alpha(offset))) }
            offset += c.utf16.count
        }
        var position = 0
        var result = [[CGFloat]]()
        for line in lines {
            var opacity = [CGFloat]()
            for c in line.text {
                var value: CGFloat = 1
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

    static func draw(_ line: CTLine, in c: CGContext, alpha: [CGFloat]?) {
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
                let a = alpha.indices.contains(offset) ? alpha[offset] : 0
                var end = first + 1
                while end < count, alpha.indices.contains(indices[end] - origin), alpha[indices[end] - origin] == a {
                    end += 1
                }
                if a > 0 {
                    c.saved {
                        c.textPosition = .zero
                        c.setAlpha(a)
                        CTRunDraw(run, c, CFRange(location: first, length: end - first))
                    }
                }
                first = end
            }
        }
    }
}

private final class FilmPagePainter {
    enum Band {
        case raster(CGImage)
        case layers(Range<Int>)
        case animated(Int, [Int])
        case captions([Int])
    }
    let shot: FilmPlan.Shot
    let size: CGSize
    let render: Renderer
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
    private var regions = [(layer: CGRect, ink: CGRect)]()

    init(shot: FilmPlan.Shot, renderer: Renderer, size: CGSize, space: CGColorSpace) throws {
        self.shot = shot
        self.space = space
        self.size = size
        rect = CGRect(origin: .zero, size: size)
        let art = renderer.doc
        placement = shot.scene.contentRect(art, size: size)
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
                    // Quartz sizes a transparency group and its blur kernel
                    // using the active clip. A smaller clip can change pixels
                    // at the seam, especially after rotation. Keep the full
                    // composite for any page with this kind of dynamic layer.
                    if b.shadow.enabled || item.pose.opacity < 1 || !b.usesNewLayout {
                        needsFullComposite = true
                    }
                    // Unbounded legacy fit text can overhang its box. Use a
                    // full repaint for those cases instead of clipping it.
                    let whole = b.usesNewLayout ? shot.scene.map(item.visualBounds, art: art, size: size) : rect
                    let pad =
                        b.shadow.enabled
                        ? renderer.scale * CGFloat(2 * b.shadow.blur + abs(b.shadow.offset_x) + abs(b.shadow.offset_y))
                        : 0
                    let layer = whole.padded(4 + pad).integral.intersection(rect)
                    var ink = layer
                    if b.usesNewLayout, !b.line_bars {
                        let content = Lettering.composed(b, lobe: target.lobe).ink
                        if !content.isNull {
                            ink = shot.scene.map(content.applying(item.pose.transform), art: art, size: size)
                                .padded(4 + pad).integral.intersection(rect)
                        }
                    }
                    regions.append((layer, ink))
                } else {
                    captions.append(index)
                    regions.append((rect, rect))
                }
            } else {
                regions.append((.null, .null))
            }
        }
        var first = 0
        while first < art.layers.count && animated[art.layers[first].id] == nil && captions.isEmpty { first += 1 }
        // Image filters, panel masks and redactions are sampled once, with
        // the same underlying media and layer indices as the canvas.
        let background = try Raster.make(size, space: space) { c in
            c.fill(rect, color: (art.page?.style.page_color ?? "#ff101114").ink)
            placed(c) {
                renderer.drawBackground(c, includeCaptions: captions.isEmpty)
                drawLayers(0..<first, in: c)
            }
        }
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
        // Limit extra surfaces by bytes even for a book with hundreds of
        // interleaved layers. Overflow bands stay as vector display lists.
        guard cachedBytes + Int(size.width * size.height * 4) <= 48 * 1024 * 1024 else {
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
            var changingBody = false
            for i in key.indices where previous[i] != key[i] {
                let body = previous[i].body != key[i].body
                changingBody = changingBody || body
                dirty = dirty.union(body ? regions[i].layer : regions[i].ink)
            }
            if dirty.isEmpty {
                lastKey = key
                return false
            }
            // Quartz can round curve coverage differently when a fade's clip
            // slices through a neighbouring outline. Include visible neighbours
            // in the repaint, retaining the small ink-only path between fades.
            if changingBody {
                for pass in 0..<4 {
                    let before = dirty
                    for i in key.indices where key[i].body > 0 && regions[i].layer.intersects(dirty) {
                        dirty = dirty.union(regions[i].layer)
                    }
                    if dirty == before || dirty == rect { break }
                    if pass == 3 { dirty = rect }
                }
            }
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
                    guard ids.contains(where: { regions[$0].layer.intersects(dirty) }) else { continue }
                    let r = renderer(for: ids, key: key)
                    if r.filmOpacity > 0 { placed(c) { r.drawLayer(render.doc.layers[index], index, c) } }
                }
            }
        }
        lastKey = key
        return true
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
final class FilmFrames {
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
    private var current: (Int, FilmPagePainter)?
    private var ahead: (Int, Task<FilmPagePainter, Error>)?
    init(plan: FilmPlan, store: AssetStore, preview: Bool, space: CGColorSpace = Raster.rgb) {
        self.space = space
        self.plan = plan
        self.provider = PageResourceProvider(store: store)
        self.preview = preview
    }
    deinit { ahead?.1.cancel() }
    private static func prepare(
        _ shot: FilmPlan.Shot, provider: PageResourceProvider, size: CGSize, preview: Bool,
        metrics: FilmRenderMetrics? = nil, space: CGColorSpace = Raster.rgb
    )
        async throws -> FilmPagePainter
    {
        let started = ProcessInfo.processInfo.systemUptime
        let bank = try await provider.resources(
            for: shot.page, number: shot.number, purpose: preview ? .preview : .output)
        if !preview { try bank.requireOriginals(for: shot.page.artwork) }
        var renderer = Renderer(doc: shot.page.artwork, sources: bank, previewEdge: preview ? 1600 : 0)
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
            } else if shot.end - time <= 48_000 {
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

    func pixelBuffer(at sample: Int, metal: FilmMetal, pool: CVPixelBufferPool) async throws -> CVPixelBuffer? {
        let input = try await inputs(at: sample)
        let start = ProcessInfo.processInfo.systemUptime
        defer { metrics.add(\.composition, since: start) }
        return try autoreleasepool {
            let shot = input.page.shot
            let page = try input.page.sharedSurface(at: input.time, metal: metal)
            let next = try input.next?.sharedSurface(at: shot.next - 1, metal: metal)
            return try metal.render(page, next: next, amount: input.amount,
                                    black: shot.scene.transition == .black, pool: pool)
        }
    }

    func image(at sample: Int) async throws -> CGImage {
        let input = try await inputs(at: sample)
        let start = ProcessInfo.processInfo.systemUptime
        defer { metrics.add(\.composition, since: start) }
        return try autoreleasepool {
            let a = try input.page.image(at: input.time)
            guard let next = input.next else { return a }
            let shot = input.page.shot
            let amount = input.amount
            let b = try next.image(at: shot.next - 1)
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
}
