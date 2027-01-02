import AppKit

struct SnapGuide: Equatable {
    let vertical: Bool
    let coordinate: CGFloat
    let adjustment: CGFloat
}

struct SnapTargets {
    let originalBounds: CGRect
    let safety: CGRect
    let objects: [CGRect]

    init(_ art: Artwork, excluding ids: Set<UUID>) {
        originalBounds = art.bounds(of: ids)
        let margin = art.page.map { CGFloat($0.split ? $0.layout.split_margin : $0.layout.margin) }
            ?? art.rect.size.short * 0.03
        safety = art.rect.insetBy(dx: margin, dy: margin)
        objects = art.layers.compactMap {
            !ids.contains($0.id) && $0.pose.visible && $0.pose.opacity > 0 ? $0.bounds : nil
        }
    }
    // Neighbours don't change during a drag. Only the panel under the pointer can change.
    func snapped(_ movement: CGPoint, panel: CGRect?, tolerance: CGFloat) -> (CGPoint, [SnapGuide]) {
        guard tolerance > 0 else { return (movement, []) }
        let box = originalBounds.offsetBy(dx: movement.x, dy: movement.y)
        guard !box.isNull else { return (movement, []) }
        var x: SnapGuide?, y: SnapGuide?
        func consider(_ position: CGFloat, _ target: CGFloat, _ vertical: Bool) {
            let d = target - position
            guard abs(d) < tolerance else { return }
            let guide = SnapGuide(vertical: vertical, coordinate: target, adjustment: d)
            if vertical {
                if abs(d) < abs(x?.adjustment ?? tolerance) { x = guide }
            } else if abs(d) < abs(y?.adjustment ?? tolerance) { y = guide }
        }
        func align(_ r: CGRect) {
            consider(box.midX, r.midX, true)
            consider(box.midY, r.midY, false)
            for a in [box.minX, box.maxX] {
                consider(a, r.minX, true)
                consider(a, r.maxX, true)
            }
            for a in [box.minY, box.maxY] {
                consider(a, r.minY, false)
                consider(a, r.maxY, false)
            }
        }
        align(safety)
        if let panel { align(panel) }
        for r in objects { align(r) }
        return (movement + CGPoint(x: x?.adjustment ?? 0, y: y?.adjustment ?? 0), [x, y].compactMap { $0 })
    }
}

// Store the adjustment in the existing panel rectangles. Rebuilding a new
// layout intentionally replaces these rectangles just like a shuffled layout.
struct PanelSeam {
    let vertical: Bool
    let before, after: [Int]
    let line: CGRect

    func apply(_ movement: CGPoint, to page: inout Page) {
        let minimum: CGFloat = 60
        func length(_ i: Int) -> CGFloat {
            let r = page.panels[i].rect
            return vertical ? r.width : r.height
        }
        guard let a = before.map(length).min(), let b = after.map(length).min(),
              a >= minimum, b >= minimum else { return }
        let d = (vertical ? movement.x : movement.y).bounded(minimum - a, b - minimum)
        for i in before + after {
            var r = page.panels[i].rect
            let first = before.contains(i)
            if vertical {
                if !first { r.origin.x += d }
                r.size.width += first ? d : -d
            } else {
                if !first { r.origin.y += d }
                r.size.height += first ? d : -d
            }
            page.panels[i].rect = r
        }
    }
}

