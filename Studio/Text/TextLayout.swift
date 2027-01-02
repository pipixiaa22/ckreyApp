import AppKit
import CoreText

/// Everything that affects shaping, in unscaled layer coordinates. Geometry
/// unrelated to text (the tail, rotation and screen zoom) is not a cache key.
struct LayoutRequest: Hashable {
    let text: String
    let lobe: Int
    let runs: [TextRun]
    let box: CGRect
    let family: String
    let size: CGFloat
    let bold, italic: Bool
    let color: String
    let outline: String
    let stroke: CGFloat
    let halo: Bool
    let caps, alignment: Int
    let tracking, spacing: CGFloat
    let options: LayoutOptions
    let catalogVersion: Int
    let allowFit: Bool

    init(_ b: Balloon, lobe: Int, box: CGRect? = nil, allowFit: Bool = true) {
        self.lobe = lobe
        text = b.string(lobe)
        runs = b.runs.filter { $0.lobe == lobe }
        self.box = box ?? b.textBoxes[lobe]
        family = b.family
        size = CGFloat(b.font_pt)
        bold = b.bold
        italic = b.italic
        color = b.text_color
        outline = b.style == "caption" ? b.border : b.outline
        stroke = b.style == "caption" ? b.border_width : b.text_outline_width
        halo = b.text_halo
        caps = b.capitalization
        alignment = b.text_alignment
        tracking = b.letter_spacing
        spacing = b.line_spacing
        options = b.layoutOptions ?? LayoutOptions(size: b.font_pt)
        catalogVersion = TextLayoutCache.shared.version
        self.allowFit = allowFit
    }
    var vertical: Bool { options.direction == .verticalRL }
    var minimum: CGFloat { min(options.minimumSize, size) }
    func actual(_ style: InlineStyle, factor: CGFloat) -> CGFloat {
        max(minimum, (style.size ?? size) * factor)
    }
    func outlineWidth(_ pointSize: CGFloat) -> CGFloat { max(stroke, halo ? pointSize * 0.045 : 0) }
}

struct TextCell {
    let source: NSRange
    let box: CGRect
    let size: CGFloat
    let horizontalPair: Bool
}

struct GlyphPlacement {
    let face: CTLine
    let border: CTLine?
    let transform: CGAffineTransform
    let ink: CGRect
    let source: NSRange

    func draw(_ c: CGContext, tint: String? = nil) {
        c.saved {
            c.concatenate(transform)
            c.textMatrix = .identity
            if let border {
                c.textPosition = .zero
                CTLineDraw(border, c)
                c.setShadow(offset: .zero, blur: 0, color: nil)
            }
            c.textPosition = .zero
            if let tint {
                FilmInk.colored(tint, bounds: ink.applying(transform.inverted()), in: c) { CTLineDraw(face, c) }
            } else {
                CTLineDraw(face, c)
            }
        }
    }
}

struct ComposedLine {
    let source: NSRange
    let rect: CGRect
    let glyphs: [GlyphPlacement]
    let cells: [TextCell]
}

final class LayoutResult {
    let lines: [ComposedLine]
    let bodySize: CGFloat
    let factor: CGFloat
    let overflow: Bool
    let relaxedBreak: Bool
    let ink: CGRect
    let required: CGSize
    let vertical: Bool
    let empty: Bool
    init(
        lines: [ComposedLine], request: LayoutRequest, factor: CGFloat,
        required: CGSize, ink: CGRect, relaxed: Bool
    ) {
        self.lines = lines
        bodySize = request.size * factor
        self.factor = factor
        self.required = required
        self.ink = ink
        vertical = request.vertical
        empty = request.text.isEmpty
        relaxedBreak = relaxed
        let box = request.box.padded(0.001)
        overflow =
            !empty
            && (required.width > box.width || required.height > box.height || (!ink.isNull && !box.contains(ink)))
    }
    var fits: Bool { !overflow && !relaxedBreak }
    func sizes(in selection: NSRange?) -> ClosedRange<CGFloat>? {
        guard !empty else { return nil }
        guard let selection, selection.length > 0 else { return bodySize...bodySize }
        let sizes = lines.flatMap(\.cells).filter { NSIntersectionRange(selection, $0.source).length > 0 }.map(\.size)
        guard let low = sizes.min(), let high = sizes.max() else { return bodySize...bodySize }
        return low...high
    }

