import CoreGraphics
import Foundation
import UniformTypeIdentifiers

enum Selection: Hashable {
    case none, base, right
    case layer(UUID)
    case panel(Int)
    case meme(Int)
}
extension Artwork {
    func element(_ selection: Selection) -> Element? {
        switch selection {
        case .base: base
        case .right: dual?.right
        case .layer(let id): layers.first { $0.id == id }
        default: nil
        }
    }
    func target(_ id: UUID) -> Selection {
        if base?.id == id { return .base }
        if dual?.right?.id == id { return .right }
        return .layer(id)
    }
    mutating func replace(_ e: Element) {
        if base?.id == e.id {
            base = e
        } else if dual?.right?.id == e.id {
            dual?.right = e
        } else if let i = layers.firstIndex(where: { $0.id == e.id }) {
            layers[i] = e
        }
    }
}

/// Require full input equality before reusing protected pixels. A mask
/// identifier alone survives edits and is never a sufficient cache key.
final class RenderCache: @unchecked Sendable {
    static let shared = RenderCache()
    struct Inputs: Equatable {
        let base: Element?
        let dual: Dual?
        let page: Page?
        let media: [Element]
        let versions: [AssetRef: String]
        let rect: CGRect
        let mask: Element
        let scale: CGFloat
        let edge: Int
        let sample: CGRect
        let meme: [String]?
    }
    final class Redaction {
        let inputs: Inputs
        let image: CGImage
        init(_ inputs: Inputs, _ image: CGImage) { self.inputs = inputs; self.image = image }
    }
    let masks = NSCache<NSString, Redaction>()
    let lines = NSCache<NSString, CGPath>()
    private init() {
        masks.totalCostLimit = 32 * 1024 * 1024
        masks.countLimit = 24
        lines.countLimit = 64
    }
    func clear() { masks.removeAllObjects(); lines.removeAllObjects() }
}

// No NSView access here. Canvas, history thumbnails, stills and movie frames
// all traverse exactly the same display list in document coordinates.
struct Renderer {
    let doc: Artwork
    let sources: ResourceSet
    var frames: [UUID: CGImage] = [:]
    var compare: Selection = .none
    var editing: UUID?
    var lobe = 0
    var previewEdge = 0
    var interactive = false
    var cacheEffects = true
    var scale: CGFloat = 1
    var filmInk: [Int: FilmInk] = [:]
    var filmOpacity: CGFloat = 1
    var filmEntrance: FilmInk?

