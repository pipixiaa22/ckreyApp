import Foundation

enum SpeechTags {
    // Short directions only. Preserve user text and tag spelling in the
    // request, even if an expression is not in the suggestions below.
    static let expression = try! NSRegularExpression(pattern: #"\[[^\[\]\r\n]{1,64}\]"#)
    static let suggestions = [
        ("轻声", "[softly]"), ("耳语", "[whispers]"), ("犹豫", "[hesitates]"),
        ("好奇", "[curious]"), ("惊喜", "[surprised]"), ("兴奋", "[excited]"),
        ("笑声", "[laughs]"), ("叹气", "[sighs]"), ("害羞", "[embarrassed]"),
        ("难过", "[sad]"), ("生气", "[angry]"), ("大喊", "[shouts]"),
    ]
    static func ranges(_ text: String) -> [NSRange] {
        expression.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map(\.range)
    }
    static func insert(_ tag: String, in row: SpeechLine) {
        var offset = min(max(0, row.insertion), row.reading.utf16.count)
        if let span = ranges(row.reading).first(where: { NSLocationInRange(offset, $0) }) {
            offset = span.location
        }
        let text = row.reading as NSString
        if offset < text.length { offset = text.rangeOfComposedCharacterSequence(at: offset).location }
        row.setReading(text.replacingCharacters(in: NSRange(location: offset, length: 0), with: tag + " "))
        row.insertion = offset + tag.utf16.count + 1
    }

    /// A deterministic local suggestion, never an additional network call.
    static func suggest(_ text: String) -> String {
        guard ranges(text).isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        let tag: String
        if ["悄悄", "秘密", "小声", "嘘", "轻点"].contains(where: text.contains) {
            tag = "[whispers]"
        } else if text.contains("哈哈") || text.contains("嘻嘻") {
            tag = "[laughs]"
        } else if text.contains("……") || text.contains("...") || text.contains("…") {
            tag = "[hesitates]"
        } else if text.hasPrefix("唉") || text.contains("可惜") {
            tag = "[sighs]"
        } else if text.contains("？") || text.contains("?") {
            tag = "[curious]"
        } else if text.contains("！") || text.contains("!") {
            tag = "[excited]"
        } else {
            tag = "[softly]"
        }
        return tag + " " + text
    }

    /// Some timestamp responses echo audio directions. Skip their glyphs
    /// when mapping to the visible comic, but retain the measured audio gaps.
    static func removingDirections(_ value: FilmAlignment) -> FilmAlignment {
        let ranges = ranges(value.units.map(\.text).joined())
        guard !ranges.isEmpty else { return value }
        var offset = 0
        var index = 0
        var cleaned = value
        cleaned.units = value.units.compactMap { unit in
            let count = unit.text.utf16.count
            defer { offset += count }
            while index < ranges.count && NSMaxRange(ranges[index]) <= offset { index += 1 }
            guard index < ranges.count, ranges[index].location < offset + count else { return unit }
            var copy = unit
            let content = NSMutableString(string: unit.text)
            let span = NSRange(location: offset, length: count)
            var last = index
            while last < ranges.count && ranges[last].location < NSMaxRange(span) { last += 1 }
            for range in ranges[index..<last].reversed() {
                let overlap = NSIntersectionRange(range, span)
                content.deleteCharacters(in: NSRange(location: overlap.location - offset, length: overlap.length))
            }
            copy.text = content as String
            return copy.text.isEmpty ? nil : copy
        }
        return cleaned
    }
}
