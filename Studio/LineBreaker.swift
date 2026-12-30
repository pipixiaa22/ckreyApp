import Foundation

/// A candidate is a grapheme or an indivisible word that fits the measure.
/// The caller has already shaped it with the actual font and style.
struct LineBreaker {
    struct Unit {
        let text: String
        let advance: CGFloat
        let word: Int?
    }
    struct Breaks {
        let lines: [Range<Int>]
        let relaxed: Bool
    }
    private static let open = Set("（《【「『“‘〈〔〖［｛([{«‹")
    private static let unitSuffixes = Set("元角分年月日号时秒米克斤升吨岁条次个页章集卷话层度℃℉％%㎏㎞㎝")
    private static let close = Set("，。！？、：；）》】」』”’％〉〕〗］｝,.!?;:%)]}»›")
    let units: [Unit]
    let measure: CGFloat
    let balanced: Bool
    private let allowed: [Bool]
    private let prefix: [CGFloat]

    init(_ units: [Unit], measure: CGFloat, punctuation: Bool, balanced: Bool) {
        self.units = units
        self.measure = max(0.001, measure)
        self.balanced = balanced
        var prefix: [CGFloat] = [0], legal = Array(repeating: true, count: units.count + 1)
        var repeated = 0
        for i in units.indices {
            prefix.append(prefix[i] + max(0.001, units[i].advance))
            guard punctuation, i > 0, let left = units[i - 1].text.last, let right = units[i].text.first else {
                continue
            }
            if left == right && (left == "…" || left == "—") {
                repeated += 1
                if !repeated.isMultiple(of: 2) { legal[i] = false }
            } else {
                repeated = 0
                if Self.open.contains(left) || Self.close.contains(right) { legal[i] = false }
            }
        }
        self.prefix = prefix
        allowed = legal
    }

    func resolve() -> Breaks {
        let count = units.count
        guard count > 0 else { return Breaks(lines: [0..<0], relaxed: false) }
        if prefix[count] <= measure + 0.0001 { return Breaks(lines: [0..<count], relaxed: false) }
        if count > 512 { return windowed() }
        // For a fixed line count, minimising squared slack is equivalent to
        // minimising squared deviations from the mean line length. The first
        // ordering key is always the number of lines, never the raggedness.
        var lines = Array(repeating: Int.max, count: count + 1)
        var costs = Array(repeating: CGFloat.infinity, count: count + 1)
        var next = Array(repeating: 0, count: count)
        lines[count] = 0
        costs[count] = 0
        for i in (0..<count).reversed() where allowed[i] {
            for end in (i + 1)...count {
                let width = prefix[end] - prefix[i]
                if width > measure + 0.0001 { break }
                guard allowed[end], lines[end] != Int.max else { continue }
                let total = lines[end] + 1
                let slack = measure - width
                var cost = balanced ? costs[end] + slack * slack : 0
                if balanced, end == count, end - i == 1, units[i].text.count == 1 {
                    cost += measure * measure * 0.8
                }
                if end < count {
                    let before = units[end - 1], after = units[end]
                    let splitsWord = before.word != nil && before.word == after.word
                    let separatesUnit =
                        before.text.last?.isNumber == true && after.text.first.map(Self.unitSuffixes.contains) == true
                    if splitsWord || separatesUnit { cost += measure * measure }
                }
                let better = balanced ? cost < costs[i] - 0.0001 : cost <= costs[i]
                if total < lines[i] || (total == lines[i] && better) {
                    lines[i] = total
                    costs[i] = cost
                    next[i] = end
                }
            }
        }
        if lines[0] == Int.max { return windowed() }
        var rows = [Range<Int>]()
        var i = 0
        while i < count {
            let end = max(i + 1, next[i])
            rows.append(i..<end)
            i = end
        }
        return Breaks(lines: rows, relaxed: false)
    }

    // Bound work for pasted paragraphs. An impossible break consumes at
    // least one complete grapheme. Mark it for fitting and overflow feedback.
    private func windowed() -> Breaks {
        var rows = [Range<Int>]()
        var i = 0, relaxed = false
        let count = units.count
        while i < count {
            var limit = i
            while limit < count && prefix[limit + 1] - prefix[i] <= measure + 0.0001 { limit += 1 }
            if limit == i { limit += 1; relaxed = true }
            var end = limit
            if limit < count {
                while end > i && !allowed[end] { end -= 1 }
                if end == i { end = limit; relaxed = true }
                if balanced && end > i + 1 {
                    let remaining = prefix[count] - prefix[i]
                    let target = remaining / ceil(remaining / measure)
                    var score = abs(prefix[end] - prefix[i] - target)
                    for j in max(i + 1, end - 24)..<end where allowed[j] {
                        let candidate = abs(prefix[j] - prefix[i] - target)
                        if candidate < score { end = j; score = candidate }
                    }
                }
            }
            rows.append(i..<end)
            i = end
        }
        return Breaks(lines: rows, relaxed: relaxed)
    }
}
