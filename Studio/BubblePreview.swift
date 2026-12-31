import AppKit
import QuartzCore

/// The parent draws everything below the first moving layer once. Interleave
/// stationary and moving surfaces in document order, never above the guides.
@MainActor final class InteractiveLayerPreview: NSView {
    private struct Band {
        let indices: Range<Int>
        let moving: Bool
        let layer = CALayer()
        var origin = CGPoint.zero
        var anchor = CGPoint.zero
    }
    let index: Int
    let ids: Set<UUID>
    private var bands = [Band]()
    private let retina: CGFloat
    private let zoom: CGFloat
    private let pageOrigin: CGPoint
    private let edge: Int
    private var density: CGFloat { zoom * retina }
    private var baked: Element?
    private var offset = CGPoint.zero
    private let translating: Bool
    #if DEBUG
        var order: [Range<Int>] { bands.map(\.indices) }
    #endif

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init?(canvas: StudioCanvas, ids: Set<UUID>, translating: Bool) {
        let doc = canvas.studio.doc
        let area = canvas.artwork.intersection(canvas.bounds)
        guard !area.isEmpty, let first = doc.layers.firstIndex(where: { ids.contains($0.id) }),
              ids.count == 1 || translating else { return nil }
        self.index = first
        self.ids = ids
        self.translating = translating
        retina = canvas.window?.backingScaleFactor ?? 2
        zoom = canvas.scale
        pageOrigin = canvas.origin - area.origin
        edge = Int((canvas.artwork.size.long * retina).bounded(512, 4096))
        super.init(frame: area)
        setAccessibilityElement(false)
        wantsLayer = true
        guard let layer else { return nil }
        layer.masksToBounds = true
        var i = first
        var pixels = 0
        var movingMedia = false
        while i < doc.layers.count {
            let start = i
            let moving = ids.contains(doc.layers[i].id)
            repeat {
                let item = doc.layers[i]
                if moving && item.kind == .bubble && !item.bubble.usesNewLayout && !item.bubble.fit_display.isEmpty {
                    let b = item.bubble
                    for (lobe, box) in b.textBoxes.enumerated() {
                        let run = Lettering.layout(b, b.string(lobe), in: box)
                        if run.width > box.width + 1 || run.height > box.height + 1 { return nil }
                    }
                }
                if moving && item.kind == .media { movingMedia = true }
                // A mask samples media below it in page coordinates. Do not
                // translate a baked mask or leave stale pixels above moving media.
                if item.kind == .redaction && (movingMedia || (moving && ids.count > 1)) { return nil }
                if moving && item.kind == .lines && item.lines.panel != nil { return nil }
                i += 1
            } while i < doc.layers.count && ids.contains(doc.layers[i].id) == moving
            guard bands.count < 8 else { return nil }
            var band = Band(indices: start..<i, moving: moving)
            band.layer.anchorPoint = .zero
            band.layer.contentsScale = retina
            if !moving || (translating && doc.layers[start].kind != .redaction) {
                let items = doc.layers[start..<i].filter { $0.pose.visible }
                if items.isEmpty { continue }
                let box = moving ? items.reduce(CGRect.null) { $0.union($1.visualBounds) }
                    : CGRect(origin: pageOrigin * (-1 / zoom), size: area.size.scaled(1 / zoom))
                let region = box.padded(2 / density).applying(.init(scaleX: density, y: density)).integral
                guard Self.fits(region.size) else { return nil }
                pixels += Int(region.width * region.height)
                guard pixels <= 12_582_912 else { return nil }
                let renderer = makeRenderer(canvas.studio)
                guard let image = try? Raster.make(region.size, draw: { c in
                    c.translateBy(x: -region.minX, y: -region.minY)
                    c.scaleBy(x: density, y: density)
                    for j in start..<i where doc.layers[j].pose.visible { renderer.drawLayer(doc.layers[j], j, c) }
                }) else { return nil }
                band.layer.contents = image
                band.layer.bounds = CGRect(origin: .zero, size: image.size.scaled(1 / retina))
                band.origin = pageOrigin + region.origin * (1 / retina)
                band.anchor = doc.layers[start].pose.pos
                band.layer.position = band.origin
            }
            layer.addSublayer(band.layer)
            bands.append(band)
        }
    }
    required init?(coder: NSCoder) { nil }

    private func makeRenderer(_ studio: Studio) -> Renderer {
        Renderer(doc: studio.doc, sources: studio.sources, frames: studio.player.frames,
                 previewEdge: edge, interactive: true, scale: density)
    }

    private static func fits(_ size: CGSize) -> Bool {
        size.safe && size.long <= 8192 && size.width * size.height <= 8_388_608
    }

