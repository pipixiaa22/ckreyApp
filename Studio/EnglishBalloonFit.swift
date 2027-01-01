import Foundation
import CoreGraphics

/// Layout proposals are transient values. Every measurement uses the same
/// font shaping, stroke and per-lobe text boxes as the final renderer.
enum EnglishBalloonFit {
    private struct Measure {
        var scale: CGFloat = 1
        var height: CGFloat = 1
        var overflow = false
        var split = false

        init(_ bubble: Balloon, fit: Bool) {
            for (i, box) in bubble.textBoxes.enumerated() where !bubble.string(i).isEmpty {
                let layout = Lettering.composed(bubble, lobe: i, allowFit: fit)
                scale = min(scale, layout.factor)
                height = max(height, layout.required.height / max(1, box.height))
                overflow = overflow || layout.overflow
                let text = bubble.string(i) as NSString
                for row in layout.lines.dropLast() {
                    let end = NSMaxRange(row.source)
                    guard end > 0, end < text.length else { continue }
                    func letter(_ c: unichar) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
                    if letter(text.character(at: end-1)) && letter(text.character(at: end)) {
                        split = true
                        break
                    }
                }
            }
        }
        var ideal: Bool { !overflow && !split && scale == 1 }
        var quality: CGFloat {
            if overflow { return -height }
            return scale - (split ? 0.15 : 0)
        }
    }

    /// Include the actual outline (clouds and bursts can extend past rect).
    static func footprint(_ item: Element) -> CGRect {
        let b = item.bubble
        let body = BalloonPaths.shared.body(b.style, b.rect, seed: b.ink_seed)
        return b.rect.union(body.boundingBoxOfPath).padded(b.border_width / 2).applying(item.pose.transform)
    }

    static func adjusted(_ item: Element, original: Balloon, in art: Artwork) -> Element {
        let b = item.bubble
        guard !art.lockedIDs.contains(item.id), b.tailed || b.style == "info",
              b.inset == nil, !Task.isCancelled else { return item }
        let transform = item.pose.transform
        guard abs(transform.a * transform.d - transform.b * transform.c) > 1e-9 else { return item }
        let initial = Measure(b, fit: true)
        if initial.ideal {
            // Tighten a single spacious speech balloon only for a substantially
            // shorter translation. Leave designed signs and linked shapes alone.
            guard b.tailed, b.lobeCount == 0 else { return item }
            let before = Lettering.composed(original, lobe: 0).required
            let after = Lettering.composed(b, lobe: 0).required
            let box = b.textBoxes[0]
            guard after.width * after.height < 0.55 * before.width * before.height,
                  after.width < box.width * 0.60, after.height < box.height * 0.55 else { return item }
            var compact = item
            compact.bubble.rect = CGRect(center: b.rect.center, size: b.rect.size.scaled(0.85))
            guard Measure(compact.bubble, fit: false).ideal,
                  footprint(item).padded(0.01).contains(footprint(compact)) else { return item }
            return compact
        }

        let originalBox = footprint(item)
        var limit = art.rect
        if let panel = art.page?.panels.first(where: { $0.rect.contains(originalBox) }) {
            limit = limit.intersection(panel.rect)
        }
        let neighbors = art.layers.filter {
            $0.id != item.id && $0.kind == .bubble && $0.pose.visible && $0.pose.opacity > 0
        }.map(footprint) + art.memeRects
        let body = BalloonPaths.shared.body(b.style, b.rect, seed: b.ink_seed)
        // The renderer omits tails with at most three points of clearance.
        func clearsEdge(_ tip: CGPoint, _ path: CGPath) -> Bool {
            let inward = b.rect.center - tip
            return inward.length > 4 && !path.contains(tip) && !path.contains(tip + inward * (4 / inward.length))
        }
        let exposed = b.tailVisible ? b.tips.prefix(b.tail_count).indices.filter { !body.contains(b.tips[$0]) } : []

        func place(width: CGFloat, height: CGFloat) -> Element? {
            let size = CGSize(width: b.rect.width * width, height: b.rect.height * height)
            guard size.safe else { return nil }
            var proposal = item
            proposal.bubble.rect = CGRect(center: b.rect.center, size: size)
            let frame = footprint(proposal)
            guard frame.width <= limit.width, frame.height <= limit.height else { return nil }

            // Keep the old body covered. Try centering first, then anchor at
            // an edge so available space on the opposite side can be used.
            let visible = originalBox.intersection(limit)
            guard !visible.isEmpty else { return nil }
            let left = max(limit.minX, visible.maxX - frame.width)
            let right = min(limit.maxX - frame.width, visible.minX)
            let top = max(limit.minY, visible.maxY - frame.height)
            let bottom = min(limit.maxY - frame.height, visible.minY)
            guard left <= right + 0.01, top <= bottom + 0.01 else { return nil }
            let xs = [frame.minX.bounded(left, right), left, right]
            let ys = [frame.minY.bounded(top, bottom), top, bottom]
            let path = BalloonPaths.shared.body(b.style, proposal.bubble.rect, seed: b.ink_seed)
            var best: Element?
            var distance = CGFloat.infinity
            for x in xs {
                for y in ys {
                    let shift = CGPoint(x: x - frame.minX, y: y - frame.minY)
                    guard shift.length < distance else { continue }
                    let moved = frame.moved(shift)
                    guard limit.padded(0.01).contains(moved), !neighbors.contains(where: { other in
                        let overlap = moved.intersection(other)
                        return !overlap.isEmpty && !originalBox.padded(0.01).contains(overlap)
                    }) else { continue }
                    var placed = proposal
                    placed.pose.pos = item.pose.pos + shift
                    if shift != .zero {
                        let inverse = placed.pose.transform.inverted()
                        placed.bubble.tips = b.tips.map { $0.applying(transform).applying(inverse) }
                    }
                    guard placed.pose.valid, placed.bubble.valid,
                          !exposed.contains(where: { !clearsEdge(placed.bubble.tips[$0], path) }) else { continue }
                    if shift == .zero { return placed }
                    best = placed
                    distance = shift.length
                }
            }
            return best
        }

        var best = item
        var score = initial.quality
        // Bound area as well as each dimension. Never grow one long line to
        // fill the entire page. Remeasure at each width since wrapping changes.
        for width: CGFloat in [1, 1.08, 1.18, 1.3, 1.45, 1.6] {
            if Task.isCancelled { return item }
            guard let wide = width == 1 ? item : place(width: width, height: 1) else { continue }
            let natural = Measure(wide.bubble, fit: false)
            var high = min(natural.height, 1.6, 2.1 / width)
            var candidate = wide
            if high > 1 {
                if let full = place(width: width, height: high) {
                    candidate = full
                } else {
                    var low: CGFloat = 1
                    for _ in 0..<6 {
                        let mid = (low + high) / 2
                        if let partial = place(width: width, height: mid) { candidate = partial; low = mid }
                        else { high = mid }
                    }
                }
            }
            guard candidate.bubble.rect != b.rect else { continue }
            let result = Measure(candidate.bubble, fit: true)
            let area = width * candidate.bubble.rect.height / b.rect.height
            let movement = (candidate.pose.pos - item.pose.pos).length / max(1, originalBox.size.short)
            let value = result.quality - 0.045 * (area - 1) - 0.025 * movement
            if value > score { best = candidate; score = value }
        }
        return best
    }
}
