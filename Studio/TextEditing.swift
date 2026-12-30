import AppKit
import SwiftUI

struct TextTarget: Equatable, Hashable {
    let project: String
    let page: UUID
    let layer: UUID
    let lobe: Int
}

struct TextSelection: Equatable {
    var target: TextTarget
    var range: NSRange
}

struct TextMutation {
    let previous: String
    let value: String
    let range: NSRange?
    let inserted: String?
    func apply(to b: inout Balloon, lobe: Int) {
        guard b.string(lobe).utf16.elementsEqual(previous.utf16) else { return }
        if let range, let inserted, previous.containsTextRange(range),
            (previous as NSString).replacingCharacters(in: range, with: inserted).utf16.elementsEqual(value.utf16)
        {
            b.replaceText(range, with: inserted, lobe: lobe)
        } else {
            b.setText(value, lobe: lobe)
        }
    }
}

extension Studio {
    func textTarget(_ lobe: Int) -> TextTarget? {
        guard let project, let e = current, e.kind == .bubble, e.bubble.textBoxes.indices.contains(lobe) else {
            return nil
        }
        return TextTarget(project: project.id, page: currentPage.id, layer: e.id, lobe: lobe)
    }
    var selectedLobe: Int {
        guard let textSelection, textTarget(textSelection.target.lobe) == textSelection.target else { return 0 }
        return textSelection.target.lobe
    }
    var selectedTextRange: NSRange? {
        guard let textSelection, textTarget(selectedLobe) == textSelection.target,
            textSelection.range.length > 0,
            current?.bubble.string(selectedLobe).containsTextRange(textSelection.range) == true
        else { return nil }
        return textSelection.range
    }
    func setTextSelection(_ target: TextTarget, range: NSRange) {
        guard textTarget(target.lobe) == target, current?.bubble.string(target.lobe).containsTextRange(range) == true
        else { return }
        let next = TextSelection(target: target, range: range)
        if textSelection != next { textSelection = next }
    }
    func styleSelectedText(_ style: (inout InlineStyle) -> Void) {
        guard canEditOne, let range = selectedTextRange else { return }
        let index = selectedLobe
        activeTextEditor?.finishTransaction()
        editBubble("修改所选文字样式") { $0.styleText(range, lobe: index, change: style) }
    }
}

/// NSTextView owns text input, the IME, undoable composition and the system
/// pasteboard. Only committed text leaves this adapter. The draft callback
/// allows dialogue changes to remain local until the user confirms them.
@MainActor final class StudioTextView: NSTextView, NSTextViewDelegate {
    weak var studio: Studio?
    weak var canvas: StudioCanvas?
    var target: TextTarget?
    var draft: ((TextMutation) -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var inlineLayout = false
    private var syncing = false
    private var transaction = false
    private var ending = false
    private var detached = false
    private var composing = false
    private var committed = ""
    private var pending: (NSRange, String?)?
    private var staged: Balloon?
    private var preparing: Task<Void, Never>?
    private var layoutToken = UUID()
    var preparingLayout: Bool { staged != nil }
    private var anchor: Int?
    private var keyboardAnchor: Int?
    private var activeEnd: Int?

    func configure(_ model: Studio?, target: TextTarget?, value: String) {
        studio = model
        self.target = target
        isRichText = false
        importsGraphics = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        usesFindBar = true
        allowsUndo = false
        drawsBackground = false
        font = .systemFont(ofSize: 14)
        textColor = .textColor
        textContainerInset = CGSize(width: 4, height: 5)
        committed = value
        string = value
        delegate = self
    }
    func sync(_ value: String) {
        if staged != nil && committed.utf16.elementsEqual(value.utf16) { return }
        guard !hasMarkedText(), !composing, !string.utf16.elementsEqual(value.utf16) else { return }
        cancelPreparation()
        syncing = true
        let range = selectedRange()
        committed = value
        string = value
        setSelectedRange(value.containsTextRange(range) ? range : NSRange(location: value.utf16.count, length: 0))
        syncing = false
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted && draft == nil {
            studio?.activeTextEditor = self
            shareSelection()
        }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { finishTransaction() }
        return accepted
    }
    func textDidEndEditing(_ notification: Notification) {
        finishTransaction()
        if let canvas, canvas.textView === self { canvas.finishText() }
    }
    func detach() {
        finishTransaction()
        detached = true
        delegate = nil
        draft = nil
        onSubmit = nil
        onCancel = nil
        studio = nil
        canvas = nil
    }
    func finishTransaction(cancel: Bool = false) {
        guard !detached, !ending else { return }
        ending = true
        defer { ending = false }
        if hasMarkedText() {
            if cancel { inputContext?.discardMarkedText() } else { unmarkText() }
        }
        if !cancel { publish() }
        cancelPreparation()
        if let studio, studio.activeTextEditor === self {
            if transaction { studio.endGroup(cancel: cancel) }
            studio.activeTextEditor = nil
        }
        transaction = false
        if cancel, let studio, let target, studio.textTarget(target.lobe) == target,
            let value = studio.current?.bubble.string(target.lobe)
        {
            sync(value)
        }
    }
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        if !hasMarkedText() && !composing { pending = (affectedCharRange, replacementString) }
        return true
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        composing = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        composing = false
        invalidateCanvas()
    }
    override func unmarkText() {
        super.unmarkText()
        if !composing { publish() }
    }
    override func didChangeText() {
        super.didChangeText()
        publish()
    }
    private func publish() {
        guard !detached else { return }
        guard !syncing, !composing, !hasMarkedText() else { invalidateCanvas(); return }
        let value = string
        if value.utf16.elementsEqual(committed.utf16) {
            if staged != nil { cancelPreparation() }
            return
        }
        if let draft {
            let mutation = TextMutation(previous: committed, value: value, range: pending?.0, inserted: pending?.1)
            committed = value
            pending = nil
            draft(mutation)
            return
        }
        guard let studio, let target, studio.canEditOne, studio.textTarget(target.lobe) == target,
            let original = studio.current, original.bubble.string(target.lobe).utf16.elementsEqual(committed.utf16)
        else { cancelPreparation(); return }
        var next = staged ?? original.bubble
        let prior = next.string(target.lobe)
        if !value.utf16.elementsEqual(prior.utf16) {
            let mutation = TextMutation(previous: prior, value: value, range: pending?.0, inserted: pending?.1)
            mutation.apply(to: &next, lobe: target.lobe)
        } else if !ending {
            return
        }
        pending = nil
        cancelPreparation()
        if !ending && next.usesNewLayout && value.utf16.count > 512 {
            prepareLongText(next, original: original, target: target, studio: studio)
        } else {
            commit(next, prepared: nil, target: target, studio: studio)
        }
    }