extension Page {
    func seam(at p: CGPoint, tolerance: CGFloat) -> PanelSeam? {
        guard manga, !split, panels.count >= 3 else { return nil }
        let rows = Dictionary(grouping: panels.indices, by: { panels[$0].rect.minY })
            .sorted { $0.key < $1.key }.map { $0.value.sorted { panels[$0].rect.minX < panels[$1].rect.minX } }
        for (i, row) in rows.enumerated() {
            let first = panels[row[0]].rect
            if i > 0 {
                let previous = rows[i - 1]
                let y = (panels[previous[0]].rect.maxY + first.minY) / 2
                let line = CGRect(x: first.minX, y: y, width: size.width - 2 * first.minX, height: 0)
                if line.padded(tolerance).contains(p) {
                    return PanelSeam(vertical: false, before: previous, after: row, line: line)
                }
            }
            for (a, b) in zip(row, row.dropFirst()) {
                let left = panels[a].rect
                let x = (left.maxX + panels[b].rect.minX) / 2
                let line = CGRect(x: x, y: left.minY, width: 0, height: left.height)
                if line.padded(tolerance).contains(p) {
                    return PanelSeam(vertical: true, before: [a], after: [b], line: line)
                }
            }
        }
        return nil
    }
}

extension StudioCanvas {
    static let turnCursor: NSCursor = {
        guard let image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "旋转")
            else { return .crosshair }
        return NSCursor(image: image, hotSpot: CGPoint(x: image.size.width / 2, y: image.size.height / 2))
    }()

    func seam(at point: CGPoint) -> PanelSeam? {
        guard studio.tool == .select, textLayer == nil,
            let seam = studio.doc.page?.seam(at: world(point), tolerance: 5 / scale) else { return nil }
        if case .layer = hit(world(point)) { return nil }
        return seam
    }

    func rotateSelection(by degrees: CGFloat, snap: Bool) {
        guard case .turn(let id) = drag, studio.primaryID == id, studio.canEditOne,
              var item = original.element(.layer(id)), degrees.isFinite else { return }
        turnDelta += degrees
        let pivot = item.pose.origin == .zero ? item.localRect.center : item.pose.origin
        let fixed = pivot.applying(item.pose.transform)
        let angle = item.pose.rotation + turnDelta
        let adjusted = snap ? (angle / 15).rounded() * 15 : angle
        item.pose.rotation = adjusted - 360 * (adjusted / 360).rounded()
        item.pose.pos = item.pose.pos + (fixed - pivot.applying(item.pose.transform))
        var doc = original
        doc.replace(item)
        guard original.permits(doc), doc != studio.doc else { return }
        studio.previewInteraction(doc)
    }

    override func rotate(with event: NSEvent) {
        guard studio.busy == nil, studio.sheet == nil, textLayer == nil,
              !(window?.firstResponder is NSTextView), studio.tool == .select else { return }
        if event.phase == .began || event.phase.isEmpty {
            guard drag == nil, studio.canEditOne, let id = studio.primaryID, let e = studio.current,
                  e.pose.visible, e.kind != .lines else { return }
            original = studio.doc
            drag = .turn(id)
            trackpadTurn = true
            studio.beginGroup("旋转图层")
        }
        guard trackpadTurn else { return }
        if event.phase == .cancelled { cancelOperation(nil); return }
        rotateSelection(by: -CGFloat(event.rotation), snap: event.modifierFlags.contains(.shift))
        if event.phase == .ended || event.phase.isEmpty { mouseUp(with: event) }
    }

    func snapPath() -> CGPath {
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        let area = bounds.intersection(artwork)
        let path = CGMutablePath()
        guard !area.isEmpty else { return path }
        for g in snapGuides {
            let u = (g.vertical ? origin.x : origin.y) + g.coordinate * scale
            let v = (u / pixel).rounded() * pixel + pixel / 2
            if g.vertical, v >= area.minX, v <= area.maxX {
                path.move(to: CGPoint(x: v, y: area.minY))
                path.addLine(to: CGPoint(x: v, y: area.maxY))
            } else if !g.vertical, v >= area.minY, v <= area.maxY {
                path.move(to: CGPoint(x: area.minX, y: v))
                path.addLine(to: CGPoint(x: area.maxX, y: v))
            }
        }
        return path
    }

    func drawGestureGuides(_ c: CGContext) {
        if !snapGuides.isEmpty {
            c.paint(snapPath(), stroke: NSColor.systemPink.cgColor, width: 1 / (window?.backingScaleFactor ?? 2))
        }
        if case .seam(let seam) = drag, let page = studio.doc.page,
            let a = seam.before.first, let b = seam.after.first,
            page.panels.indices.contains(a), page.panels.indices.contains(b) {
            let left = page.panels[a].rect, right = page.panels[b].rect
            var line = seam.line
            if seam.vertical { line.origin.x = (left.maxX + right.minX) / 2 }
            else { line.origin.y = (left.maxY + right.minY) / 2 }
            c.saved {
                c.setStrokeColor(tint)
                c.setLineWidth(2)
                c.strokeLineSegments(between: [screen(line.origin), screen(CGPoint(x: line.maxX, y: line.maxY))])
            }
        }
        if case .turn = drag, let item = studio.current {
            let r = screen(item.bounds)
            let center = CGPoint(x: r.midX.bounded(45, bounds.width - 45), y: (r.minY - 24).bounded(18, bounds.height - 18))
            let pill = CGRect(center: center, size: CGSize(width: 82, height: 28))
            c.paint(CGPath(roundedRect: pill, cornerWidth: 14, cornerHeight: 14, transform: nil), fill: "#dd191a1c".ink)
            Lettering.label(String(format: "%+.1f°", item.pose.rotation), in: pill, size: 12, color: "#ffffff", context: c)
        }
    }

    override func selectAll(_ sender: Any?) {
        guard studio.busy == nil, studio.sheet == nil, textLayer == nil else { return }
        studio.selectAllVisibleLayers()
    }

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49, holdingSpace else { super.keyUp(with: event); return }
        holdingSpace = false
        if !spaceDragged, studio.shortcuts[.play] == KeyChord(" "), studio.available(.play) { studio.player.toggle() }
        NSCursor.arrow.set()
    }

    override func resignFirstResponder() -> Bool {
        holdingSpace = false
        if case .pan = drag {
            drag = nil
            original = Artwork()
        }
        return super.resignFirstResponder()
    }
}

