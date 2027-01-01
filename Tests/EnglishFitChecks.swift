import AppKit

extension Checks {
    static func englishFitting() throws {
        // Exercise the whole translation path, including the stored fixed-frame option.
        let message = "Hold on! The last boat is already leaving the harbor."
        func fixture(_ style: String, size: CGSize, position: CGPoint = CGPoint(x: 320, y: 300)) -> Element {
            var bubble = Balloon()
            bubble.style = style
            bubble.setFont("Comic Neue", size: 26, bold: true, italic: false)
            bubble.rect = CGRect(center: .zero, size: size)
            for i in 0..<max(1, bubble.lobeCount) { bubble.setText("等等", lobe: i) }
            bubble.tips = [CGPoint(x: 24, y: size.height * 0.5 + 40)]
            bubble.layoutOptions = LayoutOptions(size: 26)
            return Element(.bubble(bubble), at: position)
        }

        func render(_ item: Element, text: String, neighbor: Element? = nil, fixed: Bool = false,
                    lockedGroup: Bool = false, target: Int = 0) throws -> EnglishEdition {
            var art = Artwork()
            art.rect = CGRect(x: 0, y: 0, width: 760, height: 800)
            art.layers = [item] + (neighbor.map { [$0] } ?? [])
            if lockedGroup { art.groups = [LayerGroup(members: art.layers.map(\.id), locked: true)] }
            let book = Publication(art)
            let source = EnglishSource(book: book, selected: book, revision: 1, caption: "")
            var memory = EnglishMemory()
            memory.style.adaptive = !fixed
            for line in source.lines {
                memory.edit(line, text: line.layer != item.id ? line.source : line.lobe == target ? text : "Yes.")
            }
            let result = try source.edition(memory)
            try check(book.cover == art && result.book.cover.rect == art.rect)
            if let neighbor { try check(result.book.cover.layers[1] == neighbor) }
            return result
        }

        let item = fixture("oval", size: CGSize(width: 210, height: 120))
        let fixed = try render(item, text: message, fixed: true).book.cover.layers[0]
        let adaptive = try render(item, text: message).book.cover.layers[0]
        let normal = Lettering.composed(fixed.bubble, lobe: 0)
        let better = Lettering.composed(adaptive.bubble, lobe: 0)
        try check(fixed.bubble.rect == item.bubble.rect && adaptive.bubble.rect != fixed.bubble.rect)
        try check(!better.overflow && better.bodySize > normal.bodySize && better.bodySize <= 26)
        try check(adaptive.bubble.rect.width * adaptive.bubble.rect.height <= 2.101 * item.bubble.rect.width * item.bubble.rect.height)
        let short = try render(item, text: "Wait!").book.cover.layers[0]
        try check(short.bubble.rect == item.bubble.rect, "有空间且长度相近时保持原框")
        var spacious = fixture("oval", size: CGSize(width: 330, height: 200))
        spacious.bubble.setText("你确定真的要这么做吗？")
        let brief = try render(spacious, text: "Why?").book.cover.layers[0]
        try check(brief.bubble.rect.width < spacious.bubble.rect.width && brief.bubble.rect.center == spacious.bubble.rect.center)
        try check(brief.bubble.overflowingLobes.isEmpty && brief.bubble.tips == spacious.bubble.tips)

        var edge = item
        edge.pose.rotation = 12
        edge.pose.scale = 1.2
        let bounds = EnglishBalloonFit.footprint(edge)
        edge.pose.pos = edge.pose.pos + CGPoint(x: 2 - bounds.minX, y: 2 - bounds.minY)
        let result = try render(edge, text: message)
        let moved = result.book.cover.layers[0]
        try check(moved.bubble.rect != edge.bubble.rect && result.book.cover.rect.padded(0.01).contains(EnglishBalloonFit.footprint(moved)))
        let anchor = edge.bubble.tips[0].applying(edge.pose.transform)
        try check((moved.bubble.tips[0].applying(moved.pose.transform) - anchor).length < 0.01)
        try check(!BalloonPaths.shared.body(moved.bubble.style, moved.bubble.rect).contains(moved.bubble.tips[0]))

        let neighbor = fixture("rect", size: CGSize(width: 180, height: 110), position: CGPoint(x: 521, y: 300))
        let paired = try render(item, text: message, neighbor: neighbor).book.cover.layers[0]
        try check(!EnglishBalloonFit.footprint(paired).intersects(EnglishBalloonFit.footprint(neighbor)))
        let grouped = try render(item, text: message, neighbor: neighbor, lockedGroup: true).book.cover.layers[0]
        try check(grouped.bubble.rect == item.bubble.rect)
        var locked = item
        locked.editorLocked = true
        try check(try render(locked, text: message).book.cover.layers[0].bubble.rect == item.bubble.rect)

        for style in ["twin", "triple"] {
            let linked = fixture(style, size: CGSize(width: 310, height: style == "twin" ? 255 : 345))
            let part = linked.bubble.lobeCount - 1
            let edition = try render(linked, text: message, target: part)
            let balloon = edition.book.cover.layers[0].bubble
            try check(balloon.rect != linked.bubble.rect && balloon.overflowingLobes.isEmpty)
            try check(balloon.string(0) == "Yes." && balloon.string(part) == message)
            let impossible = try render(linked, text: String(repeating: "No more room. ", count: 50), target: part)
            try check(impossible.overflow?.lobe == part && impossible.overflow?.layer == linked.id)
        }
        let old = try JSONDecoder().decode(EnglishTypesetting.self,
            from: Data(#"{"family":"Inter","uppercase":false,"expand":false}"#.utf8))
        try check(old.adaptive && old.family == "Inter")
        print("✓ 英文气泡", normal.bodySize, "→", better.bodySize, "pt，原框", item.bubble.rect.size,
              "适配", adaptive.bubble.rect.size, "短句、贴边旋转、尾尖、避让、锁定、双联与三联")
    }
}
