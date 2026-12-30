import Foundation

/// Ranges use the same half-open UTF-16 coordinates as NSTextView. Every
/// public mutation validates graphemes first, including after IME composition.
extension Balloon {
    func partitions(lobe: Int, range: NSRange) -> [TextRun] {
        guard range.length > 0, string(lobe).containsTextRange(range) else { return [] }
        var result = [TextRun]()
        var cursor = range.location
        let end = NSMaxRange(range)
        for run in runs where run.lobe == lobe && NSIntersectionRange(range, run.range).length > 0 {
            let slice = NSIntersectionRange(range, run.range)
            if cursor < slice.location {
                result.append(TextRun(lobe: lobe, startUTF16: cursor, lengthUTF16: slice.location - cursor))
            }
            result.append(TextRun(lobe: lobe, range: slice, style: run.style))
            cursor = NSMaxRange(slice)
        }
        if cursor < end { result.append(TextRun(lobe: lobe, startUTF16: cursor, lengthUTF16: end - cursor)) }
        return result
    }

    mutating func styleText(_ range: NSRange, lobe: Int, change: (inout InlineStyle) -> Void) {
        guard (0..<max(1, lobeCount)).contains(lobe), range.length > 0,
            string(lobe).containsTextRange(range)
        else { return }
        let replacements = partitions(lobe: lobe, range: range).map { part -> TextRun in
            var style = part.style
            change(&style)
            return TextRun(lobe: lobe, range: part.range, style: style)
        }
        guard replacements.allSatisfy({ $0.style.inherited || $0.validStyle }) else { return }
        var next = fragments(excluding: range, lobe: lobe, shift: 0)
        next.append(contentsOf: replacements)
        runs = Self.merged(next)
        if !runs.isEmpty { enableLayout() }
    }

    private func fragments(excluding range: NSRange, lobe: Int, shift: Int) -> [TextRun] {
        var result = [TextRun]()
        for run in runs {
            guard run.lobe == lobe else { result.append(run); continue }
            let start = run.startUTF16, end = NSMaxRange(run.range)
            let left = min(end, range.location)
            let right = max(start, NSMaxRange(range))
            if left > start {
                result.append(
                    TextRun(lobe: lobe, range: NSRange(location: start, length: left - start), style: run.style))
            }
            if end > right {
                result.append(
                    TextRun(lobe: lobe, range: NSRange(location: right + shift, length: end - right), style: run.style))
            }
        }
        return result
    }

    private static func merged(_ input: [TextRun]) -> [TextRun] {
        var result = [TextRun]()
        for run in input.sorted(by: { ($0.lobe, $0.startUTF16) < ($1.lobe, $1.startUTF16) })
        where !run.style.inherited && run.lengthUTF16 > 0 {
            if let last = result.last, last.lobe == run.lobe, last.style == run.style,
                NSMaxRange(last.range) == run.startUTF16
            {
                result[result.count - 1].lengthUTF16 += run.lengthUTF16
            } else {
                result.append(run)
            }
        }
        return result
    }

    @discardableResult
    mutating func replaceText(_ range: NSRange, with replacement: String, lobe: Int) -> Bool {
        guard (0..<max(1, lobeCount)).contains(lobe) else { return false }
        let previous = string(lobe)
        guard previous.containsTextRange(range), let slice = Range(range, in: previous) else { return false }
        let value = previous.replacingCharacters(in: slice, with: replacement)
        if value.utf16.elementsEqual(previous.utf16) { return false }
        if !runs.isEmpty {
            let count = replacement.utf16.count
            var next = fragments(excluding: range, lobe: lobe, shift: count - range.length)
            if count > 0,
                let containing = runs.first(where: { run in
                    guard run.lobe == lobe else { return false }
                    if range.length == 0 {
                        return run.startUTF16 < range.location && range.location < NSMaxRange(run.range)
                    }
                    return run.startUTF16 <= range.location && NSMaxRange(range) <= NSMaxRange(run.range)
                })
            {
                next.append(
                    TextRun(
                        lobe: lobe, range: NSRange(location: range.location, length: count), style: containing.style))
            }
            // A combining mark or ZWJ can join the newly inserted text to an
            // adjacent cluster. Keep the base character's attributes.
            let edges = value.graphemeBoundaries.sorted()
            func ceiling(_ offset: Int) -> Int {
                var lo = 0, hi = edges.count - 1
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if edges[mid] < offset { lo = mid + 1 } else { hi = mid }
                }
                return edges[lo]
            }
            runs = Self.merged(
                next.map { run in
                    guard run.lobe == lobe else { return run }
                    let start = ceiling(run.startUTF16), end = ceiling(NSMaxRange(run.range))
                    return TextRun(lobe: lobe, range: NSRange(location: start, length: end - start), style: run.style)
                })
        }
        storeText(value, lobe: lobe)
        return true
    }

    mutating func setText(_ value: String, lobe: Int = 0) {
        guard (0..<max(1, lobeCount)).contains(lobe) else { return }
        guard !runs.isEmpty else { storeText(value, lobe: lobe); return }
        // Fallback for a whole-string callback. The shared text editor supplies
        // the exact replacement range whenever AppKit provides one.
        let old = string(lobe)
        var a = old.startIndex, b = value.startIndex, c = old.endIndex, d = value.endIndex
        while a < c && b < d && String(old[a]).utf16.elementsEqual(String(value[b]).utf16) {
            old.formIndex(after: &a)
            value.formIndex(after: &b)
        }
        while c > a && d > b {
            let x = old.index(before: c), y = value.index(before: d)
            guard String(old[x]).utf16.elementsEqual(String(value[y]).utf16) else { break }
            c = x
            d = y
        }
        replaceText(NSRange(a..<c, in: old), with: String(value[b..<d]), lobe: lobe)
    }

    /// A shape change uses the original joined text as its coordinate space.
    /// Extra paragraphs stay in the final lobe rather than disappearing.
    mutating func migrateLobes(from old: Balloon) {
        guard old.lobeCount != lobeCount else { return }
        let pieces = (0..<max(1, old.lobeCount)).map(old.string)
        let joined = pieces.joined(separator: "\n")
        if joined == "输入文字…" && old.runs.isEmpty && lobeCount > 0 {
            lobes = Array(repeating: "", count: lobeCount)
            text = ""
            return
        }
        if lobeCount > 0 {
            lobes = joined.split(separator: "\n", maxSplits: lobeCount - 1, omittingEmptySubsequences: false).map(
                String.init)
            while lobes.count < lobeCount { lobes.append("") }
            text = lobes.joined(separator: "\n")
        } else {
            lobes = []
            text = joined
        }
        var output = [TextRun]()
        for run in old.runs {
            let prior = pieces.prefix(run.lobe).reduce(0) { $0 + $1.utf16.count + 1 }
            let global = NSRange(location: prior + run.startUTF16, length: run.lengthUTF16)
            var base = 0
            for index in 0..<max(1, lobeCount) {
                let length = string(index).utf16.count
                let intersection = NSIntersectionRange(global, NSRange(location: base, length: length))
                if intersection.length > 0 {
                    let local = NSRange(location: intersection.location - base, length: intersection.length)
                    output.append(TextRun(lobe: index, range: local, style: run.style))
                }
                base += length + 1
            }
        }
        runs = Self.merged(output)
        fit_display = []
    }
}
