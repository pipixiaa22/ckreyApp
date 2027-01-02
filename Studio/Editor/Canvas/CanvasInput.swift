import AppKit

extension StudioCanvas {
    func hit(_ worldPoint: CGPoint, hovering: Bool = false) -> Selection {
        let d = studio.doc
        // Reuse broad-phase bounds between mouse moves. Only test the precise
        // inverse transform for layers that could actually be under the cursor.
        let cached = hovering && d.layers == cachedDocument.layers
        if cached && hoverBounds == nil { hoverBounds = d.layers.map(\.hitBounds) }
        for i in d.layers.indices.reversed() {
            if cached, let hoverBounds, !hoverBounds[i].contains(worldPoint) { continue }
            let e = d.layers[i]
            guard e.pose.visible && e.pose.opacity > 0 else { continue }
            let p = worldPoint.applying(e.pose.transform.inverted())
            if !e.localRect.contains(p) {
                guard case .bubble(let balloon) = e.content, balloon.tailVisible,
                    e.hitBounds.contains(worldPoint)
                else { continue }
                let outline = BalloonPaths.shared.outline(balloon)
                guard
                    outline.contains(p)
                        || outline.copy(
                            strokingWithWidth: max(1, balloon.border_width),
                            lineCap: .round, lineJoin: .round, miterLimit: 1
                        ).contains(p)
                else { continue }
            }
            if e.kind == .lines && e.localRect.padded(-10 / scale).contains(p)
                && (p - e.lines.focus).length * scale > 12
            {
                continue
            }
            return .layer(e.id)
        }
        if let i = d.page?.hit(worldPoint) { return .panel(i) }
        if let i = d.memeRects.firstIndex(where: { $0.contains(worldPoint) }) { return .meme(i) }
        if d.dual != nil && d.rightRect.contains(worldPoint) { return .right }
        if d.page == nil, d.base?.bounds.contains(worldPoint) == true { return .base }
        return .none
    }
    func splitHit(_ point: CGPoint) -> DividerGeometry.Handle? {
        guard showDivider, let p = studio.doc.page, p.split, studio.tool == .select else { return nil }
        let d = p.divider
        let a = screen(d.left)
        let b = screen(d.right)
        let m = screen(d.mid)
        if (point - a).length <= 13 { return .left }
        if (point - b).length <= 13 { return .right }
        if (point - m).length <= 18 { return .middle }
        if case .layer = hit(world(point)) { return nil }
        let u = b - a
        let v = point - a
        return point.x >= a.x && point.x <= b.x && abs(u.x * v.y - u.y * v.x) < 6 * u.length ? .middle : nil
    }
    func control(_ point: CGPoint) -> Drag? {
        guard textLayer == nil, studio.canEditOne, let e = studio.current, e.pose.visible else { return nil }
        let id = e.id
        if e.kind == .bubble && e.bubble.tailVisible {
            for (i, tip) in e.bubble.tips.prefix(e.bubble.tail_count).enumerated()
            where (screen(tip.applying(e.pose.transform)) - point).length < 12 {
                return .tail(id, i)
            }
            if let curve = e.bubble.bezier(at: studio.activeTail) {
                for (i, handle) in [curve.first, curve.second].enumerated()
                where (screen(handle.applying(e.pose.transform)) - point).length < 11 {
                    return .curve(id, studio.activeTail, i)
                }
            }
        }
        if e.kind == .lines {
            return (screen(e.lines.focus.applying(e.pose.transform)) - point).length < 14 ? .focus(id) : nil
        }
        let corners = handles(e)
        let visible = ResizeHandles(corners).visible
        if let i = visible.first(where: { (corners[$0] - point).length <= 8 }) { return .resize(id, i) }
        if studio.primaryID == id, !e.localRect.contains(world(point).applying(e.pose.transform.inverted())),
            visible.contains(where: { $0.isMultiple(of: 2) && (corners[$0] - point).length <= 18 }) { return .turn(id) }
        return nil
    }
    override func mouseMoved(with event: NSEvent) {
        let point = location(event)
        var highlighted: Drag?
        defer { showControl(highlighted) }
        if studio.samplingWhite {
            hoverLayer = nil
            hoverHandle = nil
            NSCursor.crosshair.set()
            return
        }
        let h = splitHit(point)
        hoverHandle = h
        var candidate: UUID?
        defer { hoverLayer = candidate }
        if studio.tool == .move || holdingSpace {
            NSCursor.openHand.set()
        } else if let ctrl = control(point) {
            highlighted = ctrl
            switch ctrl {
            case .turn: Self.turnCursor.set()
            case .resize(_, let i):
                if i == 1 || i == 5 {
                    NSCursor.resizeUpDown.set()
                } else if i == 3 || i == 7 {
                    NSCursor.resizeLeftRight.set()
                } else {
                    NSCursor.crosshair.set()
                }
            default: NSCursor.crosshair.set()
            }
        } else if h != nil {
            NSCursor.resizeUpDown.set()
        } else if let seam = seam(at: point) {
            (seam.vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
        } else {
            if drag == nil, textLayer == nil, artwork.contains(point),
                case .layer(let id) = hit(world(point), hovering: true), studio.selection != .layer(id) {
                candidate = id
            }
            NSCursor.arrow.set()
        }
    }
    override func mouseExited(with event: NSEvent) {
        showControl(nil)
        hoverHandle = nil
        hoverLayer = nil
        NSCursor.arrow.set()
    }
    override func mouseDown(with event: NSEvent) {
        finishEntrance()
        showControl(nil)
        finishViewport()
        if studio.scrollingPanel { studio.endGroup() }
        guard studio.busy == nil else { return }
        if studio.samplingWhite {
            if studio.sampleWhite(at: world(location(event))) { NSCursor.arrow.set() } else { NSSound.beep() }
            return
        }
        hoverLayer = nil
        finishText()
        focus()
        down = location(event)
        original = studio.doc
        initialShift = shift
        initialFitting = fitting
        dropPanel = nil
        let p = world(down)
        if holdingSpace || studio.tool == .move || event.modifierFlags.contains(.control) {
            drag = .pan
            NSCursor.closedHand.set()
            return
        }
        // At low zoom the one remaining handle can span the whole label.
        // A double click inside the bubble should still open the text editor.
        let editText = event.clickCount >= 2 && studio.current?.kind == .bubble && hit(p) == studio.selection
        let handle = editText ? nil : control(down)
        if case .turn = handle {
            drag = handle
            studio.beginGroup("旋转图层")
            redrawGuides()
            return
        }
        if !event.modifierFlags.contains(.shift), let ctrl = handle {
            drag = ctrl
            if case .tail(_, let index) = ctrl { studio.activeTail = index }
            if case .curve = ctrl { studio.beginGroup("调整尾巴曲线") } else { studio.beginGroup("调整图层") }
            return
        }
        if !editText, let h = splitHit(down) {
            studio.beginGroup("调整双格分隔线")
            drag = .split(h)
            redrawGuides()
            return
        }
        if let seam = seam(at: down) {
            drag = .seam(seam)
            studio.beginGroup("调整漫画分格")
            return
        }
        let target = hit(p)
        let extend = event.modifierFlags.contains(.shift)
        if case .layer(let id) = target {
            if extend { studio.toggleSelection(id); return }
            if event.clickCount >= 2, let group = studio.doc.group(containing: id), studio.editingGroup != group.id {
                studio.enterGroup(at: id)
                return
            }
            if !studio.selectedIDs.contains(id) || event.clickCount > 1 {
                studio.select(target, openTab: studio.inspector != .layers)
            }
            guard !studio.selectionLocked else { studio.status = "图层已锁定，请在图层列表解锁。"; return }
        } else if event.clickCount < 2
            && (target == .none || (target == .base && !event.modifierFlags.contains(.option))
                || (extend && !studio.doc.layers.isEmpty))
        {
            drag = .marquee(target, extend ? studio.selectedIDs : [])
            return
        } else {
            studio.select(target, openTab: studio.inspector != .layers)
        }
        if event.clickCount >= 2 {
            switch target {
            case .panel(let i): studio.pick(.panels(i))
            case .right: studio.pick(.right)
            case .meme: studio.tab(.type)
            case .layer:
                if let item = studio.current, item.kind == .bubble {
                    let q = p.applying(item.pose.transform.inverted())
                    let boxes = item.bubble.textBoxes
                    let index = boxes.indices.min { (boxes[$0].center - q).length < (boxes[$1].center - q).length } ?? 0
                    startText(index, point: q)
                } else {
                    studio.showAdjust()
                }
            default:
                if original.rect.contains(p) { studio.addBubble(at: p, type: true) }
            }
            return
        }
        switch target {
        case .layer(let id):
            if studio.selectedIDs.count > 1 {
                drag = .move(id)
            } else if studio.current?.kind == .lines {
                drag = .focus(id)
            } else if event.modifierFlags.contains(.option), studio.current?.kind == .bubble,
                studio.current?.bubble.inset != nil
            {
                drag = .inset(id)
            } else {
                drag = .move(id)
            }
            studio.beginGroup("移动图层")
        case .base:
            if let id = original.base?.id {
                studio.beginGroup("移动底图")
                drag = .move(id)
            }
        case .panel(let i) where studio.currentPanel?.image != nil:
            drag = .panel(i)
            studio.beginGroup("调整分格图片")
        default: break
        }
    }
    override func mouseDragged(with event: NSEvent) {
        lastDragPoint = location(event)
        dragTo(location(event), modifiers: event.modifierFlags)
    }

    override func flagsChanged(with event: NSEvent) {
        if let lastDragPoint {
            switch drag {
            case .move, .turn: dragTo(lastDragPoint, modifiers: event.modifierFlags)
            default: break
            }
        }
        super.flagsChanged(with: event)
    }

    private func dragTo(_ point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard let drag else { return }
        let p = world(point)
        let delta = (point - down) * (1 / scale)
        let free = modifiers.contains(.option)
        var d = original
        switch drag {
        case .marquee:
            if (point - down).length >= 3 {
                let start = world(down)
                marquee = CGRect(x: start.x, y: start.y, width: p.x - start.x, height: p.y - start.y).standardized
            }
            return
        case .turn(let id):
            guard !trackpadTurn, let item = original.element(.layer(id)) else { return }
            let pivot = item.pose.origin == .zero ? item.localRect.center : item.pose.origin
            let inverse = item.pose.transform.inverted()
            let a = world(down).applying(inverse) - pivot
            let b = p.applying(inverse) - pivot
            let angle = atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
            down = point
            rotateSelection(by: angle * 180 / .pi, snap: modifiers.contains(.shift))
            return
        case .seam(let seam):
            guard var page = d.page else { return }
            seam.apply(delta, to: &page)
            d.updatePage(page)
        case .pan:
            if holdingSpace { spaceDragged = true }
            pan(to: initialShift + (point - down), dragging: true)
            return
        case .split(let h):
            guard var page = d.page else { return }
            let pos = page.divider.dragged(h, dy: delta.y, snap: free ? 0 : 6 / scale)
            page.layout.split_ratio = pos.0
            page.layout.split_angle = pos.1
            page.rebuild()
            d.updatePage(page)
        case .panel(let i):
            guard var page = d.page, let image = studio.sources[page.panels[i].image] else { return }
            let target = page.hit(p)
            let pad = max(16, page.panels[i].rect.size.short * 0.025)
            let outside =
                !page.path(i).contains(p)
                && !page.path(i).copy(strokingWithWidth: pad * 2, lineCap: .round, lineJoin: .round, miterLimit: 1)
                    .contains(p)
            if page.drag == "reorder" || (page.drag == "auto" && outside && !free) {
                dropPanel = target == i ? nil : target
                if target == nil {
                    let valid = page.panels.indices.filter {
                        $0 != i && page.panels[$0].rect.padded(45 / scale).contains(p)
                    }
                    dropPanel = valid.min {
                        (page.panels[$0].rect.center - p).length < (page.panels[$1].rect.center - p).length
                    }
                }
            } else {
                dropPanel = nil
                page.panels[i].pan(delta, imageSize: image.size)
            }
            d.page = page
        case .move(let id), .resize(let id, _), .tail(let id, _), .curve(let id, _, _), .focus(let id), .inset(let id):
            guard !d.isLocked(id), var item = d.element(d.target(id)) else { return }
            if case .move = drag, case .layer = studio.selection {
                let ids = Set(studio.selectedIDs)
                let targets = snapTargets ?? SnapTargets(d, excluding: ids)
                snapTargets = targets
                let panel = d.page.flatMap { page in page.hit(p).map { page.panels[$0].rect } }
                let (movement, guides) = targets.snapped(delta, panel: panel, tolerance: free ? 0 : 4 / scale)
                if ids.count > 1 {
                    d.shiftLayers(ids, by: movement)
                } else {
                    item.pose.pos = item.pose.pos + movement
                    item.clamp(to: d.rect)
                    d.replace(item)
                }
                let actual = (ids.count > 1 ? d.bounds(of: ids) : item.bounds).origin - targets.originalBounds.origin
                snapGuides = guides.filter { abs($0.vertical ? actual.x - movement.x : actual.y - movement.y) < 0.001 }
                break
            }
            let inv = item.pose.transform.inverted()
            let local = p.applying(inv)
            let change = local - world(down).applying(inv)
            switch drag {
            case .move:
                item.pose.pos = item.pose.pos + delta
                if !free {
                    let a = item.bounds.center
                    let b = d.rect.center
                    if abs(a.x - b.x) * scale < 4 { item.pose.pos.x += b.x - a.x }
                    if abs(a.y - b.y) * scale < 4 { item.pose.pos.y += b.y - a.y }
                }
            case .resize(_, let handle):
                item.resize(handle, change: change, unlock: modifiers.contains(.shift))
                if item.kind == .bubble && item.bubble.style == "text" {
                    Lettering.reflow(&item.bubble, canvas: d.rect)
                }
            case .tail(_, let i):
                if local.valid && item.bubble.tips.indices.contains(i) { item.bubble.tips[i] = local }
            case .curve(_, let i, let handle):
                if let curve = item.bubble.bezier(at: i) {
                    item.bubble.syncCurves()
                    item.bubble.tailCurves?[i] = curve.moved(handle, to: local)
                }
            case .focus:
                let box = item.lines.frame
                item.lines.focus = CGPoint(
                    x: local.x.bounded(box.minX, box.maxX), y: local.y.bounded(box.minY, box.maxY))
            case .inset:
                let b = item.bubble
                item.bubble.inset_dx = (b.inset_dx + Int(100 * change.x / b.rect.width)).bounded(-100, 100)
                item.bubble.inset_dy = (b.inset_dy + Int(100 * change.y / b.rect.height)).bounded(-100, 100)
            default: break
            }
            switch drag {
            case .tail, .curve: break
            default: item.clamp(to: d.rect)
            }
            d.replace(item)
            if item.kind == .media, let base = d.base, let gap = d.dual?.gap {
                d.dual?.right?.pose.pos = CGPoint(x: base.bounds.maxX + CGFloat(gap), y: base.bounds.minY)
            }
        }
        if d != studio.doc, original.permits(d) {
            studio.previewInteraction(d)
        }
    }
    override func mouseUp(with event: NSEvent) {
        if case .marquee(let target, let initial) = drag {
            if let marquee {
                let hits = studio.doc.intersectingLayers(marquee, editing: studio.editingGroup)
                studio.selectLayers(initial + hits)
            } else if initial.isEmpty {
                studio.select(target, openTab: studio.inspector != .layers)
            }
            self.marquee = nil
            drag = nil
            original = Artwork()
            return
        }
        if let editing = studio.current, editing.kind == .media,
            studio.selection == .base || studio.selection == .right, studio.doc != original, drag != nil
        {
            let oldCenter = studio.doc.rect.center
            studio.doc.fitMedia()
            if !studio.doc.rect.safe {
                studio.endGroup(cancel: true)
                studio.warning = "调整后的画布过大，请缩小图片。"
                drag = nil
                sync()
                needsDisplay = true
                return
            }
            shift = shift + (studio.doc.rect.center - oldCenter) * scale
            fitting = false
        }
        if case .panel(let i) = drag, let j = dropPanel {
            studio.doc.page?.swap(i, j)
            studio.endGroup()
            studio.select(.panel(j), openTab: false)
        }
        studio.endGroup()
        if case .split = drag { redrawGuides() }
        drag = nil
        dropPanel = nil
        original = Artwork()
        (holdingSpace ? NSCursor.openHand : NSCursor.arrow).set()
        sync()
    }
    override func cancelOperation(_ sender: Any?) {
        if studio.scrollingPanel { studio.endGroup(cancel: true); return }
        if studio.samplingWhite {
            studio.samplingWhite = false
            NSCursor.arrow.set()
            return
        }
        if drag != nil {
            studio.endGroup(cancel: true)
            if case .pan = drag {
                shift = initialShift
                fitting = initialFitting
            }
            marquee = nil
            drag = nil
            dropPanel = nil
            original = Artwork()
            sync()
            redrawGuides()
            needsDisplay = true
        } else if studio.editingGroup != nil {
            studio.leaveGroup()
        } else {
            studio.select(.none)
        }
    }
    override func magnify(with event: NSEvent) {
        finishText()
        setZoom(scale * (1 + event.magnification), around: location(event), continuous: true)
        if event.phase == .ended || event.phase == .cancelled { finishViewport() }
    }
    override func scrollWheel(with event: NSEvent) {
        guard studio.busy == nil else { return }
        if let editor = textView, editor.frame.contains(location(event)) {
            super.scrollWheel(with: event)
            return
        }
        let pt = location(event)
        if handleBubbleWheel(event) { return }
        let amount = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.008 : 0.08)
        if studio.tool == .select, !event.modifierFlags.contains(.command),
            let page = studio.doc.page, let i = page.hit(world(pt)), page.panels[i].image != nil
        {
            let value = (page.panels[i].crop[0] * exp(amount)).bounded(0.1, 5)
            if value != page.panels[i].crop[0] { studio.zoomPanel(i, to: value) }
        } else if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            pan(to: shift + CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY), dragging: false)
        } else {
            setZoom(scale * exp(amount), around: pt, continuous: true)
        }
        // The finger-up event can be followed immediately by momentum.
        if event.momentumPhase == .ended || event.momentumPhase == .cancelled || event.phase == .cancelled {
            finishViewport()
        }
    }
    override func keyDown(with event: NSEvent) {
        guard studio.busy == nil, studio.sheet == nil else { return }
        if event.keyCode == 53, drag != nil || studio.scrollingPanel { cancelOperation(nil); return }
        if event.keyCode == 49, event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
            studio.shortcuts.action(for: KeyChord(" ")).map({ $0 == .play }) ?? true {
            if !event.isARepeat && !holdingSpace {
                holdingSpace = true
                spaceDragged = false
                NSCursor.openHand.set()
            }
            return
        }
        if KeyChord(event) == KeyChord("a", .command) { selectAll(nil); return }
        if studio.formatBalloon(event, editor: nil) { return }
        if let chord = KeyChord(event), let action = studio.shortcuts.action(for: chord), studio.available(action) {
            if !event.isARepeat || [.zoomIn, .zoomOut, .previous, .next].contains(action) {
                studio.performShortcut(action)
            }
            return
        }
        if event.modifierFlags.intersection([.control, .command]).isEmpty {
            let p = studio.player
            switch event.keyCode {
            case 51, 117:
                studio.deleteSelection()
                return
            case 53:
                cancelOperation(nil)
                return
            case 36 where studio.current?.kind == .bubble:
                startText(studio.selectedLobe)
                return
            case 123, 124, 125, 126:
                if !studio.doc.videos.isEmpty && (event.keyCode == 123 || event.keyCode == 124) {
                    p.stop()
                    p.seek(p.frame + (event.keyCode == 123 ? -1 : 1))
                    return
                }
                if case .layer = studio.selection {
                    let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
                    let dx: CGFloat = event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0)
                    let dy: CGFloat = event.keyCode == 126 ? -step : (event.keyCode == 125 ? step : 0)
                    studio.moveSelection(CGPoint(x: dx, y: dy))
                    return
                }
            case 115:
                p.stop()
                p.seek(0)
                return
            case 119:
                p.stop()
                p.seek((p.info?.count ?? 1) - 1)
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    func startText(_ index: Int, point: CGPoint? = nil) {
        finishViewport()
        finishText()
        guard studio.canEditOne, let e = studio.current, e.kind == .bubble, e.pose.visible,
            let target = studio.textTarget(index)
        else { return }
        studio.tab(.type)
        let b = e.bubble
        let box = screen(b.textBoxes[index].applying(e.pose.transform))
        let size = CGSize(
            width: min(max(155, box.width + 12), max(160, bounds.width - 20)),
            height: min(max(62, box.height + 10), max(64, bounds.height - 20)))
        var frame = CGRect(center: box.center, size: size)
        frame.origin.x = frame.minX.bounded(6, max(6, bounds.width - frame.width - 6))
        frame.origin.y = frame.minY.bounded(6, max(6, bounds.height - frame.height - 6))
        let editor = StudioTextView(frame: frame)
        editor.configure(studio, target: target, value: b.string(index))
        editor.canvas = self
        editor.inlineLayout = b.usesNewLayout
        editor.wantsLayer = true
        if !editor.inlineLayout {
            editor.isVerticallyResizable = true
            editor.maxSize = CGSize(width: frame.width, height: max(frame.height, bounds.height - frame.minY - 8))
            editor.font =
                Lettering.font(b.family, (CGFloat(b.font_pt) * scale).bounded(12, 60), b.bold, b.italic) as NSFont
            editor.alignment =
                b.text_alignment == 8
                ? .justified : (b.text_alignment & 1 != 0 ? .left : (b.text_alignment & 2 != 0 ? .right : .center))
            editor.drawsBackground = true
            editor.backgroundColor = .textBackgroundColor
            editor.layer?.borderColor = tint
            editor.layer?.borderWidth = 1.5
            editor.layer?.cornerRadius = 6
        }
        textLayer = e.id
        textLobe = index
        textView = editor
        addSubview(editor)
        editor.updateInlineFrame()
        window?.makeFirstResponder(editor)
        if let point, b.usesNewLayout {
            let caret = Lettering.composed(b, lobe: index).index(at: point)
            editor.setSelectedRange(NSRange(location: caret, length: 0))
        } else {
            editor.selectAll(nil)
        }
        needsDisplay = true
    }

    func finishText() {
        guard let editor = textView else { return }
        textView = nil
        editor.detach()
        textLayer = nil
        editor.removeFromSuperview()
        needsDisplay = true
    }

    func files(_ sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL]) ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { files(sender).isEmpty ? [] : .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let q = world(convert(sender.draggingLocation, from: nil))
        let i = studio.doc.page?.hit(q)
        dropPanel = i
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropPanel = nil
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = files(sender)
        guard !urls.isEmpty else { return false }
        let q = world(convert(sender.draggingLocation, from: nil))
        let doc = studio.doc
        var target: Destination = .primary
        if NSEvent.modifierFlags.contains(.option) {
            target = .overlay
        } else if let page = doc.page, urls.count > page.panels.count {
            target = .appendPages
        } else if doc.page?.split == true && urls.count == 2 {
            target = .pair
        } else if let page = doc.page {
            target = .panels(page.hit(q) ?? 0)
        } else if doc.dual != nil && doc.rightRect.contains(q) && urls.count == 1 {
            target = .right
        }
        dropPanel = nil
        studio.load(urls, into: target)
        return true
    }
}

