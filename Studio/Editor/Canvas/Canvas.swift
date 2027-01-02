import AppKit
import SwiftUI

struct CanvasHost: NSViewRepresentable {
    let studio: Studio
    let overlays: CanvasOverlays
    @Environment(\.studioReduceMotion) private var reduced
    func makeNSView(context: Context) -> StudioCanvas {
        let view = StudioCanvas(studio)
        view.overlays = overlays
        view.reducedMotion = reduced
        studio.canvas = view
        return view
    }
    func updateNSView(_ view: StudioCanvas, context: Context) {
        view.reducedMotion = reduced
        view.sync()
    }
}

// Keep selection changes off the artwork's backing store. The overlay is
// transparent to input and sits below the native inline text editor.
private final class CanvasGuides: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    // Move guides independently of the page. Only refresh this transparent
    // bitmap when the view leaves its margins or handle sizes would drift.
    private var proxy: CALayer?
    private let verticalSnap = CAShapeLayer()
    private let horizontalSnap = CAShapeLayer()
    var hasProxy: Bool { proxy != nil }
    private var capturedOrigin = CGPoint.zero
    private var capturedScale: CGFloat = 1
    private var capturedHandles: [Int]?
    private var capturedArea = CGRect.zero
    private var complete = false

    func updateSnapping(_ canvas: StudioCanvas, previous: [SnapGuide]) {
        guard let host = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for vertical in [true, false] {
            let old = previous.first { $0.vertical == vertical }
            let line = canvas.snapGuides.first { $0.vertical == vertical }
            guard old?.coordinate != line?.coordinate else { continue }
            let snapping = vertical ? verticalSnap : horizontalSnap
            guard let line else {
                snapping.removeAllAnimations()
                snapping.path = nil
                continue
            }
            if snapping.superlayer == nil { host.addSublayer(snapping) }
            snapping.frame = bounds
            snapping.contentsScale = window?.backingScaleFactor ?? 2
            snapping.lineWidth = 1 / snapping.contentsScale
            snapping.strokeColor = NSColor.systemPink.cgColor
            snapping.path = canvas.snapPath(line)
            if !canvas.reducedMotion {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.08
                snapping.add(fade, forKey: "snap")
            }
        }
    }

    func follow(_ canvas: StudioCanvas, displacement: CGPoint = .zero, reshape: Bool = false) {
        guard let host = layer else { return }
        let ratio = canvas.scale / capturedScale
        let top = canvas.origin + displacement + (capturedArea.origin - capturedOrigin) * ratio
        let covered = CGRect(origin: top, size: capturedArea.size.scaled(ratio))
        let studio = canvas.studio
        // Don't scale a cached eight-handle selection across the small-object thresholds.
        let handlesChanged = ratio != 1 && capturedHandles != nil
            && studio.current.map { ResizeHandles(canvas.handles($0)).visible } != capturedHandles
        if !reshape, !handlesChanged, let proxy, complete || covered.contains(bounds), (0.85...1.18).contains(ratio) {
            proxy.position = top
            proxy.setAffineTransform(CGAffineTransform(scaleX: ratio, y: ratio))
            return
        }

        var area = bounds.padded(160)
        complete = false
        if studio.doc.page == nil, studio.doc.dual == nil, studio.canEditOne,
           let item = studio.current, item.kind == .bubble {
            var extent = item.bounds
            for tip in item.bubble.tips { extent = extent.union(CGRect(origin: tip.applying(item.pose.transform), size: .zero)) }
            if let curve = item.bubble.bezier(at: studio.activeTail) {
                for p in [curve.root, curve.first, curve.second] {
                    extent = extent.union(CGRect(origin: p.applying(item.pose.transform), size: .zero))
                }
            }
            let box = canvas.screen(extent).padded(22).integral
            if box.width <= area.width, box.height <= area.height {
                area = box
                complete = true
            }
        }
        let retina = window?.backingScaleFactor ?? 2
        let pixels = area.size.scaled(retina)
        guard pixels.width * pixels.height <= 8_388_608,
              let image = try? Raster.make(pixels, draw: { c in
                  c.scaleBy(x: retina, y: retina)
                  c.translateBy(x: -area.minX, y: -area.minY)
                  canvas.guide(c, includeGesture: false)
              }) else { thaw(); return }
        let overlay = proxy ?? CALayer()
        if proxy == nil {
            overlay.anchorPoint = .zero
            overlay.contentsScale = retina
            host.insertSublayer(overlay, at: 0)
            proxy = overlay
            needsDisplay = true
        }
        capturedArea = area
        capturedOrigin = canvas.origin + displacement
        capturedScale = canvas.scale
        capturedHandles = studio.canEditOne ? studio.current.map { ResizeHandles(canvas.handles($0)).visible } : nil
        overlay.contents = image
        overlay.bounds = CGRect(origin: .zero, size: area.size)
        overlay.position = area.origin
        overlay.setAffineTransform(.identity)
    }

    func thaw() {
        proxy?.removeFromSuperlayer()
        proxy = nil
        capturedHandles = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard proxy == nil, let canvas = superview as? StudioCanvas, let c = NSGraphicsContext.current?.cgContext else { return }
        c.setLineWidth(1)
        c.setLineJoin(.round)
        canvas.guide(c)
    }
}