    /// Geometry for caret placement and the candidate window uses the same
    /// source ranges as the glyphs. A one-to-many case mapping remains atomic.
    func index(at point: CGPoint) -> Int {
        guard let line = lines.min(by: { distance(point, $0.rect) < distance(point, $1.rect) }) else { return 0 }
        guard let nearest = line.cells.min(by: { distance(point, $0.box) < distance(point, $1.box) }) else {
            return line.source.location
        }
        let trailing = vertical && !nearest.horizontalPair ? point.y > nearest.box.midY : point.x > nearest.box.midX
        return trailing ? NSMaxRange(nearest.source) : nearest.source.location
    }
    private func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(0, r.minX - p.x, p.x - r.maxX)
        let dy = max(0, r.minY - p.y, p.y - r.maxY)
        return dx * dx + dy * dy
    }
    func caret(_ index: Int) -> CGRect {
        guard let line = lines.last(where: { $0.source.location <= index }) ?? lines.first else { return .zero }
        let cell = line.cells.first { NSMaxRange($0.source) > index }
        let box = cell?.box ?? line.cells.last?.box ?? line.rect
        if vertical && cell?.horizontalPair != true {
            return CGRect(
                x: box.minX, y: cell == nil && !line.cells.isEmpty ? box.maxY : box.minY,
                width: max(1, box.width), height: 1)
        }
        return CGRect(
            x: cell == nil && !line.cells.isEmpty ? box.maxX : box.minX,
            y: box.minY, width: 1, height: max(1, box.height))
    }
    func selectionRects(_ range: NSRange) -> [CGRect] {
        lines.flatMap(\.cells).compactMap { NSIntersectionRange(range, $0.source).length == 0 ? nil : $0.box }
    }
    func draw(_ b: Balloon, in c: CGContext, reveal: FilmInk? = nil) {
        for line in lines {
            if b.style == "text" && b.line_bars {
                let pad = bodySize * 0.16
                let rect = line.rect.insetBy(dx: -pad, dy: -pad * 0.4)
                c.paint(
                    CGPath(roundedRect: rect, cornerWidth: pad, cornerHeight: pad, transform: nil), fill: b.fill.ink)
            }
            for glyph in line.glyphs {
                let opacity = reveal?.alpha(glyph.source.location) ?? 1
                let tint = reveal?.tint(glyph.source.location)
                if opacity == 1 { glyph.draw(c, tint: tint) }
                else if opacity > 0 {
                    c.saved {
                        c.setAlpha(opacity)
                        c.beginTransparencyLayer(auxiliaryInfo: nil)
                        glyph.draw(c, tint: tint)
                        c.endTransparencyLayer()
                    }
                }
            }
        }
    }
}

final class TextLayoutCache: @unchecked Sendable {
    static let shared = TextLayoutCache()
    private final class Key: NSObject {
        let request: LayoutRequest
        init(_ request: LayoutRequest) { self.request = request }
        override var hash: Int { request.hashValue }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return request == other.request && request.text.utf16.elementsEqual(other.request.text.utf16)
        }
    }
    private let cache = NSCache<Key, LayoutResult>()
    private let lock = NSLock()
    private var epoch = 0
    var version: Int { lock.withLock { epoch } }
    private init() {
        cache.countLimit = 320
        cache.totalCostLimit = 120_000
    }
    func invalidate() {
        lock.withLock { epoch &+= 1 }
        cache.removeAllObjects()
        Lettering.clearCache()
    }
    func resolve(_ request: LayoutRequest) -> LayoutResult {
        let key = Key(request)
        if let result = cache.object(forKey: key) { return result }
        let result = TextComposer(request).resolve()
        if !Task.isCancelled { cache.setObject(result, forKey: key, cost: max(1, request.text.utf16.count)) }
        return result
    }
}

extension Lettering {
    static func composed(_ b: Balloon, lobe: Int, allowFit: Bool = true) -> LayoutResult {
        TextLayoutCache.shared.resolve(LayoutRequest(b, lobe: lobe, allowFit: allowFit))
    }
    static func actualSizes(_ b: Balloon, lobe: Int, selection: NSRange? = nil) -> ClosedRange<CGFloat>? {
        guard b.textBoxes.indices.contains(lobe), !b.string(lobe).isEmpty else { return nil }
        if b.usesNewLayout { return composed(b, lobe: lobe).sizes(in: selection) }
        let sizes = layout(b, b.string(lobe), in: b.textBoxes[lobe]).lines.map(\.size)
        guard let small = sizes.min(), let large = sizes.max() else { return nil }
        return small...large
    }
}
