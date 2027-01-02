import AppKit
import CoreText

/// One piece corresponds to one source grapheme, even when case conversion
/// changes its UTF-16 length. Words are shaped together, preserving kerning.
private struct Piece: Hashable {
    let original: Character
    let display: String
    let style: InlineStyle
    var digit: Bool { original.isASCII && original.isNumber }
    var latin: Bool {
        original.isLetter && (original.unicodeScalars.first?.value ?? 0) < 0x0250
    }
    var emoji: Bool {
        original.unicodeScalars.contains {
            $0.properties.isEmojiPresentation || $0.value == 0xfe0f || $0.value == 0x200d
        }
    }
}
private enum Orientation: Hashable { case regular, vertical, sideways, pair, upright }
private struct Token: Hashable {
    let pieces: [Piece]
    let orientation: Orientation
    var sourceLength: Int { pieces.reduce(0) { $0 + $1.original.utf16.count } }
    var display: String { pieces.map(\.display).joined() }
}
private struct Paragraph {
    let start: Int
    let tokens: [Token]
}
private struct Shaped {
    let line: CTLine
    let stroke: CTLine?
    let advance: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let ink: CGRect
    let offset: CGPoint
    let rotation: CGFloat
    let xScale: CGFloat
    let offsets: [CGFloat]
    let sizes: [CGFloat]
    var breadth: CGFloat { ascent + descent }
}
private struct Word {
    let token: Token
    let position: Int
    let number: Int?
    let shape: Shaped
    let width: CGFloat
    var end: Int { position + token.sourceLength }
}
private struct TextRow {
    let words: ArraySlice<Word>
    let source: NSRange
    let advance: CGFloat
    let ascent, descent: CGFloat
    let justify: Bool
    var breadth: CGFloat { ascent + descent }
}

struct TextComposer {
    private let request: LayoutRequest
    private let paragraphs: [Paragraph]

    init(_ request: LayoutRequest) {
        self.request = request
        var paragraphs = [Paragraph](), tokens = [Token](), word = [Piece]()
        var utf16 = 0, start = 0, run = 0
        let vertical = request.vertical
        func flush() {
            guard let first = word.first else { return }
            let orientation: Orientation = !vertical ? .regular : (first.digit && word.count <= 2 ? .pair : .sideways)
            tokens.append(Token(pieces: word, orientation: orientation))
            word = []
        }
        for char in request.text {
            if utf16.isMultiple(of: 256) && Task.isCancelled { break }
            if char.isNewline {
                flush()
                paragraphs.append(Paragraph(start: start, tokens: tokens))
                tokens = []
                utf16 += char.utf16.count
                start = utf16
                continue
            }
            while run < request.runs.count && utf16 >= NSMaxRange(request.runs[run].range) { run += 1 }
            let local =
                run < request.runs.count && request.runs[run].startUTF16 <= utf16
                ? request.runs[run].style : InlineStyle()
            let display = request.caps == 1 ? char.uppercased() : (request.caps == 2 ? char.lowercased() : String(char))
            let piece = Piece(original: char, display: display, style: local)
            if piece.latin || piece.digit {
                if vertical, let prior = word.last, prior.digit != piece.digit { flush() }
                word.append(piece)
            } else {
                flush()
                let orientation: Orientation = !vertical ? .regular : (piece.emoji ? .upright : .vertical)
                tokens.append(Token(pieces: [piece], orientation: orientation))
            }
            utf16 += char.utf16.count
        }
        flush()
        paragraphs.append(Paragraph(start: start, tokens: tokens))
        self.paragraphs = paragraphs
    }

    func resolve() -> LayoutResult {
        let proposed = compose(factor: 1)
        guard request.allowFit, !proposed.fits else { return proposed }
        var low = min(1, request.minimum / request.size), high: CGFloat = 1
        if low == 1 { return proposed }
        var best = compose(factor: low)
        guard best.fits else { return best }
        for _ in 0..<16 where (high - low) * request.size > 0.015 {
            if Task.isCancelled { break }
            let middle = (low + high) / 2
            let trial = compose(factor: middle)
            if trial.fits { low = middle; best = trial } else { high = middle }
        }
        return best
    }