/// Opaque, input-transparent cover between the artwork and CanvasGuides.
/// Keep a bounded whole-page proxy: a viewport-only capture would expose
/// gaps when panning or zooming out. The static drawing path stays unchanged.
@MainActor private final class ViewportPreview: NSView {
    private let page = CALayer()
    #if DEBUG
        var pageFrame: CGRect { page.frame }
    #endif
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init?(_ canvas: StudioCanvas) {
        let studio = canvas.studio, doc = studio.doc
        let retina = canvas.window?.backingScaleFactor ?? 2
        let edge = min(3072, max(512, canvas.artwork.size.long * retina))
        let density = edge / doc.rect.size.long
        let size = doc.rect.size.scaled(density)
        let renderer = Renderer(doc: doc, sources: studio.sources, compare: studio.compare,
                                previewEdge: Int(edge), scale: density)
        guard let image = try? Raster.make(size, draw: { c in
            c.fill(CGRect(origin: .zero, size: size), color: NSColor.white.cgColor)
            c.scaleBy(x: CGFloat(c.width) / doc.rect.width, y: CGFloat(c.height) / doc.rect.height)
            c.translateBy(x: -doc.rect.minX, y: -doc.rect.minY)
            if let background = canvas.cachedBackground, canvas.cachedZoom == canvas.scale * retina {
                c.picture(background, in: doc.rect)
            } else {
                renderer.drawBackground(c)
            }
            for (index, item) in doc.layers.enumerated() where item.pose.visible {
                renderer.drawLayer(item, index, c)
            }
        }) else { return nil }
        super.init(frame: canvas.bounds)
        setAccessibilityElement(false)
        wantsLayer = true
        guard let layer else { return nil }
        layer.backgroundColor = canvas.workspaceColor
        layer.masksToBounds = true
        page.anchorPoint = .zero
        page.bounds = CGRect(origin: .zero, size: image.size)
        page.contents = image
        page.shadowPath = CGPath(rect: page.bounds, transform: nil)
        page.shadowOpacity = 0.18
        page.shadowRadius = 6 * retina
        page.shadowOffset = CGSize(width: 0, height: 3 * retina)
        layer.addSublayer(page)
    }
    required init?(coder: NSCoder) { nil }

    func update(_ rect: CGRect) {
        page.position = rect.origin
        page.setAffineTransform(CGAffineTransform(scaleX: rect.width / page.bounds.width,
                                                 y: rect.height / page.bounds.height))
    }
}

