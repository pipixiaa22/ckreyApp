import Foundation

extension Balloon {
    var overflowingLobes: [Int] {
        guard usesNewLayout else { return [] }
        return textBoxes.indices.filter { Lettering.composed(self, lobe: $0).overflow }
    }
    func needsReflow(from old: Balloon) -> Bool {
        guard let options = layoutOptions, options.growFirst, rect == old.rect else { return false }
        return text != old.text || lobes != old.lobes || runs != old.runs || font != old.font
            || font_pt != old.font_pt || letter_spacing != old.letter_spacing || line_spacing != old.line_spacing
            || capitalization != old.capitalization || options != old.layoutOptions
            || text_outline_width != old.text_outline_width || text_halo != old.text_halo
            || (style == "caption" && border_width != old.border_width)
    }
}

extension Element {
    /// Returns a proposal without touching the publication. The first axis
    /// grows to the measured natural cross extent; only then is a new wrapping
    /// measure tried. Keep the old size as a hard floor even when deleting.
    func expandedText(in canvas: CGRect) -> Element {
        guard case .bubble(let original) = content, let options = original.layoutOptions, !editorLocked else {
            return self
        }
        let transform = pose.transform
        guard abs(transform.a * transform.d - transform.b * transform.c) > 1e-9 else { return self }
        let vertical = options.direction == .verticalRL
        func required(_ b: Balloon) -> (cross: CGFloat, fits: Bool) {
            var ratio: CGFloat = 1
            var fits = true
            for (i, box) in b.textBoxes.enumerated() where !b.string(i).isEmpty {
                let result = Lettering.composed(b, lobe: i, allowFit: false)
                ratio = max(ratio, vertical ? result.required.width / box.width : result.required.height / box.height)
                fits = fits && result.fits
            }
            return (ratio, fits)
        }
        var next = original
        var measured = required(next)
        guard !measured.fits else { return self }
        func maximum(_ horizontal: Bool) -> CGFloat {
            let other = horizontal ? next.rect.height : next.rect.width
            let x = horizontal ? abs(transform.a) : abs(transform.c)
            let y = horizontal ? abs(transform.b) : abs(transform.d)
            let fixedX = other * (horizontal ? abs(transform.c) : abs(transform.a))
            let fixedY = other * (horizontal ? abs(transform.d) : abs(transform.b))
            return max(
                0,
                min(
                    65536, 150_000_000 / max(1, other),
                    (canvas.width - fixedX) / max(1e-10, x), (canvas.height - fixedY) / max(1e-10, y)))
        }
        func resize(_ input: Balloon, horizontal: Bool, dimension: CGFloat) -> Balloon {
            var result = input
            var size = input.rect.size
            if horizontal { size.width = max(size.width, dimension) } else { size.height = max(size.height, dimension) }
            if size.safe { result.rect = CGRect(center: input.rect.center, size: size) }
            return result
        }
        if measured.cross > 1 {
            let current = vertical ? next.rect.width : next.rect.height
            next = resize(
                next, horizontal: vertical, dimension: min(maximum(vertical), ceil(current * measured.cross + 0.01)))
            measured = required(next)
        }
        if !measured.fits {
            let horizontal = !vertical
            var low = horizontal ? next.rect.width : next.rect.height
            var high = maximum(horizontal)
            if high > low {
                var proposal = resize(next, horizontal: horizontal, dimension: high)
                if required(proposal).fits {
                    for _ in 0..<17 where high - low > 0.2 {
                        if Task.isCancelled { return self }
                        let mid = (low + high) / 2
                        let trial = resize(next, horizontal: horizontal, dimension: mid)
                        if required(trial).fits { proposal = trial; high = mid } else { low = mid }
                    }
                }
                next = proposal
            }
        }
        guard next.rect != original.rect else { return self }
        var expanded = self
        expanded.bubble = next
        expanded.clamp(to: canvas)
        let inverse = expanded.pose.transform.inverted()
        expanded.bubble.tips = original.tips.map { $0.applying(transform).applying(inverse) }
        return expanded.bubble.valid && expanded.pose.valid ? expanded : self
    }
}

extension Studio {
    func growTextBox() {
        guard let current, canEditOne, current.kind == .bubble else { return }
        let expanded = current.expandedText(in: doc.rect)
        change("按文字扩框") { $0.replace(expanded) }
        if !expanded.bubble.overflowingLobes.isEmpty { status = "文字超出 · 调整气泡或降低下限" }
    }
    func overlapsText(_ element: Element) -> Bool {
        guard element.kind == .bubble else { return false }
        let boxes = element.bubble.textBoxes.map { $0.applying(element.pose.transform) }
        return doc.layers.contains { other in
            guard other.id != element.id, other.pose.visible, other.kind == .bubble else { return false }
            return other.bubble.textBoxes.contains { box in
                let rect = box.applying(other.pose.transform)
                return boxes.contains { $0.intersects(rect) }
            }
        }
    }
}