extension Element {
    mutating func resize(_ index: Int, change: CGPoint, unlock: Bool) {
        let r = localRect
        let left = [0, 6, 7].contains(index)
        let right = [2, 3, 4].contains(index)
        let top = [0, 1, 2].contains(index)
        let bottom = [4, 5, 6].contains(index)
        var w = (r.width + (left ? -change.x : (right ? change.x : 0))).bounded(8, 32768)
        var h = (r.height + (top ? -change.y : (bottom ? change.y : 0))).bounded(8, 32768)
        if kind == .media && (media.lock || unlock) {
            let factor = abs(w / r.width - 1) > abs(h / r.height - 1) ? w / r.width : h / r.height
            w = r.width * factor
            h = r.height * factor
        }
        let box = CGRect(x: left ? r.maxX - w : r.minX, y: top ? r.maxY - h : r.minY, width: w, height: h)
        guard box.safe else { return }
        switch kind {
        case .bubble:
            if bubble.style == "text" && !bubble.usesNewLayout && index % 2 == 0 {
                let pt = Int(CGFloat(bubble.font_pt) * min(w / r.width, h / r.height))
                bubble.setFont(size: max(1, pt))
            }
            bubble.rect = box
            if top || bottom { bubble.text_manual_h = true }
            bubble.fit_display = []
        case .media:
            let delta = box.origin.applying(pose.transform) - r.origin.applying(pose.transform)
            pose.pos = pose.pos + delta
            media.size = box.size
        case .redaction: mask.rect = box
        case .lines: break
        }
    }
}