    private func cancelPreparation() {
        guard staged != nil || preparing != nil else { return }
        layoutToken = UUID()
        preparing?.cancel()
        preparing = nil
        staged = nil
    }

    // Coalesce rapid edits to pasted paragraphs. The next mutation still
    // operates on the preceding draft's exact character ranges. Leaving the
    // field commits the latest draft synchronously before any page changes.
    private func prepareLongText(_ next: Balloon, original: Element, target: TextTarget, studio: Studio) {
        staged = next
        let token = layoutToken, bounds = studio.doc.rect
        studio.activeTextEditor = self
        preparing = Task { [weak self, weak studio] in
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) { () -> Element in
                var result = original
                result.bubble = next
                if next.needsReflow(from: original.bubble) { result = result.expandedText(in: bounds) }
                for lobe in next.textBoxes.indices where !Task.isCancelled {
                    _ = Lettering.composed(result.bubble, lobe: lobe)
                }
                return result
            }
            let prepared = await withTaskCancellationHandler(
                operation: { await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, let self, self.layoutToken == token,
                let studio, studio.activeTextEditor === self, studio.textTarget(target.lobe) == target,
                studio.canEditOne, let live = studio.current,
                live.bubble.string(target.lobe).utf16.elementsEqual(self.committed.utf16)
            else { return }
            self.preparing = nil
            self.staged = nil
            if live == original && studio.doc.rect == bounds {
                self.commit(next, prepared: prepared, target: target, studio: studio)
            } else {
                var merged = live.bubble
                merged.storeText(next.string(target.lobe), lobe: target.lobe)
                merged.runs = next.runs
                self.commit(merged, prepared: nil, target: target, studio: studio)
            }
        }
    }

    private func commit(_ next: Balloon, prepared: Element?, target: TextTarget, studio: Studio) {
        if !transaction || !studio.inGesture {
            studio.activeTextEditor = self
            studio.beginGroup("编辑文字")
            transaction = true
        }
        committed = next.string(target.lobe)
        if let prepared {
            studio.change("编辑文字") { $0.replace(prepared) }
        } else {
            studio.editBubble("编辑文字") { $0 = next }
        }
        shareSelection()
        invalidateCanvas()
    }
    private func shareSelection() {
        guard staged == nil, !syncing, !composing, !hasMarkedText(), let target, let studio else { return }
        if studio.activeTextEditor == nil && window?.firstResponder === self && !ending {
            studio.activeTextEditor = self
        }
        guard studio.activeTextEditor === self else { return }
        studio.setTextSelection(target, range: selectedRange())
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        shareSelection()
        needsDisplay = true
    }
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
    private func invalidateCanvas() {
        needsDisplay = true
        guard let canvas else { return }
        updateInlineFrame()
        canvas.needsDisplay = true
        inputContext?.invalidateCharacterCoordinates()
    }

    var inlineElement: Element? {
        guard inlineLayout, let studio, let target, studio.textTarget(target.lobe) == target,
            var e = studio.current
        else { return nil }
        if hasMarkedText() || composing {
            e.bubble.setText(string, lobe: target.lobe)
            if e.bubble.layoutOptions?.growFirst == true { e = e.expandedText(in: studio.doc.rect) }
        }
        return e
    }
    private var composition: (LayoutResult, Element)? {
        guard let e = inlineElement, let target else { return nil }
        return (Lettering.composed(e.bubble, lobe: target.lobe), e)
    }
    func updateInlineFrame() {
        guard let canvas, let (layout, element) = composition, let target else { return }
        let box = element.bubble.textBoxes[target.lobe].union(layout.ink)
        let new = canvas.screen(box.applying(element.pose.transform)).padded(5).intersection(canvas.bounds)
        if !new.isNull, new.width > 1, new.height > 1, new != frame { frame = new }
    }
    private func localBox(_ rect: CGRect, _ e: Element) -> CGRect {
        guard let canvas else { return .zero }
        return convert(canvas.screen(rect.applying(e.pose.transform)), from: canvas)
    }
    private func polygon(_ box: CGRect, _ element: Element) -> NSBezierPath {
        let path = NSBezierPath()
        guard let canvas else { return path }
        for (i, point) in [
            box.origin, CGPoint(x: box.maxX, y: box.minY),
            CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY),
        ].enumerated() {
            let local = convert(canvas.screen(point.applying(element.pose.transform)), from: canvas)
            if i == 0 { path.move(to: local) } else { path.line(to: local) }
        }
        path.close()
        return path
    }
    private func strokeEdge(_ box: CGRect, _ e: Element, horizontal: Bool) {
        guard let canvas else { return }
        let points =
            horizontal
            ? [CGPoint(x: box.minX, y: box.midY), CGPoint(x: box.maxX, y: box.midY)]
            : [CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.midX, y: box.maxY)]
        let line = NSBezierPath()
        line.move(to: convert(canvas.screen(points[0].applying(e.pose.transform)), from: canvas))
        line.line(to: convert(canvas.screen(points[1].applying(e.pose.transform)), from: canvas))
        line.lineWidth = 1.6
        line.stroke()
    }
    private func index(at point: CGPoint) -> Int {
        guard let canvas, let (layout, element) = composition else { return 0 }
        let local = canvas.world(convert(point, to: canvas)).applying(element.pose.transform.inverted())
        return layout.index(at: local)
    }
    override func characterIndex(for point: NSPoint) -> Int {
        guard inlineLayout, let window else { return super.characterIndex(for: point) }
        return index(at: convert(window.convertPoint(fromScreen: point), from: nil))
    }
    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window, let (layout, element) = composition else {
            return super.firstRect(forCharacterRange: range, actualRange: actualRange)
        }
        let index = range.location.bounded(0, string.utf16.count)
        actualRange?.pointee = NSRange(location: index, length: 0)
        let rect = localBox(layout.caret(index), element)
        return window.convertToScreen(convert(rect.padded(0.5), to: nil))
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let (layout, element) = composition, canvas != nil else { super.draw(dirtyRect); return }
        // The canvas renders its own glyphs, including the current marked
        // string. NSTextView draws only selection, composition marks and caret.
        let color = NSColor.controlAccentColor
        let selection = selectedRange()
        if selection.length > 0 {
            color.withAlphaComponent(0.24).setFill()
            for box in layout.selectionRects(selection) { polygon(box, element).fill() }
        } else {
            color.setStroke()
            let caret = layout.caret(selection.location)
            strokeEdge(caret, element, horizontal: caret.width > caret.height)
        }
        if hasMarkedText() {
            color.setStroke()
            for box in layout.selectionRects(markedRange()) {
                let bar =
                    layout.vertical
                    ? CGRect(x: box.maxX, y: box.minY, width: 0, height: box.height)
                    : CGRect(x: box.minX, y: box.maxY, width: box.width, height: 0)
                strokeEdge(bar, element, horizontal: !layout.vertical)
            }
        }
        if let target {
            color.withAlphaComponent(0.6).setStroke()
            polygon(element.bubble.textBoxes[target.lobe], element).stroke()
        }
    }
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        if !inlineLayout { super.drawInsertionPoint(in: rect, color: color, turnedOn: flag) }
    }
    override func mouseDown(with event: NSEvent) {
        guard inlineLayout, !hasMarkedText() else { super.mouseDown(with: event); return }
        let value = index(at: convert(event.locationInWindow, from: nil))
        keyboardAnchor = nil
        activeEnd = nil
        anchor = event.modifierFlags.contains(.shift) ? selectedRange().location : value
        select(from: anchor ?? value, to: value)
    }
    override func mouseDragged(with event: NSEvent) {
        guard inlineLayout, let anchor else { super.mouseDragged(with: event); return }
        select(from: anchor, to: index(at: convert(event.locationInWindow, from: nil)))
    }
    override func mouseUp(with event: NSEvent) {
        if !inlineLayout { super.mouseUp(with: event) }
        anchor = nil
    }
    private func select(from: Int, to: Int) {
        let value = NSRange(location: min(from, to), length: abs(to - from))
        if string.containsTextRange(value) { setSelectedRange(value) }
    }
    override func keyDown(with event: NSEvent) {
        if studio?.formatBalloon(event, editor: self) == true { return }
        if !hasMarkedText() {
            if event.keyCode == 36 && event.modifierFlags.contains(.command) {
                finishTransaction()
                if let onSubmit { onSubmit() } else { studio?.canvas?.focus() }
                return
            }
            if event.keyCode == 53 {
                finishTransaction(cancel: true)
                if let onCancel { onCancel() } else { studio?.canvas?.focus() }
                return
            }
            if let (layout, _) = composition, (123...126).contains(event.keyCode),
                event.modifierFlags.intersection([.control, .command, .option]).isEmpty
            {
                let forward = event.keyCode == 124 || event.keyCode == 125
                let extending = event.modifierFlags.contains(.shift)
                let selection = selectedRange()
                let pos = activeEnd ?? (forward ? NSMaxRange(selection) : selection.location)
                let next: Int
                if (event.keyCode <= 124) != layout.vertical {
                    let edges = string.graphemeBoundaries
                    next =
                        forward
                        ? (edges.filter { $0 > pos }.min() ?? string.utf16.count)
                        : (edges.filter { $0 < pos }.max() ?? 0)
                } else {
                    let place = layout.caret(pos).center
                    let axis = layout.vertical ? place.x : place.y
                    let candidates = layout.lines.filter { line in
                        let distance = (layout.vertical ? line.rect.midX : line.rect.midY) - axis
                        return forward ? distance > 0.5 : distance < -0.5
                    }
                    if let nearest = candidates.min(by: {
                        abs((layout.vertical ? $0.rect.midX : $0.rect.midY) - axis)
                            < abs((layout.vertical ? $1.rect.midX : $1.rect.midY) - axis)
                    }) {
                        next = layout.index(
                            at: layout.vertical
                                ? CGPoint(x: nearest.rect.midX, y: place.y)
                                : CGPoint(x: place.x, y: nearest.rect.midY))
                    } else {
                        next = pos
                    }
                }
                keyboardAnchor = extending ? (keyboardAnchor ?? pos) : nil
                activeEnd = extending ? next : nil
                select(from: keyboardAnchor ?? next, to: next)
                return
            }
        }
        activeEnd = nil
        keyboardAnchor = nil
        super.keyDown(with: event)
    }
}

/// The property panel and single-dialogue draft use the same plain-text input
/// adapter. Recreate it when the page/layer/lobe key changes, even on copies.
struct LetterField: NSViewRepresentable {
    let studio: Studio
    let target: TextTarget?
    let value: String
    var draft: ((TextMutation) -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let text = StudioTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 60))
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.containerSize = CGSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        text.configure(studio, target: target, value: value)
        text.draft = draft
        text.onSubmit = onSubmit
        text.onCancel = onCancel
        text.setAccessibilityLabel(draft == nil ? "气泡文字" : "校改对白")
        scroll.documentView = text
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let text = view.documentView as? StudioTextView, text.target == target else { return }
        text.draft = draft
        text.onSubmit = onSubmit
        text.onCancel = onCancel
        text.sync(value)
        if let selection = studio.textSelection, selection.target == target,
            draft == nil, !text.preparingLayout, !text.hasMarkedText(), value.containsTextRange(selection.range),
            text.selectedRange() != selection.range
        {
            text.setSelectedRange(selection.range)
        }
    }
    static func dismantleNSView(_ view: NSScrollView, coordinator: ()) {
        (view.documentView as? StudioTextView)?.detach()
    }
}
