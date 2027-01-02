import AppKit
import Combine
import CoreText

enum Lettering {
    static func registerFonts() { _ = register }
    private static let register: Void = {
        let folder = Bundle.main.resourceURL?.appendingPathComponent("fonts")
        let local = URL(fileURLWithPath: "fonts", isDirectory: true)
        let fm = FileManager.default
        let directory = folder.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil } ?? local
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()
    static func font(_ family: String, _ size: CGFloat, _ bold: Bool, _ italic: Bool) -> CTFont {
        let base = CTFontCreateWithName(RenderFonts.shared.resolved(family) as CFString, size, nil)
        var traits = CTFontSymbolicTraits()
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        return CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, [.traitItalic, .traitBold]) ?? base
    }
    struct Line {
        let ct: CTLine
        let width: CGFloat, height: CGFloat, baseline: CGFloat
        let text: String
        let size: CGFloat
        init(_ line: CTLine, text: String, size: CGFloat) {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            height = max(size, ascent + descent + leading)
            baseline = ascent + leading / 2
            ct = line
            self.text = text
            self.size = size
        }
    }
    final class Layout {
        let lines: [Line]
        let spacing: CGFloat
        var height: CGFloat {
            lines.reduce(CGFloat.zero) { $0 + $1.height } + CGFloat(max(0, lines.count - 1)) * spacing
        }
        var width: CGFloat { lines.map(\.width).max() ?? 0 }
        init(_ lines: [Line], spacing: CGFloat) {
            self.lines = lines
            self.spacing = spacing
        }
    }
    // NSCache supports concurrent access. A published layout is immutable.
    private final class LayoutCache: @unchecked Sendable {
        let entries = NSCache<NSString, Layout>()
        init() { entries.countLimit = 300 }
    }
    private static let layouts = LayoutCache()
    static func clearCache() { layouts.entries.removeAllObjects() }
    private static func attributes(_ b: Balloon, _ size: CGFloat) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [
            .font: font(b.family, size, b.bold, b.italic), .kern: b.letter_spacing,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): b.text_color.ink,
        ]
        if b.italic { a[.obliqueness] = 0.08 }
        let stroke = b.style == "caption" ? b.border_width : max(b.text_outline_width, b.text_halo ? size * 0.045 : 0)
        if stroke > 0 {
            a[.strokeWidth] = -min(100, stroke * 200 / max(1, size))
            a[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] =
                (b.style == "caption" ? b.border : b.outline).ink
        }
        return a
    }
    private static func typeset(_ b: Balloon, _ text: String, width: CGFloat, size: CGFloat) -> Layout {
        let attrs = attributes(b, size)
        var lines = [Line]()
        for part in text.components(separatedBy: "\n") {
            let str = (part.isEmpty ? " " : part) as NSString
            let attributed = NSAttributedString(string: str as String, attributes: attrs)
            let ts = CTTypesetterCreateWithAttributedString(attributed)
            var start = 0
            while start < str.length {
                var length = CTTypesetterSuggestLineBreak(ts, start, Double(max(1, width)))
                if length == 0 { length = str.rangeOfComposedCharacterSequence(at: start).length }
                let line = CTTypesetterCreateLine(ts, CFRange(location: start, length: length))
                let slice = str.substring(with: NSRange(location: start, length: length))
                lines.append(Line(line, text: slice, size: size))
                start += length
                if lines.count > 4096 { break }
            }
            if lines.count > 4096 { break }
        }
        return Layout(lines, spacing: max(-size * 0.6, b.line_spacing))
    }
    static func layout(_ b: Balloon, _ raw: String, in box: CGRect) -> Layout {
        let text = b.capitalization == 1 ? raw.uppercased() : (b.capitalization == 2 ? raw.lowercased() : raw)
        let key =
            "\(b.font)|\(b.font_pt)|\(b.style)|\(b.fill)|\(b.text_color)|\(b.border)|\(b.border_width)|\(b.text_outline_width)|\(b.outline)|\(b.text_halo)|\(b.letter_spacing)|\(b.line_spacing)|\(box.size)|\(b.fit_mode)|\(b.fit_display)|\(text)"
            as NSString
        if let hit = layouts.entries.object(forKey: key) { return hit }
        let result: Layout
        if b.fit_mode && !b.fit_display.isEmpty {
            let lines = b.fit_display.map { f in
                let a = NSAttributedString(string: f.text, attributes: attributes(b, CGFloat(f.size)))
                let line = CTLineCreateWithAttributedString(a)
                let justified = f.justify ? CTLineCreateJustifiedLine(line, 1, box.width) : nil
                return Line(justified ?? line, text: f.text, size: CGFloat(f.size))
            }
            result = Layout(lines, spacing: b.line_spacing)
        } else {
            let requested = CGFloat(b.font_pt)
            let limit = b.fit_mode ? min(box.height, 4096) : requested
            var low: CGFloat = 1
            var high = max(1, limit)
            var chosen = typeset(b, text, width: box.width, size: high)
            if chosen.height > box.height + 0.1 || chosen.width > box.width + 0.1 {
                for _ in 0..<11 {
                    let mid = (low + high) / 2
                    let candidate = typeset(b, text, width: box.width, size: mid)
                    if candidate.height <= box.height && candidate.width <= box.width { low = mid } else { high = mid }
                }
                chosen = typeset(b, text, width: box.width, size: low)
            }
            result = chosen
        }
        layouts.entries.setObject(result, forKey: key)
        return result
    }
    static func draw(_ b: Balloon, in c: CGContext, hideLobe: Int? = nil, reveal: [Int: FilmInk] = [:]) {
        for (i, box) in b.textBoxes.enumerated() where i != hideLobe {
            let text = b.string(i)
            guard !text.isEmpty else { continue }
            let ink = reveal[i]
            if ink?.hidden == true { continue }
            if b.usesNewLayout {
                composed(b, lobe: i).draw(b, in: c, reveal: ink)
                continue
            }
            let result = layout(b, text, in: box)
            let opacity = ink?.legacy(b, text: text, lines: result.lines)
            var y = box.midY - result.height / 2
            for (n, line) in result.lines.enumerated() {
                let justify = b.text_alignment & 8 != 0 && n < result.lines.count - 1
                var x = box.midX - line.width / 2
                if b.text_alignment & 1 != 0 || b.text_alignment & 8 != 0 { x = box.minX }
                if b.text_alignment & 2 != 0 { x = box.maxX - line.width }
                if b.style == "text" && b.line_bars {
                    let pad = line.size * 0.18
                    let rect = CGRect(
                        x: x - pad, y: y - 0.4 * pad, width: line.width + 2 * pad, height: line.height + 0.8 * pad)
                    c.paint(
                        CGPath(roundedRect: rect, cornerWidth: pad, cornerHeight: pad, transform: nil), fill: b.fill.ink
                    )
                }
                c.saved {
                    c.translateBy(x: x, y: y + line.baseline)
                    c.scaleBy(x: 1, y: -1)
                    c.textMatrix = .identity
                    c.textPosition = .zero
                    let row = justify ? CTLineCreateJustifiedLine(line.ct, 1, box.width) : nil
                    let outlined = b.text_outline_width > 0 || b.style == "caption" || b.text_halo
                    FilmInk.draw(row ?? line.ct, in: c, alpha: opacity?[n], colorFace: !outlined)
                    // Core Text centres strokes on the glyph boundary. Paint a
                    // solid face last so thick outlines never cover thin CJK stems.
                    if outlined {
                        var front = b
                        front.text_outline_width = 0
                        front.text_halo = false
                        front.border_width = 0
                        let face = NSAttributedString(string: line.text, attributes: attributes(front, line.size))
                        c.setShadow(offset: .zero, blur: 0, color: nil)
                        c.textPosition = .zero
                        let label = CTLineCreateWithAttributedString(face)
                        let aligned = justify ? CTLineCreateJustifiedLine(label, 1, box.width) : nil
                        FilmInk.draw(aligned ?? label, in: c, alpha: opacity?[n])
                    }
                }
                y += line.height + result.spacing
            }
        }
    }
    static func label(
        _ text: String, in box: CGRect, size: CGFloat, color: String, family: String = "PingFang SC", context: CGContext,
        ink: FilmInk? = nil
    ) {
        var b = Balloon()
        b.style = "text"
        b.rect = box
        b.setFont(family, size: max(1, Int(size)), bold: true, italic: false)
        b.text = text
        b.text_color = color
        draw(b, in: context, reveal: ink.map { [0: $0] } ?? [:])
    }
}

