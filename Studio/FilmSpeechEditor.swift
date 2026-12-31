import AppKit
import SwiftUI

/// Plain text for copy, undo, IME and the API. The colored tag borders are
/// decorations only, so the selection stays in the user's UTF-16 coordinates.
private final class SpeechTextView: NSTextView {
    static let accent = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.88, green: 0.56, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.66, green: 0.19, blue: 0.77, alpha: 1)
    }
    private var tags = [NSRange]()
    var focusLine: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        super.mouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { focusLine?() }
        return result
    }

    func decorate() {
        guard let layoutManager, !hasMarkedText() else { return }
        let range = NSRange(location: 0, length: string.utf16.count)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        tags = SpeechTags.ranges(string)
        for span in tags {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: Self.accent, forCharacterRange: span)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !hasMarkedText(), let layoutManager, let textContainer else { return }
        if string.isEmpty && window?.firstResponder !== self {
            ("在这里输入旁白或粘贴朗读稿…" as NSString).draw(
                at: NSPoint(x: textContainerOrigin.x + 3, y: textContainerOrigin.y),
                withAttributes: [
                    .font: font ?? NSFont.systemFont(ofSize: 16),
                    .foregroundColor: NSColor.placeholderTextColor,
                ])
        }
        Self.accent.withAlphaComponent(0.32).setStroke()
        for span in tags where NSMaxRange(span) <= string.utf16.count {
            let glyphs = layoutManager.glyphRange(forCharacterRange: span, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: textContainer
            ) { rect, _ in
                let box = rect.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)
                    .insetBy(dx: -1.5, dy: 0)
                guard box.intersects(dirtyRect) else { return }
                let path = NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5)
                path.lineWidth = 0.8
                path.stroke()
            }
        }
    }
}

struct SpeechEditor: NSViewRepresentable {
    let line: SpeechLine
    let text: String
    let focused: () -> Void

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: SpeechEditor
        var updating = false
        let undo = UndoManager()
        init(_ owner: SpeechEditor) { self.owner = owner }
        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? SpeechTextView, !updating else { return }
            owner.line.setReading(view.string)
            owner.line.insertion = view.selectedRange().location
            view.decorate()
            view.invalidateIntrinsicContentSize()
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? SpeechTextView, !updating, view.window?.firstResponder === view
            else { return }
            owner.line.insertion = view.selectedRange().location
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextView {
        let view = SpeechTextView(frame: .zero)
        view.isRichText = false
        view.importsGraphics = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 16)
        view.textColor = .labelColor
        view.insertionPointColor = .labelColor
        view.allowsUndo = true
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        view.textContainerInset = NSSize(width: 0, height: 3)
        view.textContainer?.lineFragmentPadding = 3
        view.textContainer?.widthTracksTextView = true
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 6
        view.defaultParagraphStyle = style
        view.typingAttributes = [.font: view.font!, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        view.delegate = context.coordinator
        view.setAccessibilityLabel("朗读稿")
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ nsView: NSTextView, context: Context) {
        guard let view = nsView as? SpeechTextView else { return }
        context.coordinator.owner = self
        view.focusLine = focused
        if view.isEditable != context.environment.isEnabled { view.isEditable = context.environment.isEnabled }
        guard !view.hasMarkedText(), view.string != text else { return }
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        context.coordinator.undo.removeAllActions()
        view.string = text
        view.setSelectedRange(NSRange(location: min(max(0, line.insertion), text.utf16.count), length: 0))
        view.decorate()
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 6 else { return nil }
        // SwiftUI may ask for a size before AppKit has installed the new
        // string or after sidebar resizing. Measure the proposed content,
        // never the stale layout of the old view.
        let value = text.last?.isNewline == true ? text + "\u{200B}" : text
        let bounds = (value as NSString).boundingRect(
            with: NSSize(width: width - 6, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: view.typingAttributes)
        return CGSize(width: width, height: max(30, ceil(bounds.height + 2 * view.textContainerInset.height + 3)))
    }
}