@MainActor final class StudioCanvas: NSView {
    unowned let studio: Studio
    private let guides = CanvasGuides()
    weak var overlays: CanvasOverlays?
    var feedbackLayer: CALayer? { guides.layer }
    var reducedMotion = false {
        didSet {
            if reducedMotion && !oldValue { finishEntrance(); showControl(nil) }
        }
    }
    var entrance: (item: Element, sprite: CALayer)?
    var hoverControl: HoverControl?
    var hoverHighlight: CAShapeLayer?
    private var snapFeedback = SnapFeedback()
    private var overlaySettle: DispatchWorkItem?
    var viewportMoving: Bool { viewport != nil || overlaySettle != nil }
    private(set) var photoPreview: PhotoPreview?
    private var panelPreview: PanelPreview?
    private var layerPreview: InteractiveLayerPreview?
    private var viewport: ViewportPreview?
    private var settle: DispatchWorkItem?
    private var zoomQueued = false
    private var lastZoomUpdate = 0.0
    private var previewDeclined = false
    private(set) var drewInteractiveFrame = false
    #if DEBUG
        private(set) var artworkDraws = 0
        private(set) var backgroundBuilds = 0
        private(set) var viewportCaptures = 0
        private(set) var lastPaintedPage = CGRect.null
        var viewportActive: Bool { viewport != nil }
        var viewportBounds: CGRect? { viewport?.pageFrame }
        var hasGuideProxy: Bool { guides.hasProxy }
    #endif
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var scale: CGFloat = 1
    var shift = CGPoint.zero {
        didSet {
            if shift != oldValue {
                finishEntrance()
                showControl(nil)
                finishLayerPreview()
                redrawGuides()
                refreshOverlays()
            }
        }
    }
    var fitting = true
    var bubbleWheel: BubbleWheel?
    var holdingSpace = false { didSet { refreshOverlays() } }
    var spaceDragged = false
    var trackpadTurn = false
    var lastDragPoint: CGPoint?
    var turnDelta: CGFloat = 0
    var snapTargets: SnapTargets?
    var snapGuides = [SnapGuide]() {
        didSet {
            guard oldValue != snapGuides else { return }
            guides.updateSnapping(self, previous: oldValue)
            if !reducedMotion, snapFeedback.entered(snapGuides, from: oldValue, at: CACurrentMediaTime()) {
                StudioMotion.haptic(.alignment)
            }
        }
    }
    var drag: Drag? {
        didSet {
            if drag == nil {
                if case .pan = oldValue { finishViewport() }
                trackpadTurn = false
                lastDragPoint = nil
                turnDelta = 0
                snapTargets = nil
                snapGuides = []
                redrawGuides()
            } else {
                showControl(nil)
                finishEntrance()
            }
            refreshOverlays()
        }
    }
    var marquee: CGRect? { didSet { redrawGuides() } }
    private var previousIDs = [UUID]()
    var down = CGPoint.zero
    var initialShift = CGPoint.zero
    var initialFitting = true
    var original = Artwork()
    var dropPanel: Int? { didSet { if dropPanel != oldValue { redrawGuides() } } }
    var cachedBackground: CGImage?
    var cachedZoom: CGFloat = 0
    var cachedDocument = Artwork()
    var previousTarget: Selection = .none
    var previousCompare: Selection = .none
    var textView: StudioTextView?
    var textLayer: UUID? {
        didSet {
            guard textLayer != oldValue else { return }
            // The snapshot includes the original text. Hand it back before
            // the inline editor draws a caret, selection or marked text.
            if textLayer != nil { finishEntrance() }
            showControl(nil)
            redrawGuides()
            refreshOverlays()
        }
    }
    var textLobe = 0
    private var previousTail = 0
    var lastSize = CGSize.zero
    var hoverHandle: DividerGeometry.Handle? { didSet { if hoverHandle != oldValue { redrawGuides() } } }
    var hoverLayer: UUID? { didSet { if hoverLayer != oldValue { redrawGuides() } } }
    var hoverBounds: [CGRect]?
    var tracking: NSTrackingArea?
    enum Drag {
        case marquee(Selection, [UUID])
        case pan
        case turn(UUID)
        case seam(PanelSeam)
        case move(UUID)
        case resize(UUID, Int)
        case tail(UUID, Int)
        case curve(UUID, Int, Int)
        case focus(UUID)
        case panel(Int)
        case inset(UUID)
        case split(DividerGeometry.Handle)
    }
    init(_ studio: Studio) {
        self.studio = studio
        super.init(frame: .zero)
        clipsToBounds = true
        wantsLayer = true
        layer?.masksToBounds = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        guides.frame = bounds
        guides.autoresizingMask = [.width, .height]
        guides.wantsLayer = true
        guides.layerContentsRedrawPolicy = .onSetNeedsDisplay
        guides.setAccessibilityElement(false)
        addSubview(guides)
        registerForDraggedTypes([.fileURL])
        setAccessibilityLabel("漫画画布")
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        finishViewport()
        if window != nil {
            fit()
            focus()
        }
    }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }
    func focus() { window?.makeFirstResponder(self) }
    func redrawGuides() { if !guides.hasProxy { guides.needsDisplay = true } }
    // Reuse the old 70 pt of fit margins, reserving more at the bottom for
    // the capsules. Use the same center for pointer-anchored magnification.
    private var viewportCenter: CGPoint {
        bounds.center - CGPoint(x: 0, y: CanvasOverlays.clearance - 35)
    }
    var origin: CGPoint { viewportCenter + shift - studio.doc.rect.center * scale }
    func screen(_ pt: CGPoint) -> CGPoint { origin + pt * scale }
    func world(_ pt: CGPoint) -> CGPoint { (pt - origin) * (1 / scale) }
    func screen(_ box: CGRect) -> CGRect { .init(origin: screen(box.origin), size: box.size.scaled(scale)) }
    func location(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    var artwork: CGRect { screen(studio.doc.rect) }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if size != lastSize {
            finishEntrance()
            showControl(nil)
            finishViewport()
            finishLayerPreview()
            lastSize = size
            redrawGuides()
            if fitting { fit() } else { needsDisplay = true }
            refreshOverlays()
        }
    }
    func fittedScale(_ rect: CGRect, widthOnly: Bool = false) -> CGFloat {
        let available = CGSize(width: max(10, bounds.width - 76), height: max(10, bounds.height - 70))
        return (widthOnly ? available.width / rect.width : rect.size.fit(available)).bounded(0.002, 16)
    }
    func fit(widthOnly: Bool = false) {
        guard bounds.width > 2, bounds.height > 2 else { return }
        let new = fittedScale(studio.doc.rect, widthOnly: widthOnly)
        fitting = !widthOnly
        shift = .zero
        setZoom(new, around: nil, manual: false)
    }
    fileprivate var workspaceColor: CGColor {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return (dark ? "#ff1c1d20" : "#ffe7e8ec").ink
    }

    private func beginViewport() {
        guard viewport == nil, window != nil, !bounds.isEmpty, !studio.doc.isEmpty,
              marquee == nil, dropPanel == nil, studio.library.assets.decoded.canPrefetch,
              textView == nil, layerPreview == nil, !studio.inGesture, studio.compare == .none,
              !studio.loadingPage, studio.resourceProblem == nil, studio.doc.videos.isEmpty,
              let preview = ViewportPreview(self) else { return }
        addSubview(preview, positioned: .below, relativeTo: guides)
        viewport = preview
        refreshOverlays()
        #if DEBUG
            viewportCaptures += 1
        #endif
    }

    // Publish the latest scale outside the NSViewRepresentable update.
    // Never feed a delayed status-bar value back into the gesture math.
    private func publishZoom(final: Bool) {
        guard !zoomQueued, studio.zoomReadout.scale != scale else { return }
        let now = CACurrentMediaTime()
        guard final || now - lastZoomUpdate >= 0.060 else { return }
        lastZoomUpdate = now
        zoomQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.zoomQueued = false
            guard self.studio.canvas === self, self.studio.zoomReadout.scale != self.scale else { return }
            self.studio.zoomReadout.scale = self.scale
        }
    }

    private func updateViewport(debounce: Bool) {
        guard let viewport else {
            // Video and very large pages can pan without a viewport snapshot.
            if debounce, overlays != nil {
                overlaySettle?.cancel()
                let settle = DispatchWorkItem { [weak self] in
                    self?.overlaySettle = nil
                    self?.refreshOverlays()
                }
                overlaySettle = settle
                refreshOverlays()
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100), execute: settle)
            }
            needsDisplay = true
            textView?.updateInlineFrame()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        viewport.update(artwork)
        guides.follow(self)
        CATransaction.commit()
        settle?.cancel()
        guard debounce else { return }

        // Allow the full-quality draw a head start under the opaque cover.
        // Keep the cover until 100 ms of inactivity or explicit release.
        let deadline = DispatchTime.now() + .milliseconds(100)
        let prepare = DispatchWorkItem { [weak self] in
            guard let self, self.viewport != nil else { return }
            self.needsDisplay = true
            self.displayIfNeeded()
            let reveal = DispatchWorkItem { [weak self] in self?.finishViewport(prepared: true) }
            self.settle = reveal
            DispatchQueue.main.asyncAfter(deadline: deadline, execute: reveal)
        }
        settle = prepare
        DispatchQueue.main.asyncAfter(deadline: deadline - .milliseconds(40), execute: prepare)
    }

    func finishViewport(prepared: Bool = false) {
        if let overlaySettle {
            overlaySettle.cancel()
            self.overlaySettle = nil
            refreshOverlays()
        }
        guard let viewport else { return }
        settle?.cancel()
        settle = nil
        self.viewport = nil
        refreshOverlays()
        guides.thaw()
        viewport.removeFromSuperview()
        publishZoom(final: true)
        if !prepared { needsDisplay = true }
    }

    func pan(to point: CGPoint, dragging: Bool) {
        guard point != shift else { return }
        hoverLayer = nil
        beginViewport()
        fitting = false
        shift = point
        updateViewport(debounce: !dragging)
    }

    func zoom(by factor: CGFloat) { setZoom(scale * factor) }

    func setZoom(_ newScale: CGFloat, around point: CGPoint? = nil, manual: Bool = true, continuous: Bool = false) {
        finishEntrance()
        showControl(nil)
        hoverLayer = nil
        let old = scale
        let target = newScale.bounded(0.002, 16)
        if continuous {
            guard target != old else { return }
            beginViewport()
        } else {
            finishViewport()
        }
        scale = target
        if let pt = point {
            let anchor = pt - viewportCenter
            shift = anchor - (anchor - shift) * (scale / old)
        }
        if manual { fitting = false }
        if scale != old {
            finishLayerPreview()
            if viewport == nil { cachedBackground = nil }
            redrawGuides()
        }
        publishZoom(final: viewport == nil)
        updateViewport(debounce: continuous)
        if viewport == nil { refreshOverlays() }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        finishViewport()
        redrawGuides()
        needsDisplay = true
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        finishViewport()
        finishLayerPreview()
        cachedBackground = nil
        needsDisplay = true
    }

    func discardPhoto(_ view: PhotoPreview) {
        guard photoPreview === view else { return }
        view.close()
        photoPreview = nil
        cachedBackground = nil
        needsDisplay = true
    }

    private func finishLayerPreview() {
        if let photoPreview { discardPhoto(photoPreview) }
        if let panelPreview {
            panelPreview.removeFromSuperview()
            self.panelPreview = nil
            cachedBackground = nil
            needsDisplay = true
        }
        guard let preview = layerPreview else { return }
        preview.removeFromSuperview()
        layerPreview = nil
        guides.thaw()
        needsDisplay = true
        redrawGuides()
    }

    private func updateLayerPreview(_ doc: Artwork) -> Bool {
        guard studio.previewingInteraction, !previewDeclined, case .layer = studio.selection,
            textView == nil, studio.compare == .none, !studio.loadingPage, !studio.player.playing,
            !studio.selectionLocked, !studio.selectedIDs.isEmpty else { return false }
        let ids = Set(studio.selectedIDs)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if layerPreview == nil {
            let translating: Bool
            if case .move = drag { translating = true } else { translating = false }
            guard let preview = InteractiveLayerPreview(canvas: self, ids: ids, translating: translating) else { return false }
            addSubview(preview, positioned: .below, relativeTo: guides)
            layerPreview = preview
            needsDisplay = true
        }
        guard let preview = layerPreview, preview.ids == ids else { return false }
        // Translate the cached handle image with a single bubble as well as
        // groups. A moving selection doesn't need to rasterize four shadows per frame.
        if case .move = drag, doc.page == nil, doc.dual == nil,
           (ids.count > 1 || studio.current?.kind == .bubble),
           let id = studio.primaryID, let before = original.element(.layer(id)), let current = studio.current {
            guides.follow(self, displacement: (current.pose.pos - before.pose.pos) * scale)
        } else if case .curve = drag {
            guides.follow(self, reshape: true)
        } else if case .tail = drag {
            guides.follow(self, reshape: true)
        } else if guides.hasProxy {
            guides.thaw()
        }
        return preview.update(studio)
    }

    private func updatePanelPreview(_ doc: Artwork) -> Bool {
        guard studio.previewingInteraction, case .panel(let i) = studio.selection,
              let page = doc.page, page.panels.indices.contains(i), studio.compare == .none,
              !studio.loadingPage, !studio.player.playing else { return false }
        if !studio.scrollingPanel {
            guard case .panel = drag else { return false }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if panelPreview == nil {
            guard let preview = PanelPreview(canvas: self, index: i) else { return false }
            addSubview(preview, positioned: .below, relativeTo: guides)
            panelPreview = preview
            needsDisplay = true
        }
        guard panelPreview?.index == i else { return false }
        panelPreview?.update(page.panels[i])
        return true
    }

    func sync() {
        if !studio.previewingInteraction { refreshOverlays() }
        if let entrance, studio.current != entrance.item || studio.doc.layers.last?.id != entrance.item.id {
            finishEntrance()
        }
        if let recipe = studio.adjustedPreview.recipe, !studio.loadingPage, studio.compare == .none {
            if let photoPreview, photoPreview.target != studio.selection { discardPhoto(photoPreview) }
            if photoPreview == nil, let view = PhotoPreview(canvas: self, target: studio.selection) {
                addSubview(view, positioned: .below, relativeTo: guides)
                photoPreview = view
            }
            if let photoPreview {
                photoPreview.update(recipe)
                return
            }
        } else if let photoPreview {
            discardPhoto(photoPreview)
        }
        let d = studio.doc
        let baseChanged =
            cachedDocument.base != d.base || cachedDocument.dual != d.dual || cachedDocument.meme != d.meme
            || cachedDocument.page != d.page || previousCompare != studio.compare || cachedDocument.rect != d.rect
        let panelActive = baseChanged && updatePanelPreview(d)
        if baseChanged && !panelActive { cachedBackground = nil }
        let layersChanged = d.layers != cachedDocument.layers
        if hoverControl != nil && (baseChanged || layersChanged || previousTarget != studio.selection
            || previousIDs != studio.selectedIDs || previousTail != studio.activeTail || studio.tool != .select) {
            showControl(nil)
        }
        if viewport != nil && (baseChanged || layersChanged || studio.loadingPage || studio.busy != nil
            || previousTarget != studio.selection || previousIDs != studio.selectedIDs || previousTail != studio.activeTail
            || studio.inGesture || textView != nil) {
            finishViewport()
        }
        if layersChanged { hoverBounds = nil }
        if layersChanged || baseChanged || studio.tool != .select { hoverLayer = nil }
        if previousTail != studio.activeTail {
            previousTail = studio.activeTail
            redrawGuides()
        }
        if baseChanged || layersChanged || previousTarget != studio.selection || previousIDs != studio.selectedIDs {
            previousIDs = studio.selectedIDs
            redrawGuides()
        }
        if !studio.previewingInteraction {
            previewDeclined = false
            finishLayerPreview()
        }
        let insertingSprite = entrance != nil && d.layers.count == cachedDocument.layers.count + 1
            && d.layers.dropLast().elementsEqual(cachedDocument.layers)
        if (baseChanged && !panelActive) || (d.layers.count != cachedDocument.layers.count && !insertingSprite) {
            finishLayerPreview()
            needsDisplay = true
        } else if layersChanged && !updateLayerPreview(d) {
            // If the cache would exceed the budget, don't try to allocate
            // another foreground bitmap on every subsequent mouse event.
            previewDeclined = studio.previewingInteraction
            finishLayerPreview()
            for (old, new) in zip(cachedDocument.layers, d.layers) where old != new {
                let dirty = screen(old.visualBounds.union(new.visualBounds)).padded(43)
                setNeedsDisplay(dirty)
            }
        }
        previousTarget = studio.selection
        previousCompare = studio.compare
        cachedDocument = d
        textView?.updateInlineFrame()
    }
    func updateFrame() {
        finishViewport()
        finishLayerPreview()
        if studio.doc.base?.media.video != nil || studio.doc.dual?.right?.media.video != nil { cachedBackground = nil }
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext, bounds.width > 0 else { return }
        #if DEBUG
            artworkDraws += 1
            lastPaintedPage = artwork
        #endif
        drewInteractiveFrame = studio.inGesture
        c.clip(to: bounds)
        var doc = photoPreview == nil ? studio.doc : studio.currentPage.artwork
        if let editor = textView, editor.hasMarkedText(), let preview = editor.inlineElement { doc.replace(preview) }
        c.fill(bounds.intersection(dirtyRect), color: workspaceColor)
        let page = artwork
        c.saved {
            c.setShadow(
                offset: CGSize(width: 0, height: 3), blur: 12, color: NSColor.black.withAlphaComponent(0.18).cgColor)
            c.fill(page, color: NSColor.white.cgColor)
        }
        let retina = window?.backingScaleFactor ?? 2
        let edge = Int((page.size.long * retina).bounded(512, 4096))
        let renderer = Renderer(
            doc: doc, sources: studio.loadingPreview ?? studio.sources, frames: studio.player.frames,
            compare: studio.compare,
            editing: textView?.inlineLayout == true ? nil : textLayer, lobe: textLobe, previewEdge: edge,
            interactive: studio.inGesture, scale: scale * retina)
        c.saved {
            c.clip(to: page)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.interpolationQuality = studio.inGesture ? .medium : .high
            let cacheable =
                !(doc.base?.media.video != nil || doc.dual?.right?.media.video != nil) && !studio.inGesture
                && page.size.long * retina < 5400
            if cachedZoom != scale * retina { cachedBackground = nil }
            if cacheable && cachedBackground == nil {
                #if DEBUG
                    backgroundBuilds += 1
                #endif
                let factor = scale * retina
                if studio.compare == .none, !studio.loadingPage,
                    let request = CanvasBackground(studio.currentPage, scale: factor),
                    let ref = request.base.ref, let version = studio.sources.values[ref]?.version {
                    cachedBackground = studio.library.assets.decoded.background(request, version: version)
                }
                if cachedBackground == nil { cachedBackground = try? renderer.backgroundImage() }
                cachedZoom = factor
            }
            c.translateBy(x: origin.x, y: origin.y)
            c.scaleBy(x: scale, y: scale)
            if let cachedBackground, cachedZoom == scale * retina {
                c.picture(cachedBackground, in: doc.rect)
            } else {
                renderer.drawBackground(c)
            }
            for (index, e) in doc.layers.prefix(layerPreview?.index ?? doc.layers.count).enumerated()
            where e.pose.visible && e.id != entrance?.item.id && screen(e.visualBounds).intersects(dirtyRect) {
                renderer.drawLayer(e, index, c)
            }
        }
    }
    var tint: CGColor { NSColor.controlAccentColor.cgColor }
    func guide(_ c: CGContext, includeGesture: Bool = true) {
        defer { if includeGesture { drawGestureGuides(c) } }
        let doc = studio.doc
        if let p = doc.page {
            for (i, panel) in p.panels.enumerated() {
                let r = screen(panel.rect)
                if panel.image == nil {
                    let center = r.center
                    let diameter = min(34, r.size.short * 0.25)
                    c.paint(.circle(center, diameter / 2), fill: p.style.placeholder_color.ink.copy(alpha: 0.12))
                    c.setStrokeColor(p.style.placeholder_color.ink)
                    c.setLineWidth(1.6)
                    let k = diameter * 0.19
                    c.strokeLineSegments(between: [
                        center - CGPoint(x: k, y: 0), center + CGPoint(x: k, y: 0),
                        center - CGPoint(x: 0, y: k), center + CGPoint(x: 0, y: k),
                    ])
                    if r.width > 118 && r.height > 92 {
                        Lettering.label(
                            "双击或拖入图片",
                            in: CGRect(center: center + CGPoint(x: 0, y: 33), size: CGSize(width: 125, height: 24)),
                            size: 12, color: p.style.placeholder_color, context: c)
                    }
                }
                if p.layout.show_numbers && p.manga {
                    let circle = CGPoint(
                        x: p.layout.reading_direction == "Right to left" ? r.maxX - 20 : r.minX + 20, y: r.minY + 20)
                    c.paint(.circle(circle, 12), fill: "#bb111111".ink)
                    Lettering.label(
                        "\(i+1)", in: CGRect(center: circle, size: CGSize(width: 22, height: 22)), size: 12,
                        color: "#ffffff", context: c)
                }
                if studio.selection == .panel(i) || dropPanel == i {
                    var t = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
                    if let path = p.path(i).copy(using: &t) {
                        c.paint(path, fill: dropPanel == i ? tint.copy(alpha: 0.18) : nil, stroke: tint, width: 2)
                    }
                }
            }
        }
        if doc.dual != nil && doc.dual?.right == nil {
            Lettering.label("双击添加右侧素材", in: screen(doc.rightRect), size: 15, color: "#ffffff", context: c)
        }
        if let id = hoverLayer, studio.selection != .layer(id), studio.tool == .select, textLayer == nil,
            let e = doc.element(.layer(id)), e.pose.visible, e.kind != .lines {
            var transform = e.pose.transform.concatenating(
                CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale))
            let outline: CGPath
            if case .bubble(let b) = e.content, b.tailed {
                outline = BalloonPaths.shared.outline(b)
            } else {
                outline = CGPath(rect: e.localRect, transform: nil)
            }
            if let path = outline.copy(using: &transform) {
                c.saved {
                    c.clip(to: artwork)
                    c.setLineDash(phase: 0, lengths: [4, 3])
                    c.paint(path, fill: tint.copy(alpha: 0.07), stroke: tint.copy(alpha: 0.84), width: 1.4)
                }
            }
        }
        if let marquee {
            let path = CGPath(rect: screen(marquee), transform: nil)
            c.paint(path, fill: tint.copy(alpha: 0.10), stroke: tint, width: 1.2)
        }
        if !studio.canEditOne, textLayer == nil {
            let ids = Set(studio.selectedIDs)
            var bounds = CGRect.null
            for item in doc.layers where ids.contains(item.id) && item.pose.visible {
                let box = screen(item.bounds)
                bounds = bounds.union(box)
                let color = doc.isLocked(item.id) ? NSColor.secondaryLabelColor.cgColor : tint
                c.paint(CGPath(rect: box, transform: nil), stroke: color.copy(alpha: 0.72), width: 1)
            }
            if !bounds.isNull && ids.count > 1 {
                c.saved {
                    c.setLineDash(phase: 0, lengths: [5, 3])
                    c.paint(CGPath(rect: bounds.padded(4), transform: nil), stroke: tint, width: 1.5)
                }
            }
        } else if let e = studio.current, e.pose.visible, textLayer == nil, entrance == nil {
            let points = handles(e)
            if e.kind != .lines {
                let outline = CGMutablePath()
                outline.addLines(between: [points[0], points[2], points[4], points[6]])
                outline.closeSubpath()
                c.paint(outline, stroke: tint, width: 1.3)
                ResizeHandles(points).draw(c, tint: tint, live: studio.previewingInteraction && includeGesture)
                if e.kind == .bubble, e.bubble.tailVisible {
                    if let curve = e.bubble.bezier(at: studio.activeTail) {
                        let points = [curve.root, curve.first, curve.tip, curve.second].map {
                            screen($0.applying(e.pose.transform))
                        }
                        c.saved {
                            c.setLineDash(phase: 0, lengths: [4, 3])
                            c.setStrokeColor(NSColor.systemBlue.cgColor)
                            c.setLineWidth(1.25)
                            c.strokeLineSegments(between: points)
                        }
                        knob(points[1], c, color: .systemBlue)
                        knob(points[3], c, color: .systemBlue)
                    }
                    for tip in e.bubble.tips.prefix(e.bubble.tail_count) {
                        knob(screen(tip.applying(e.pose.transform)), c, color: .systemOrange)
                    }
                }
            } else {
                knob(screen(e.lines.focus.applying(e.pose.transform)), c, color: .systemOrange)
            }
        }
        if let p = doc.page, p.split, studio.tool == .select, textLayer == nil, showDivider {
            let d = p.divider
            let a = screen(d.left)
            let b = screen(d.right)
            let mid = screen(d.mid)
            var moving = false
            if case .split = drag { moving = true }
            if moving || hoverHandle != nil {
                c.setStrokeColor(tint)
                c.setLineWidth(2)
                c.strokeLineSegments(between: [a, b])
            }
            knob(a, c, color: .controlAccentColor)
            knob(b, c, color: .controlAccentColor)
            c.saved {
                c.translateBy(x: mid.x, y: mid.y)
                c.rotate(by: d.angle * .pi / 180)
                let r = CGRect(x: -17, y: -9, width: 34, height: 18)
                c.paint(
                    CGPath(roundedRect: r, cornerWidth: 9, cornerHeight: 9, transform: nil),
                    fill: NSColor.white.cgColor, stroke: tint, width: 1.5)
                c.setStrokeColor(tint)
                c.setLineWidth(1.5)
                for y: CGFloat in [-2, 2] {
                    c.strokeLineSegments(between: [CGPoint(x: -7, y: y), CGPoint(x: 7, y: y)])
                }
            }
            if moving {
                let box = CGRect(
                    center: mid + CGPoint(x: 0, y: mid.y > 64 ? -40 : 40), size: CGSize(width: 200, height: 29))
                c.paint(
                    CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil), fill: "#dd191a1c".ink)
                let s = String(format: "上 %.1f%%  下 %.1f%%   %+.1f°", 100 * d.ratio, 100 * (1 - d.ratio), d.angle)
                Lettering.label(s, in: box, size: 12, color: "#ffffff", context: c)
            }
        }
    }
    var showDivider: Bool {
        guard let page = studio.doc.page, page.split else { return false }
        if case .layer = studio.selection, let item = studio.current, item.kind != .lines,
            item.bounds.padded(16 / scale).contains(page.divider.mid)
        {
            return false
        }
        return true
    }
    func knob(_ point: CGPoint, _ c: CGContext, color: NSColor) {
        c.paint(.circle(point, 7), fill: NSColor.white.cgColor, stroke: color.cgColor, width: 1.3)
        c.paint(.circle(point, 3.5), fill: color.cgColor)
    }
    func handles(_ e: Element) -> [CGPoint] {
        let l = e.localRect
        return [
            l.origin, CGPoint(x: l.midX, y: l.minY), CGPoint(x: l.maxX, y: l.minY), CGPoint(x: l.maxX, y: l.midY),
            CGPoint(x: l.maxX, y: l.maxY), CGPoint(x: l.midX, y: l.maxY), CGPoint(x: l.minX, y: l.maxY),
            CGPoint(x: l.minX, y: l.midY),
        ]
        .map { screen($0.applying(e.pose.transform)) }
    }
}