extension Lettering {
    // Resolve content-driven heights on edits, never when reading an existing
    // project. Fit runs are kept in the v1 document so Qt can also draw them.
    static func reflow(_ b: inout Balloon, canvas: CGRect) {
        guard !b.usesNewLayout, b.style == "text", let box = b.textBoxes.first else { return }
        let text = b.capitalization == 1 ? b.text.uppercased() : b.text
        if b.fit_mode {
            b.fit_display = []
            guard !text.isEmpty else { return }
            let compact = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(
                separator: " ")
            let result = layout(b, compact, in: box)
            var sizes = [FittedLine]()
            let space = max(1, box.height - CGFloat(max(0, result.lines.count - 1)) * b.line_spacing)
            let lineHeight = space / CGFloat(max(1, result.lines.count))
            for (i, line) in result.lines.enumerated() {
                let heightLimit = line.size * lineHeight / max(1, line.height)
                let widthLimit = line.size * box.width / max(1, line.width)
                var size = Int(min(widthLimit, heightLimit)).bounded(1, 4096)
                let last = i == result.lines.count - 1
                if last, let previous = sizes.last { size = min(size, previous.size) }
                sizes.append(FittedLine(line.text.trimmingCharacters(in: .whitespaces), size, !last))
            }
            b.fit_display = sizes
        } else if !b.text_manual_h {
            let result = typeset(b, text, width: box.width, size: CGFloat(b.font_pt))
            let h = min(max(12, ceil(result.height / 0.96) + CGFloat(b.font_pt) * 0.22), canvas.height * 0.92)
            b.rect.origin.y = b.rect.midY - h / 2
            b.rect.size.height = h
        }
    }
}