    func update(_ studio: Studio) -> Bool {
        let doc = studio.doc
        for band in bands where band.moving {
            let i = band.indices.lowerBound
            let item = doc.layers[i]
            if translating && item.kind != .redaction {
                band.layer.position = band.origin + (item.pose.pos - band.anchor) * zoom
                continue
            }
            // Masks must sample their new position. For other single-layer
            // changes keep geometry local so rotation does not rerasterize.
            var local = item
            if item.kind != .redaction { local.pose.pos = .zero }
            let shadow = item.bubble.shadow
            let rotate = item.kind == .bubble && !(shadow.enabled && (shadow.offset_x != 0 || shadow.offset_y != 0))
                && item.pose.matrix == [1, 0, 0, 1, 0, 0]
            if rotate { local.pose.rotation = 0 }
            var delta = CGAffineTransform(translationX: item.pose.pos.x - local.pose.pos.x,
                                          y: item.pose.pos.y - local.pose.pos.y)
            if item.kind == .media {
                let original = baked?.media.size ?? item.media.size
                local.media.size = original
                local.pose = Pose()
                local.pose.opacity = item.pose.opacity
                delta = item.pose.transform.scaledBy(x: item.media.size.width / original.width,
                                                     y: item.media.size.height / original.height)
            }
            if rotate {
                let pivot = item.pose.origin
                delta = delta.translatedBy(x: pivot.x, y: pivot.y).rotated(by: item.pose.rotation * .pi / 180)
                    .translatedBy(x: -pivot.x, y: -pivot.y)
            }
            if baked != local {
                let region = local.visualBounds.padded(2 / density)
                    .applying(.init(scaleX: density, y: density)).integral
                guard Self.fits(region.size) else { return false }
                let renderer = makeRenderer(studio)
                guard let image = try? Raster.make(region.size, draw: { c in
                    c.translateBy(x: -region.minX, y: -region.minY)
                    c.scaleBy(x: density, y: density)
                    renderer.drawLayer(local, i, c)
                }) else { return false }
                offset = region.origin * (1 / density)
                band.layer.bounds = CGRect(origin: .zero, size: image.size.scaled(1 / retina))
                band.layer.contents = image
                baked = local
            }
            band.layer.position = pageOrigin + offset.applying(delta) * zoom
            band.layer.setAffineTransform(CGAffineTransform(a: delta.a, b: delta.b, c: delta.c, d: delta.d, tx: 0, ty: 0))
        }
        return true
    }
}

/// A panel crop changes only the picture rectangle. Keep the page mask,
/// border and all foreground artwork stationary, including split panels.
@MainActor final class PanelPreview: NSView {
    let index: Int
    private let image = CALayer()
    private let blur = CALayer()
    private let pixels: CGSize
    private let origin: CGPoint
    private let zoom: CGFloat
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init?(canvas: StudioCanvas, index: Int) {
        let studio = canvas.studio
        let doc = studio.doc
        guard let page = doc.page, page.panels.indices.contains(index),
              let ref = page.panels[index].image, let source = studio.sources.values[ref],
              !doc.layers.contains(where: { $0.kind == .redaction && $0.pose.visible }) else { return nil }
        let panel = page.panels[index]
        let area = canvas.screen(page.path(index).boundingBoxOfPath).padded(2).intersection(canvas.bounds)
        let retina = canvas.window?.backingScaleFactor ?? 2
        let size = area.size.scaled(retina)
        guard !area.isEmpty, size.safe, size.width * size.height <= 8_388_608 else { return nil }
        self.index = index
        pixels = source.originalSize
        zoom = canvas.scale
        origin = canvas.origin - area.origin
        super.init(frame: area)
        setAccessibilityElement(false)
        wantsLayer = true
        guard let layer else { return nil }
        let crop = CALayer()
        crop.frame = bounds
        crop.backgroundColor = page.style.empty_color.ink
        var transform = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: zoom, y: zoom)
        let path = page.path(index).copy(using: &transform)
        let mask = CAShapeLayer()
        mask.path = path
        mask.frame = bounds
        layer.mask = mask
        layer.addSublayer(crop)
        let renderer = Renderer(doc: doc, sources: studio.sources, frames: studio.player.frames,
                                previewEdge: min(4096, Int(canvas.artwork.size.long * retina)), scale: zoom * retina)
        let filtered = renderer.filtered(source.image, ref: ref, recipe: panel.settings)
        if page.style.image_background == "blur" {
            blur.contents = Filters.shared.image(filtered, key: (source.version ?? ref.asset) + "bg\(panel.settings)",
                                                recipe: .init(), maxEdge: 600, blur: filtered.size.short * 0.035)
            blur.frame = panel.target(pixels, cover: true).padded(2).applying(transform)
            crop.addSublayer(blur)
        }
        image.contents = filtered
        crop.addSublayer(image)
        let border = CAShapeLayer()
        border.path = path
        border.frame = bounds
        border.fillColor = nil
        border.strokeColor = page.style.border_color.ink
        border.lineWidth = 2 * zoom * (page.split ? CGFloat(page.layout.split_border) : page.style.border_width)
        crop.addSublayer(border)
        guard let overlay = try? Raster.make(size, draw: { c in
            c.scaleBy(x: retina, y: retina)
            c.concatenate(transform)
            for (i, item) in doc.layers.enumerated() where item.pose.visible { renderer.drawLayer(item, i, c) }
        }) else { return nil }
        let foreground = CALayer()
        foreground.frame = bounds
        foreground.contents = overlay
        layer.addSublayer(foreground)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ panel: Panel) {
        let target = panel.target(pixels)
        image.frame = CGRect(origin: origin + target.origin * zoom, size: target.size.scaled(zoom))
        blur.isHidden = panel.crop[0] >= 0.9999
    }
}