extension Element {
    var hitBounds: CGRect {
        guard case .bubble(let b) = content, b.tailVisible else { return bounds }
        return bounds.union(
            BalloonPaths.shared.outline(b).boundingBoxOfPath.padded(b.border_width / 2).applying(pose.transform))
    }
    var visualBounds: CGRect {
        guard case .bubble(let b) = content else { return bounds.padded(4) }
        var r = b.rect.padded(b.rect.size.short * 0.65 + b.border_width + b.text_outline_width)
        if b.tailVisible {
            for t in b.tips {
                r = r.union(CGRect(origin: t, size: CGSize(width: 1, height: 1)).padded(CGFloat(b.tail_width)))
            }
        }
        if b.tailVisible && b.tail_shape == "bezier" {
            r = r.union(BalloonPaths.shared.outline(b).boundingBoxOfPath.padded(b.border_width + 3))
        }
        if b.usesNewLayout {
            for lobe in b.textBoxes.indices where !b.string(lobe).isEmpty {
                let ink = Lettering.composed(b, lobe: lobe).ink
                if !ink.isNull { r = r.union(ink.padded(3)) }
            }
        }
        if b.shadow.enabled {
            r = r.padded(CGFloat(b.shadow.blur) + abs(CGFloat(b.shadow.offset_x)) + abs(CGFloat(b.shadow.offset_y)))
        }
        return r.applying(pose.transform)
    }
}