    func image(maxEdge: CGFloat? = nil) throws -> CGImage {
        let s = maxEdge.map { min(1, $0 / doc.rect.size.long) } ?? 1
        let size = doc.rect.size.scaled(s)
        return try Raster.make(size) { c in
            c.scaleBy(x: CGFloat(c.width) / doc.rect.width, y: CGFloat(c.height) / doc.rect.height)
            c.translateBy(x: -doc.rect.minX, y: -doc.rect.minY)
            var renderer = self
            renderer.scale = s
            renderer.draw(c)
        }
    }
    func thumbnail() throws -> Data {
        var small = self
        small.previewEdge = 1024
        return try small.image(maxEdge: 640).encoded(.jpeg, quality: 0.85)
    }
    func draw(_ c: CGContext) {
        c.saved {
            c.clip(to: doc.rect)
            c.setLineJoin(.round)
            c.setLineCap(.round)
            drawBackground(c)
            for (i, item) in doc.layers.enumerated() where item.pose.visible { drawLayer(item, i, c) }
        }
    }
    func drawBackground(_ c: CGContext, includeCaptions: Bool = true) {
        if let page = doc.page {
            c.fill(doc.rect, color: page.style.page_color.ink)
            for (index, panel) in page.panels.enumerated() {
                let overlap: CGFloat = page.split && page.layout.split_gap == 0 ? 0.6 / max(0.01, scale) : 0
                let path = page.path(index, overlap: overlap)
                c.saved {
                    c.clip(path)
                    c.fill(panel.rect.padded(2), color: page.style.empty_color.ink)
                    if let ref = panel.image, let original = sources[ref] {
                        let a = compare == .panel(index) ? Adjustments() : panel.settings
                        let img = filtered(original, ref: ref, recipe: a)
                        let pixels = sources.values[ref]?.originalSize ?? original.size
                        if panel.crop[0] < 0.9999 && page.style.image_background == "blur" {
                            let bg = Filters.shared.image(
                                img, key: (sources.values[ref]?.version ?? ref.asset) + "bg\(a)", recipe: .init(),
                                maxEdge: 600,
                                blur: img.size.short * 0.035)
                            c.picture(bg, in: panel.target(pixels, cover: true).padded(2))
                        }
                        c.picture(img, in: panel.target(pixels))
                    }
                }
                let width = page.split ? CGFloat(page.layout.split_border) : page.style.border_width
                if width > 0 {
                    c.saved {
                        c.clip(path)
                        c.paint(path, stroke: page.style.border_color.ink, width: 2 * width)
                    }
                }
            }
            return
        }
        guard let base = doc.base else {
            c.fill(doc.rect, color: "#ffffffff".ink)
            return
        }
        if base.pose.visible { drawMedia(base, .base, c) }
        if let dual = doc.dual {
            if let right = dual.right, right.pose.visible {
                drawMedia(right, .right, c)
            } else if dual.right == nil {
                c.fill(doc.rightRect, color: "#ff34363e".ink)
            }
            let seam = CGRect(
                x: base.bounds.maxX, y: base.bounds.minY, width: CGFloat(dual.gap), height: base.bounds.height)
            if dual.gap > 0 {
                c.fill(seam, color: "#ff121212".ink)
                if dual.width > 0 {
                    c.setStrokeColor(dual.color.ink)
                    c.setLineWidth(dual.width)
                    for x in [seam.minX, seam.maxX] {
                        c.strokeLineSegments(between: [CGPoint(x: x, y: seam.minY), CGPoint(x: x, y: seam.maxY)])
                    }
                }
                if dual.feather > 0 {
                    let f = CGFloat(dual.feather)
                    let clear = "#00000000".ink
                    let shade = "#64000000".ink
                    if let gradient = CGGradient(
                        colorsSpace: Raster.rgb, colors: [clear, shade] as CFArray, locations: [0, 1])
                    {
                        for (x, dx) in [(seam.minX, f), (seam.maxX, -f)] {
                            c.saved {
                                c.clip(to: CGRect(x: min(x, x + dx), y: seam.minY, width: f, height: seam.height))
                                c.drawLinearGradient(
                                    gradient, start: CGPoint(x: x, y: 0), end: CGPoint(x: x + dx, y: 0), options: [])
                            }
                        }
                    }
                }
            }
        }
        if includeCaptions { drawMeme(c) }
    }
    func drawMeme(_ c: CGContext) {
        if let meme = doc.meme {
            for (index, box) in doc.memeRects.enumerated() {
                let opacity = filmInk[index]?.body ?? 1
                if opacity == 0 { continue }
                c.saved {
                    if opacity < 1 { c.setAlpha(opacity); c.beginTransparencyLayer(auxiliaryInfo: nil) }
                    filmInk[index]?.position(box, in: c)
                    c.fill(box, color: "#cd000000".ink)
                    Lettering.label(
                        meme[index].uppercased(), in: box, size: box.height * 0.59, color: "#ffffffff", context: c,
                        ink: filmInk[index])
                    if opacity < 1 { c.endTransparencyLayer() }
                }
            }
        }
    }
    func filtered(_ image: CGImage, ref: AssetRef?, recipe: Adjustments) -> CGImage {
        // The canvas already rasterizes the background at its display size.
        // Neutral images can go straight to Quartz without a Core Image pass.
        if recipe == Adjustments() { return image }
        let limit = interactive ? min(1280, max(768, previewEdge)) : previewEdge
        return Filters.shared.image(
            image, key: interactive || !cacheEffects ? nil : ref.flatMap { sources.values[$0]?.version ?? $0.asset }, recipe: recipe, maxEdge: limit, transient: !cacheEffects)
    }
    private func drawMedia(_ e: Element, _ target: Selection, _ c: CGContext) {
        let m = e.media
        guard let image = frames[e.id] ?? sources[m.ref] else { return }
        c.saved {
            c.concatenate(e.pose.transform)
            c.setAlpha(e.pose.opacity)
            let img =
                m.video == nil ? filtered(image, ref: m.ref, recipe: compare == target ? .init() : m.settings) : image
            c.picture(img, in: e.localRect, flipX: m.flip_h, flipY: m.flip_v)
        }
    }
    func drawLayer(_ e: Element, _ index: Int, _ c: CGContext) {
        if e.kind == .media {
            drawMedia(e, .layer(e.id), c)
            return
        }
        c.saved {
            let panel: Int? = e.kind == .redaction ? e.mask.panel : (e.kind == .lines ? e.lines.panel : nil)
            if let panel, let page = doc.page, page.panels.indices.contains(panel) { c.clip(page.path(panel)) }
            let opacity = e.pose.opacity * filmOpacity
            c.setAlpha(opacity)
            if e.kind == .redaction {
                redact(e, index, c)
                return
            }
            if let filmEntrance { filmEntrance.position(e.bounds, in: c) }
            c.concatenate(e.pose.transform)
            if opacity < 1 { c.beginTransparencyLayer(auxiliaryInfo: nil) }
            switch e.content {
            case .bubble(let b): drawBalloon(b, hide: e.id == editing ? lobe : nil, c)
            case .lines(let s): drawLines(s, c)
            default: break
            }
            if opacity < 1 { c.endTransparencyLayer() }
        }
    }
    private func redact(_ e: Element, _ index: Int, _ c: CGContext) {
        let box = e.bounds.intersection(doc.rect)
        guard !box.isEmpty else { return }
        let mask = e.mask
        let unit = box.size.short * CGFloat(mask.intensity) / 100
        let sample = box.padded(max(2, unit * 0.42)).intersection(doc.rect)
        let k = min(1, max(0.05, scale))
        let blocks = mask.mode == "pixelate"
        let cache = RenderCache.shared.masks, key = e.id.uuidString as NSString
        let inputs: RenderCache.Inputs?
        if cacheEffects, !interactive, compare == .none, filmInk.isEmpty, frames.isEmpty, doc.videos.isEmpty,
           sources.values.values.allSatisfy({ $0.version != nil }) {
            inputs = RenderCache.Inputs(base: doc.base, dual: doc.dual, page: doc.page,
                media: doc.layers.prefix(index).filter { $0.kind == .media && $0.pose.visible },
                versions: sources.values.compactMapValues(\.version), rect: doc.rect, mask: e, scale: scale,
                edge: previewEdge, sample: sample, meme: doc.meme)
        } else { inputs = nil }
        let result: CGImage
        if let inputs, let hit = cache.object(forKey: key), hit.inputs == inputs {
            result = hit.image
        } else if let image = sampledMask(sample, index, k, unit, blocks) {
            result = image
            if let inputs, image.height * image.bytesPerRow <= cache.totalCostLimit {
                cache.setObject(.init(inputs, image), forKey: key, cost: image.height * image.bytesPerRow)
            }
        } else {
            c.fill(box, color: "#ff000000".ink)
            return
        }
        var t = e.pose.transform
        c.clip(CGPath(rect: e.localRect, transform: &t))
        if blocks { c.interpolationQuality = .none }
        c.picture(result, in: sample)
    }
    private func sampledMask(_ sample: CGRect, _ index: Int, _ k: CGFloat, _ unit: CGFloat, _ blocks: Bool) -> CGImage? {
        // Re-render the source inside the mask. Never recursively sample another mask.
        guard
            let image = try? Raster.make(
                sample.size.scaled(k),
                draw: { src in
                    src.scaleBy(x: CGFloat(src.width) / sample.width, y: CGFloat(src.height) / sample.height)
                    src.translateBy(x: -sample.minX, y: -sample.minY)
                    drawBackground(src)
                    for item in doc.layers.prefix(index) where item.kind == .media && item.pose.visible {
                        drawMedia(item, .layer(item.id), src)
                    }
                })
        else {
            return nil
        }
        return Filters.shared.image(
            image, key: nil, recipe: .init(), pixel: blocks ? max(2, k * unit * 0.21) : 0,
            blur: blocks ? 0 : max(1, k * unit * 0.13), transient: !cacheEffects)
    }
    private func drawBalloon(_ b: Balloon, hide: Int?, _ c: CGContext) {
        let shadow = b.shadow
        let textOnly = b.style == "text" || b.style == "caption"
        let path = BalloonPaths.shared.outline(b)
        func shadowOn() {
            if shadow.enabled {
                let off = CGSize(width: CGFloat(shadow.offset_x) * scale, height: CGFloat(shadow.offset_y) * scale)
                c.setShadow(
                    offset: off, blur: CGFloat(shadow.blur) * scale,
                    color: shadow.color.ink.copy(alpha: CGFloat(shadow.opacity) / 100))
            }
        }
        if b.tailed { accents(b, path, c) }
        if !textOnly || !b.line_bars {
            c.saved {
                if !textOnly { shadowOn() }
                c.paint(path, fill: b.fill.ink)
            }
        }
        if let ref = b.inset, let image = sources[ref] {
            let r = b.rect
            let box = r.insetBy(
                dx: r.width * CGFloat(b.inset_spacing) / 200, dy: r.height * CGFloat(b.inset_spacing) / 200)
            let center =
                box.center + CGPoint(x: CGFloat(b.inset_dx) * r.width / 100, y: CGFloat(b.inset_dy) * r.height / 100)
            let pixels = sources.values[ref]?.originalSize ?? image.size
            let target = CGRect(
                center: center, size: pixels.scaled(pixels.cover(box.size) * CGFloat(b.inset_zoom) / 100))
            let clip = BalloonPaths.shared.body(b.style, box, seed: b.ink_seed)
            c.saved {
                c.clip(path)
                c.clip(clip)
                c.setAlpha(CGFloat(b.inset_opacity) / 100)
                c.picture(image, in: target)
                if b.inset_blur > 0 {
                    let n = min(24, b.inset_blur * 2)
                    let spread = min(box.size.short * 0.45, CGFloat(b.inset_blur) * max(1, box.size.short / 180))
                    for i in 0..<n {
                        c.setAlpha(0.8 * (1 - CGFloat(i) / CGFloat(n)))
                        let width = spread * (1 - CGFloat(i) / CGFloat(n)) * 2
                        c.paint(clip, stroke: b.fill.ink, width: width)
                    }
                }
            }
        }
        if !textOnly && b.border_width > 0 {
            c.paint(path, stroke: b.border.ink, width: b.border_width)
        }
        c.saved {
            if textOnly { shadowOn() }
            Lettering.draw(b, in: c, hideLobe: hide, reveal: filmInk)
        }
    }
    private func accents(_ b: Balloon, _ path: CGPath, _ c: CGContext) {
        guard !b.accents.isEmpty else { return }
        let r = b.rect
        let strength = CGFloat(b.accent_amount) / 100
        let k = r.size.short * (0.07 + 0.13 * strength)
        let color = b.border.ink
        if b.accents.contains("halftone") {
            c.saved {
                c.translateBy(x: k * 0.6, y: k * 0.65)
                c.clip(path)
                let dots = CGMutablePath()
                let step = max(1, r.size.long / 52, k * 0.32)
                for y in stride(from: r.minY, through: r.maxY, by: step) {
                    for x in stride(from: r.minX, through: r.maxX, by: step) {
                        dots.addPath(.circle(CGPoint(x: x, y: y), step * (0.12 + 0.27 * strength)))
                    }
                }
                c.paint(dots, fill: color)
            }
        }
        if b.accents.contains("ticks") {
            let marks = CGMutablePath()
            for side: CGFloat in [-1, 1] {
                for i in 0..<4 {
                    let a = CGFloat(i) * 0.24 - 0.82
                    let v = CGPoint(x: side * cos(a), y: sin(a))
                    let p = r.center + CGPoint(x: r.width * v.x, y: r.height * v.y) * 0.53
                    marks.move(to: p)
                    marks.addLine(to: p + v * (k * (i % 2 == 0 ? 1.2 : 0.75)))
                }
            }
            c.paint(marks, stroke: color, width: max(1, k * 0.13))
        }
        if b.accents.contains("impact") {
            let box = CGRect(center: r.relative(.init(x: 0.88, y: 0.1)), size: .init(width: k * 2.7, height: k * 2.6))
            c.paint(BalloonPaths.shared.body("explode", box), fill: "#ffffca32".ink, stroke: color, width: k * 0.1)
        }
        if b.accents.contains("puffs") {
            for i in 0..<3 {
                let point = r.relative(.init(x: 0.12, y: 0.2)) - CGPoint(x: 0.63, y: 0.5) * (CGFloat(i) * k)
                c.paint(
                    .circle(point, k * (0.67 - CGFloat(i) * 0.16)), fill: b.fill.ink, stroke: color, width: k * 0.09)
            }
        }
        if b.accents.contains("bolt") {
            let p = CGMutablePath()
            let o = r.relative(.init(x: 0.2, y: 0.13))
            let pts: [CGPoint] = [
                .init(x: 0, y: 0), .init(x: -0.4, y: -1), .init(x: 0.1, y: -1), .init(x: -0.3, y: -2),
                .init(x: 0.5, y: -2.2), .init(x: 0.65, y: -0.6), .init(x: 0.12, y: -0.6),
            ]
            p.addLines(between: pts.map { o + $0 * k })
            p.closeSubpath()
            c.paint(p, fill: "#ffffcc28".ink, stroke: color, width: k * 0.09)
        }
    }
    private func drawLines(_ s: SpeedLines, _ c: CGContext) {
        c.clip(to: s.frame)
        let key = "\(s.frame)|\(s.focus)|\(s.kind)|\(s.density)|\(s.thickness)|\(s.inner)|\(s.seed)" as NSString
        if let hit = RenderCache.shared.lines.object(forKey: key) {
            c.paint(hit, fill: s.color.ink)
            return
        }
        let path = CGMutablePath()
        let f = s.focus
        let box = s.frame
        let burst = s.kind == "burst"
        let n = burst ? max(4, s.density / 4) : s.density
        func noise(_ i: Int) -> CGFloat {
            let v = sin(CGFloat(s.seed) * 12.9898 + CGFloat(i) * 78.233) * 43758.5453
            return v - floor(v)
        }
        for i in 0..<n {
            let start: CGPoint
            let end: CGPoint
            let normal: CGPoint
            let fraction = CGFloat(s.inner) / 100 * (0.94 + 0.13 * noise(i + 991))
            if s.kind == "streak" {
                let x = i % 2 == 0 ? box.minX : box.maxX
                let y = box.minY + box.height * noise(i + 27)
                end = .init(x: x, y: y)
                start = .init(x: x + (f.x - x) * (1 - fraction) * (0.5 + noise(i + 204) * 0.5), y: y)
                normal = .init(x: 0, y: 1)
            } else {
                let a = 2 * CGFloat.pi * (CGFloat(i) + (noise(i) - 0.5) * 0.45) / CGFloat(n)
                let u = CGPoint(x: cos(a), y: sin(a))
                let tx = abs(u.x) < 1e-8 ? CGFloat.infinity : ((u.x > 0 ? box.maxX : box.minX) - f.x) / u.x
                let ty = abs(u.y) < 1e-8 ? CGFloat.infinity : ((u.y > 0 ? box.maxY : box.minY) - f.y) / u.y
                let distance = min(tx, ty)
                if distance < 4 { continue }
                start = f + u * (distance * fraction)
                end = f + u * distance
                normal = .init(x: -u.y, y: u.x)
            }
            let half = normal * (s.thickness * (burst ? 1.6 : 0.5) * (0.55 + noise(i + 313) * 0.7))
            let mid = (start + end) * 0.5
            path.move(to: end + half)
            path.addQuadCurve(to: start, control: mid + half * 0.36)
            path.addQuadCurve(to: end - half, control: mid - half * 0.36)
            path.closeSubpath()
        }
        RenderCache.shared.lines.setObject(path, forKey: key)
        c.paint(path, fill: s.color.ink)
    }
}