    private func compose(factor: CGFloat) -> LayoutResult {
        let r = request
        let fontSize = r.size * factor
        let largest = r.runs.compactMap(\.size).reduce(r.size, max) * factor
        let padding = r.outlineWidth(largest)
        let vertical = r.vertical
        let measure = max(0.001, (vertical ? r.box.height : r.box.width) - padding * 2)
        let track = max(-fontSize * 0.6, r.tracking)
        let spacing = max(-fontSize * 0.6, r.spacing)
        var memo = [Token: Shaped]()
        var fonts = [FontKey: CTFont]()
        func shape(_ token: Token) -> Shaped {
            if let ready = memo[token] { return ready }
            let result = makeShape(token, factor: factor, tracking: track, fonts: &fonts)
            memo[token] = result
            return result
        }
        var rows = [TextRow]()
        var relaxed = false
        for paragraph in paragraphs {
            if Task.isCancelled { break }
            var words = [Word]()
            var position = paragraph.start
            func append(_ token: Token, _ size: Shaped, number: Int?) {
                words.append(
                    Word(
                        token: token, position: position, number: number, shape: size,
                        width: max(0.001, size.advance + track)))
                position += token.sourceLength
            }
            for (i, token) in paragraph.tokens.enumerated() {
                if i.isMultiple(of: 64) && Task.isCancelled { break }
                let item = shape(token)
                if item.advance > measure && token.pieces.count > 1 && token.orientation != .pair {
                    for piece in token.pieces {
                        let part = Token(pieces: [piece], orientation: token.orientation)
                        append(part, shape(part), number: i)
                    }
                } else {
                    append(token, item, number: nil)
                }
            }
            let units = words.map { LineBreaker.Unit(text: $0.token.display, advance: $0.width, word: $0.number) }
            let breaks = LineBreaker(
                units, measure: measure + track, punctuation: r.options.punctuation,
                balanced: r.options.balanced
            ).resolve()
            relaxed = relaxed || breaks.relaxed
            for span in breaks.lines {
                let segment = words[span]
                let advance = max(0, segment.reduce(CGFloat.zero) { $0 + $1.width } - (segment.isEmpty ? 0 : track))
                let ascent = segment.map(\.shape.ascent).max() ?? fontSize * (vertical ? 0.5 : 0.85)
                let descent = segment.map(\.shape.descent).max() ?? fontSize * (vertical ? 0.5 : 0.28)
                let start = segment.first?.position ?? paragraph.start
                let end = segment.last?.end ?? start
                let justify = r.alignment & 8 != 0 && span.upperBound < words.count && segment.count > 1
                rows.append(
                    TextRow(
                        words: segment, source: NSRange(location: start, length: end - start),
                        advance: advance, ascent: ascent, descent: descent, justify: justify))
            }
        }
        let total = rows.reduce(CGFloat.zero) { $0 + $1.breadth } + CGFloat(max(0, rows.count - 1)) * spacing
        let width = rows.map(\.advance).max() ?? 0
        let required = CGSize(
            width: (vertical ? total : width) + 2 * padding,
            height: (vertical ? width : total) + 2 * padding)
        var cross = vertical ? r.box.midX + total / 2 : r.box.midY - total / 2
        var ink = CGRect.null
        var lines = [ComposedLine]()
        for row in rows {
            if Task.isCancelled { break }
            let extra = max(0, measure - row.advance)
            let justification = row.justify ? extra / CGFloat(row.words.count - 1) : 0
            let start = (vertical ? r.box.minY : r.box.minX) + padding
            let shift: CGFloat
            if r.alignment & 1 != 0 || r.alignment & 8 != 0 {
                shift = 0
            } else if r.alignment & 2 != 0 {
                shift = measure - row.advance
            } else {
                shift = (measure - row.advance) * 0.5
            }
            var cursor = start + shift
            let span = row.justify ? measure : row.advance
            let rect =
                vertical
                ? CGRect(x: cross - row.breadth, y: cursor, width: row.breadth, height: span)
                : CGRect(x: cursor, y: cross, width: span, height: row.breadth)
            var glyphs = [GlyphPlacement](), cells = [TextCell]()
            for word in row.words {
                let s = word.shape
                let origin = vertical ? CGPoint(x: rect.midX, y: cursor) : CGPoint(x: cursor, y: cross + row.ascent)
                let anchor = origin + s.offset
                let transform = CGAffineTransform(translationX: anchor.x, y: anchor.y)
                    .rotated(by: s.rotation).scaledBy(x: s.xScale, y: -1)
                let glyphInk = s.ink.isNull ? CGRect.null : s.ink.applying(transform).padded(padding)
                ink = ink.union(glyphInk)
                glyphs.append(GlyphPlacement(face: s.line, border: s.stroke, transform: transform, ink: glyphInk,
                                             source: NSRange(location: word.position, length: word.token.sourceLength)))
                var utf16 = word.position
                for (i, piece) in word.token.pieces.enumerated() {
                    let range = NSRange(location: utf16, length: piece.original.utf16.count)
                    let low = s.offsets[i], high = s.offsets[i + 1]
                    let box: CGRect
                    let pair = word.token.orientation == .pair
                    if pair {
                        box = CGRect(
                            x: anchor.x + low * s.xScale, y: cursor,
                            width: (high - low) * s.xScale, height: s.advance)
                    } else if vertical {
                        box = CGRect(x: rect.minX, y: cursor + low, width: rect.width, height: max(1, high - low))
                    } else {
                        box = CGRect(x: cursor + low, y: rect.minY, width: max(1, high - low), height: rect.height)
                    }
                    cells.append(TextCell(source: range, box: box, size: s.sizes[i], horizontalPair: pair))
                    utf16 += range.length
                }
                cursor += word.width + justification
            }
            lines.append(ComposedLine(source: row.source, rect: rect, glyphs: glyphs, cells: cells))
            cross += (row.breadth + spacing) * (vertical ? -1 : 1)
        }
        return LayoutResult(lines: lines, request: r, factor: factor, required: required, ink: ink, relaxed: relaxed)
    }