extension Studio {
    func formatBalloon(_ event: NSEvent, editor: StudioTextView?) -> Bool {
        guard let chord = KeyChord(event), let delta = [KeyChord("b", .command): 0,
            KeyChord(".", [.command, .shift]): 1, KeyChord(",", [.command, .shift]): -1][chord],
            let item = current, item.kind == .bubble, !showingFilm, busy == nil, sheet == nil else { return false }
        if delta == 0 && editor == nil { return false }
        if delta != 0 && shortcuts.action(for: chord) != nil { return false }
        guard canEditOne else { return true }
        let range = editor?.selectedRange()
        if let editor {
            guard !editor.hasMarkedText(), editor.draft == nil, let target = editor.target,
                  target == textTarget(target.lobe) else { return true }
            editor.finishTransaction()
            activeTextEditor = editor
        }
        guard let b = current?.bubble else { return true }
        let lobe = editor?.target?.lobe ?? selectedLobe
        if b.usesNewLayout, let range, range.length > 0 {
            let bold = !b.partitions(lobe: lobe, range: range).allSatisfy { $0.bold ?? b.bold }
            editBubble(delta == 0 ? "局部粗体" : "调整局部字号") { balloon in
                balloon.styleText(range, lobe: lobe) {
                    if delta == 0 { $0.bold = bold }
                    else { $0.size = (($0.size ?? CGFloat(b.font_pt)) + CGFloat(delta)).bounded(1, 4096) }
                }
            }
        } else {
            editBubble(delta == 0 ? "切换粗体" : "调整字号") {
                if delta == 0 { $0.setFont(bold: !b.bold) }
                else { $0.setFont(size: b.font_pt + delta) }
                $0.fit_display = []
            }
        }
        editor?.needsDisplay = true
        return true
    }
}

extension StudioTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, studio?.formatBalloon(event, editor: self) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}