/// A plain still's backing store is independent of all ordinary layers. Its
/// original source stays available for zoom, editing, sampling and output.
struct CanvasBackground: Equatable {
    let page: UUID
    let rect: CGRect
    let base: Element
    let scale: CGFloat
    init?(_ page: PublicationPage, scale: CGFloat) {
        let art = page.artwork
        guard art.page == nil, art.dual == nil, art.meme == nil, let base = art.base,
            base.pose.visible, base.media.image != nil
        else { return nil }
        let size = art.rect.size.scaled(scale)
        guard size.safe, size.width * size.height * 4 <= 10 * 1024 * 1024 else { return nil }
        self.page = page.id
        self.base = base
        self.rect = art.rect
        self.scale = scale
    }
    func render(_ source: SourceImage) throws -> CGImage {
        guard let ref = base.ref, !source.previewOnly else { throw StudioError("缺少底图") }
        var canvas = Artwork()
        canvas.rect = rect
        canvas.base = base
        let edge = Int((rect.size.long * scale).bounded(512, 4096))
        return try Renderer(
            doc: canvas, sources: .init(values: [ref: source]), previewEdge: edge,
            scale: scale
        ).backgroundImage()
    }
}

extension Renderer {
    func backgroundImage() throws -> CGImage {
        try Raster.make(doc.rect.size.scaled(scale)) { bg in
            bg.scaleBy(x: CGFloat(bg.width) / doc.rect.width, y: CGFloat(bg.height) / doc.rect.height)
            bg.translateBy(x: -doc.rect.minX, y: -doc.rect.minY)
            drawBackground(bg)
        }
    }
}