    private func firstGlyph(_ line: CTLine) -> CGGlyph? {
        guard let run = (CTLineGetGlyphRuns(line) as? [CTRun])?.first, CTRunGetGlyphCount(run) > 0 else { return nil }
        var glyph: CGGlyph = 0
        CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
        return glyph
    }

    private struct FontKey: Hashable {
        let size: CGFloat
        let bold: Bool
    }
    private func makeShape(
        _ token: Token, factor: CGFloat, tracking: CGFloat,
        fonts: inout [FontKey: CTFont]
    ) -> Shaped {
        let r = request
        let attributed = NSMutableAttributedString()
        var sourceOffsets = [0], sizes = [CGFloat]()
        var strokeWidths = [CGFloat]()
        for (index, piece) in token.pieces.enumerated() {
            let size = r.actual(piece.style, factor: factor)
            let key = FontKey(size: size, bold: piece.style.bold ?? r.bold)
            let font = fonts[key] ?? Lettering.font(r.family, size, key.bold, r.italic)
            fonts[key] = font
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): (piece.style.color ?? r.color).ink,
                .kern: index == token.pieces.count - 1 ? CGFloat.zero : tracking,
            ]
            if r.italic { attributes[.obliqueness] = 0.08 }
            if token.orientation == .vertical {
                attributes[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true
                attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = "zh-Hans"
            }
            attributed.append(NSAttributedString(string: piece.display, attributes: attributes))
            sourceOffsets.append(attributed.length)
            sizes.append(size)
            strokeWidths.append(r.outlineWidth(size))
        }
        var line = CTLineCreateWithAttributedString(NSAttributedString(attributedString: attributed))
        var punctuationFallback: Character?
        if token.orientation == .vertical, let char = token.pieces.first?.original,
            "（《【「『“‘［({[）》】」』”’］)}]，。！？、：；,.!?;:…—".contains(char)
        {
            let ordinary = NSMutableAttributedString(attributedString: attributed)
            ordinary.removeAttribute(
                NSAttributedString.Key(kCTVerticalFormsAttributeName as String),
                range: NSRange(location: 0, length: ordinary.length))
            let horizontal = CTLineCreateWithAttributedString(ordinary)
            if firstGlyph(line) == firstGlyph(horizontal) {
                // Fonts with no vertical alternate (notably Latin fonts for
                // ASCII punctuation) need a cell-centred fallback of our own.
                punctuationFallback = char
                line = horizontal
                attributed.setAttributedString(ordinary)
            }
        }
        var border: CTLine?
        if strokeWidths.contains(where: { $0 > 0 }) {
            for i in sizes.indices {
                let range = NSRange(location: sourceOffsets[i], length: sourceOffsets[i + 1] - sourceOffsets[i])
                attributed.addAttributes(
                    [
                        .strokeWidth: -min(100, strokeWidths[i] * 200 / max(1, sizes[i])),
                        NSAttributedString.Key(kCTStrokeColorAttributeName as String): r.outline.ink,
                    ], range: range)
            }
            border = CTLineCreateWithAttributedString(attributed)
        }
        var asc: CGFloat = 0, desc: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &leading))
        let rawInk = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let ink = rawInk.isEmpty ? CGRect.null : rawInk
        let left = ink.isNull ? 0 : min(0, ink.minX)
        let right = ink.isNull ? width : max(width, ink.maxX)
        let size = sizes.max() ?? r.size * factor
        var advance = max(0.001, right - left)
        var ascent = max(asc + leading / 2, ink.isNull ? 0 : ink.maxY)
        var descent = max(desc + leading / 2, ink.isNull ? 0 : -ink.minY)
        var offset = CGPoint(x: -left, y: 0)
        var xScale: CGFloat = 1, rotation: CGFloat = 0
        switch token.orientation {
        case .regular: break
        case .vertical:
            // Core Text emits the font's vert/vrt2 variants in a horizontal
            // line. Quarter-turn only that glyph, preserving its vertical origin.
            rotation = .pi / 2
            advance = max(size, advance)
            let breadth = max(size / 2, ink.isNull ? 0 : max(abs(ink.minY), abs(ink.maxY)))
            ascent = breadth; descent = breadth
            offset = CGPoint(x: 0, y: -left)
            if let mark = punctuationFallback, !ink.isNull {
                advance = max(size, max(ink.width, ink.height))
                ascent = advance / 2
                descent = ascent
                if "，。、,.！？!?：；:;".contains(mark) {
                    rotation = 0
                    let corner = "，。、,.".contains(mark)
                    let x = corner ? (advance - ink.width) * 0.35 : 0
                    let y = corner ? max(ink.height / 2, advance * 0.25) : advance / 2
                    offset = CGPoint(x: x - ink.midX, y: y + ink.midY)
                } else {
                    offset = CGPoint(x: -ink.midY, y: (advance - width) / 2 - left)
                }
            }
        case .sideways:
            rotation = .pi / 2
            offset = CGPoint(x: (descent - ascent) / 2, y: -left)
            ascent = (ascent + descent) / 2
            descent = ascent
        case .pair, .upright:
            xScale = min(1, size / max(0.001, advance))
            let visualCenter = ink.isNull ? (asc - desc) / 2 : ink.midY
            offset = CGPoint(x: -(left + right) * xScale / 2, y: size / 2 + visualCenter)
            ascent = size / 2; descent = size / 2
            advance = size
        }
        var offsets = sourceOffsets.map { max(0, CTLineGetOffsetForStringIndex(line, $0, nil) - left) }
        offsets[0] = 0
        offsets[offsets.count - 1] = token.orientation == .pair ? right - left : advance
        return Shaped(
            line: line, stroke: border, advance: advance, ascent: ascent, descent: descent,
            ink: ink, offset: offset, rotation: rotation, xScale: xScale, offsets: offsets, sizes: sizes)
    }
}
