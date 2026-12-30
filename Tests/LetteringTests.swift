import AppKit

extension Checks {
    static func lettering(_ root: URL) throws {
        var b = Balloon()
        b.style = "text"
        b.setFont("PingFang SC", size: 32, bold: false, italic: false)
        var legacy = b
        legacy.setText("首行\n第二行")
        legacy.fit_mode = true
        legacy.fit_display = [FittedLine("首行", 19, true), FittedLine("第二行", 27, false)]
        try check(Lettering.actualSizes(legacy, lobe: 0) == 19...27, "旧稿须读取实际逐行字号")
        b.enableLayout()
        b.setText("")
        try check(Lettering.actualSizes(b, lobe: 0) == nil)
        b.setText("一二三四五六七八九十")
        func layout(_ b: Balloon, width: CGFloat, height: CGFloat = 900, fit: Bool = false) -> LayoutResult {
            TextLayoutCache.shared.resolve(
                LayoutRequest(b, lobe: 0, box: CGRect(x: 0, y: 0, width: width, height: height), allowFit: fit))
        }
        let even = layout(b, width: 256)
        try check(even.lines.map(\.source.length) == [5, 5], "T02 应为 5＋5")
        b.layoutOptions?.balanced = false
        try check(layout(b, width: 256).lines.map(\.source.length) == [8, 2])
        b.layoutOptions?.balanced = true
        b.setText("一二三四五六七八\n九十")
        try check(layout(b, width: 256).lines.map(\.source.length) == [8, 2])
        b.setText("一二\n\n 三 \n")
        try check(layout(b, width: 256).lines.map(\.source.length) == [2, 0, 3, 0])
        let sample = "她说：“等一下！”然后跑开了……「再见」——（完）"
        b.setText(sample)
        for balanced in [true, false] {
            b.layoutOptions?.balanced = balanced
            for width in stride(from: 128, through: 480, by: 11) {
                let lines = layout(b, width: CGFloat(width)).lines
                let pieces = lines.map { (sample as NSString).substring(with: $0.source) }
                try check(pieces.joined() == sample)
                for line in pieces {
                    try check(!"”。！？」，）".contains(line.first!) && !"“「（".contains(line.last!), "禁则 \(pieces)")
                    try check(!line.hasPrefix("…") || line.hasPrefix("……"))
                    try check(!line.hasSuffix("—") || line.hasSuffix("——"))
                }
            }
        }
        b.setText("👨‍👩‍👧‍👦🇨🇳e\u{301}A\n ，")
        let narrow = layout(b, width: 1, height: 1, fit: true)
        try check(narrow.overflow && narrow.bodySize == 12 && narrow.lines[0].source.length == "👨‍👩‍👧‍👦".utf16.count)
        try check(narrow.lines.flatMap(\.cells).allSatisfy { b.text.containsTextRange($0.source) })
        b.setText(String(repeating: "长段落，保留 空格！", count: 75))
        let long = layout(b, width: 360)
        try check(long.lines.reduce(0) { $0 + $1.source.length } == b.text.utf16.count)
        b.setText("ABC ß句末")
        b.capitalization = 1
        let caps = layout(b, width: 450)
        try check(caps.lines[0].cells.map(\.source.length) == [1, 1, 1, 1, 1, 1, 1])
        b.capitalization = 0
        b.layoutOptions?.direction = .verticalRL
        b.layoutOptions?.balanced = true
        b.setText("第12话（完）\nOK！2026年\n她说：“不要回头！”")
        let highlight = (b.text as NSString).range(of: "不要回头")
        b.styleText(highlight, lobe: 0) {
            $0.bold = true
            $0.size = 44
            $0.color = "#ffcf2845"
        }
        b.text_outline_width = 1.8
        b.outline = "#ffffffff"
        b.text_color = "#ff122130"
        b.rect = CGRect(x: 30, y: 40, width: 380, height: 680)
        let result = Lettering.composed(b, lobe: 0)
        try check(result.lines.count == 3 && result.lines[0].rect.midX > result.lines[1].rect.midX)
        try check(result.lines[0].cells.filter(\.horizontalPair).count == 2)
        try check(result.lines[1].cells.filter(\.horizontalPair).isEmpty)
        try check(result.bodySize == 32 && result.sizes(in: highlight) == 44...44)
        for cell in result.lines.flatMap(\.cells) {
            let point = cell.box.relative(CGPoint(x: 0.25, y: 0.25))
            try check(result.index(at: point) == cell.source.location, "竖排光标命中应映射原文")
        }
        let old = b
        b.layoutOptions?.direction = .horizontal
        b.rect = CGRect(x: 435, y: 40, width: 475, height: 680)
        try check(b.text == old.text && b.runs == old.runs && !Lettering.composed(b, lobe: 0).vertical)
        var art = Artwork()
        art.rect = CGRect(x: 0, y: 0, width: 940, height: 760)
        art.layers = [Element(.bubble(old)), Element(.bubble(b), z: 1)]
        let rendered = Renderer(doc: art, sources: .init())
        let face = try rendered.image()
        try face.encoded().write(to: root.appendingPathComponent("writing.png"))
        let pixels = NSBitmapImageRep(cgImage: face)
        var red = 0
        for y in stride(from: 40, to: 720, by: 4) {
            for x in stride(from: 30, to: 410, by: 4) {
                if let color = pixels.colorAt(x: x, y: y), color.redComponent - color.greenComponent > 0.25 { red += 1 }
            }
        }
        try check(red > 30, "描边不得抹掉局部颜色")
        let small = layout(b, width: 140, height: 180, fit: true)
        try check(small.factor < 1 && small.bodySize >= 12)
        try check(abs((small.sizes(in: highlight)?.lowerBound ?? 0) - small.factor * 44) < 0.1)
        _ = try FrameDesign(factor: 0.5).render(rendered)
        try check(Lettering.composed(old, lobe: 0) === result)
        print(
            "✓ T01–T05 Punctuation, balanced and hard breaks, composed characters, columns, carets, styled strokes and actual sizes"
        )
    }
}
