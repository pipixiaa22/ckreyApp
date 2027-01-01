import AppKit
import SwiftUI

enum PostTopics {
    // Require the terminating space, tab or newline. UTF-16 ranges match TextKit.
    private static let pattern = try! NSRegularExpression(pattern: #"(?<![#＃])[#＃][^\s#＃]+(?=\s)"#)

    static func ranges(in text: String) -> [NSRange] {
        pattern.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map(\.range)
    }
}

/// The editor owns only plain text. Topic styling never enters the pasteboard,
/// the undo stack or the message sent to the browser.
final class TopicTextView: NSTextView {
    private var topics: [NSRange] = []
    private static let ink = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.48, green: 0.76, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.02, green: 0.32, blue: 0.71, alpha: 1)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The application's Undo menu targets artwork and is disabled in a sheet.
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if isEditable, window?.firstResponder === self, !hasMarkedText(),
           flags == .command || flags == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "z" {
            if flags.contains(.shift) { undoManager?.redo() } else { undoManager?.undo() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func highlight() {
        guard !hasMarkedText(), let layoutManager else { return }
        let all = NSRange(location: 0, length: string.utf16.count)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        topics = PostTopics.ranges(in: string)
        for range in topics {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: Self.ink, forCharacterRange: range)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if !hasMarkedText(), let layoutManager, let textContainer {
            let origin = textContainerOrigin
            NSColor.systemBlue.withAlphaComponent(0.15).setFill()
            for range in topics where NSMaxRange(range) <= string.utf16.count {
                let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs,
                    withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer
                ) { rect, _ in
                    let box = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1.5, dy: 0.5)
                    if dirtyRect.intersects(box) { NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill() }
                }
            }
        }
        super.draw(dirtyRect)
        if string.isEmpty && !hasMarkedText() {
            ("输入描述，#话题 后加空格" as NSString).draw(
                at: NSPoint(x: textContainerOrigin.x + 4, y: textContainerOrigin.y),
                withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor])
        }
    }
}

struct TopicEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: TopicEditor
        let undo = UndoManager()
        init(_ owner: TopicEditor) { self.owner = owner }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        func textDidBeginEditing(_ notification: Notification) { owner.focused = true }
        func textDidEndEditing(_ notification: Notification) {
            owner.focused = false
            textDidChange(notification)
        }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? TopicTextView, !view.hasMarkedText() else { return }
            if owner.text != view.string { owner.text = view.string }
            view.highlight()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let view = TopicTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        view.isRichText = false
        view.importsGraphics = false
        view.drawsBackground = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.allowsUndo = true
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.textContainer?.lineFragmentPadding = 4
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        view.defaultParagraphStyle = paragraph
        view.font = .systemFont(ofSize: 13)
        view.textColor = .labelColor
        view.insertionPointColor = .labelColor
        view.setAccessibilityLabel("作品描述")
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TopicTextView else { return }
        context.coordinator.owner = self
        if view.isEditable != context.environment.isEnabled { view.isEditable = context.environment.isEnabled }
        guard !view.hasMarkedText(), view.string != text else { return }
        view.string = text
        context.coordinator.undo.removeAllActions()
        view.highlight()
    }
}
