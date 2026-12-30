import AppKit
import QuartzCore

/// A gesture owns two transparent layers above the stationary part of the
/// canvas. Capture higher layers once so the moving bubble keeps its z-order.
@MainActor final class BubblePreview: NSView {
    let index: Int
    let id: UUID
    private let sprite = CALayer()
    private var baked: Element?
    private var offset = CGPoint.zero
    private let retina: CGFloat
    private let zoom: CGFloat
    private let pageOrigin: CGPoint
    private let edge: Int
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init?(canvas: StudioCanvas, index: Int) {
        let doc = canvas.studio.doc
        let area = canvas.artwork.intersection(canvas.bounds)
        guard !area.isEmpty else { return nil }
        self.index = index
        id = doc.layers[index].id
        retina = canvas.window?.backingScaleFactor ?? 2
        zoom = canvas.scale
        pageOrigin = canvas.origin - area.origin
        edge = Int((canvas.artwork.size.long * retina).bounded(512, 4096))
        super.init(frame: area)
        setAccessibilityElement(false)
        wantsLayer = true
        guard let layer else { return nil }
        layer.masksToBounds = true
        sprite.anchorPoint = .zero
        layer.addSublayer(sprite)
        let above = doc.layers.indices.suffix(from: index + 1)
        if above.contains(where: { doc.layers[$0].pose.visible }) {
            let pixels = area.size.scaled(retina)
            guard Self.fits(pixels) else { return nil }
            let renderer = Renderer(doc: doc, sources: canvas.studio.sources, previewEdge: edge,
                                    interactive: true, scale: zoom * retina)
            guard let image = try? Raster.make(pixels, draw: { c in
                c.scaleBy(x: retina, y: retina)
                c.translateBy(x: pageOrigin.x, y: pageOrigin.y)
                c.scaleBy(x: zoom, y: zoom)
                for i in above where doc.layers[i].pose.visible { renderer.drawLayer(doc.layers[i], i, c) }
            }) else { return nil }
            let foreground = CALayer()
            foreground.contentsScale = retina
            foreground.frame = bounds
            foreground.contents = image
            layer.addSublayer(foreground)
        }
    }
    required init?(coder: NSCoder) { nil }

    // Very high magnification or a distant tail can produce a surface much
    // larger than the viewport. Keep the original clipped drawing path then.
    private static func fits(_ size: CGSize) -> Bool {
        size.safe && size.long <= 8192 && size.width * size.height <= 8_388_608
    }

    func update(_ item: Element, studio: Studio) -> Bool {
        var local = item
        local.pose.pos = .zero
        // Off-axis shadows are defined in screen coordinates. Bake their
        // orientation to keep the shadow stationary when the bubble turns.
        let shadow = item.bubble.shadow
        let rotate = !(shadow.enabled && (shadow.offset_x != 0 || shadow.offset_y != 0))
            && item.pose.matrix == [1, 0, 0, 1, 0, 0]
        if rotate { local.pose.rotation = 0 }
        let position = item.pose.pos
        var delta = CGAffineTransform(translationX: position.x, y: position.y)
        if rotate {
            let pivot = item.pose.origin
            delta = delta.translatedBy(x: pivot.x, y: pivot.y).rotated(by: item.pose.rotation * .pi / 180)
                .translatedBy(x: -pivot.x, y: -pivot.y)
        }
        if local != baked {
            let density = zoom * retina
            // Legacy fitted lines can extend beyond the balloon's shape.
            // Keep the original drawing path for an unbounded text run.
            let bubble = local.bubble
            if !bubble.usesNewLayout && !bubble.fit_display.isEmpty {
                for (i, box) in bubble.textBoxes.enumerated() {
                    let layout = Lettering.layout(bubble, bubble.string(i), in: box)
                    if layout.width > box.width + 1 || layout.height > box.height + 1 { return false }
                }
            }
            let region = local.visualBounds.padded(2 / density)
                .applying(CGAffineTransform(scaleX: density, y: density)).integral
            guard Self.fits(region.size) else { return false }
            let renderer = Renderer(doc: studio.doc, sources: studio.sources, previewEdge: edge,
                                    interactive: true, scale: density)
            guard let image = try? Raster.make(region.size, draw: { c in
                c.translateBy(x: -region.minX, y: -region.minY)
                c.scaleBy(x: density, y: density)
                renderer.drawLayer(local, index, c)
            }) else { return false }
            offset = region.origin * (1 / density)
            sprite.contentsScale = retina
            sprite.bounds = CGRect(origin: .zero, size: region.size.scaled(1 / retina))
            sprite.contents = image
            baked = local
        }
        sprite.position = pageOrigin + offset.applying(delta) * zoom
        sprite.setAffineTransform(CGAffineTransform(a: delta.a, b: delta.b, c: delta.c, d: delta.d, tx: 0, ty: 0))
        return true
    }
}
