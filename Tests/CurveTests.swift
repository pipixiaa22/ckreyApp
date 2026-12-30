import AppKit

extension Checks {
    static func bezierTails(_ root: URL) throws {
        let styles = ["oval", "cloud", "twin", "triple", "spiky", "wobble"]
        let path = BalloonPaths.shared
        let gallery = try Raster.make(CGSize(width: 1350, height: 900)) { c in
            c.fill(CGRect(x: 0, y: 0, width: 1350, height: 900), color: "#e0e8f0".ink)
            for (i, style) in styles.enumerated() {
                var b = Balloon()
                b.style = style
                b.rect = CGRect(x: 100, y: 52, width: 236, height: 176)
                b.tips = [CGPoint(x: 67, y: 378), CGPoint(x: 379, y: 367), CGPoint(x: 390, y: 74)]
                b.tail_count = 3
                b.setTailShape("bezier")
                b.tailCurves?[1] = .init(s1: 0.30, b1: 0.4, s2: 0.70, b2: -0.37)
                b.tailCurves?[2] = TailCurve().mirrored
                let outline = path.outline(b)
                c.saved {
                    c.translateBy(x: CGFloat(i % 3) * 450, y: CGFloat(i / 3) * 450)
                    c.paint(outline, fill: "#ffffff".ink, stroke: "#181820".ink, width: 3)
                }
                for j in 0..<3 {
                    guard let curve = b.bezier(at: j) else { throw StudioError("未生成尾巴 \(style) #\(j)") }
                    try check((curve.tip - b.tips[j]).length < 0.001)
                    try check(curve.polygon().count > 8 && !BezierTail.intersectsItself(curve.polygon()))
                    try check(outline.contains(curve.position(0.55)), "尾巴轮廓须包含中心线 \(style) #\(j)")
                    let extreme = curve.moved(0, to: CGPoint(x: -10000, y: 2050))
                    try check(extreme.valid && curve.moved(1, to: CGPoint(x: CGFloat.nan, y: 2)) == curve.curve)
                }
                b.tips[0] = b.textBoxes.first!.center
                try check(b.bezier(at: 0) == nil)
                b.tips[0] = CGPoint(x: 70, y: 350)
                b.tail_width = 100
                b.tailCurves?[0] = .init(s1: 0.05, b1: 0.8, s2: 0.95, b2: -0.8)
                let extreme = b.bezier(at: 0)?.polygon() ?? []
                try check(!extreme.isEmpty && !BezierTail.intersectsItself(extreme))
                let first = b.curve(0)
                b.setTails(1)
                b.setTails(3)
                try check(b.curve(0) == first && b.curve(1) == TailCurve())
                b.setTailShape("curved")
                try check(b.tailCurves == nil && !b.requiresV3)
            }
        }
        try gallery.encoded().write(to: root.appendingPathComponent("curves.png"))
        print(
            "✓ B01 Cubic tail anchors, multi-lobe outlines, controls, extremes, self-intersections and legacy fallback")
    }
}
