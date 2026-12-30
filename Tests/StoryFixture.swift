import AppKit

/// Deterministic illustrated fixture with no external assets. The horizon,
/// light, moon and reflections give distinct landmarks for checking page order.
enum StoryFixture {
    static let size = CGSize(width: 900, height: 1200)
    static let titles = ["潮汐表", "敲门声", "第十二级", "雾起", "两声短笛", "旧相片", "潮水退了", "守塔人的话", "灯火", "白帆", "天将亮", "归航"]
    static let lines = [
        "今夜，潮汐表上\n多了一行字。", "灯塔上……\n还有人在吗？", "第12级台阶，\n传来脚步声。", "雾来了。",
        "是风吗？\n听，船笛！", "照片背面，\n写着我的名字。", "海里有一条路。", "灯亮以前，\n不要回头！",
        "灯亮了。", "一面白帆\n从海平线升起。", "爸，是你吗？", "我回来啦。",
    ]
    static func landscape(_ n: Int) throws -> CGImage {
        let day = n >= 10
        let dusk = n == 1 || n == 2 || n == 5
        let sky =
            day
            ? ["#447b97", "#a0d5d7", "#ffe8ba"]
            : (dusk ? ["#283769", "#936792", "#ffab74"] : ["#101c44", "#294777", "#83b9be"])
        let horizon: CGFloat = 760
        let silhouette = "#0e1a30".ink
        let backlight = "#ffdb8d".ink
        let moon = CGPoint(x: CGFloat(165 + (n * 23) % 170), y: CGFloat(280 + (n * 21) % 115))
        let mirror = [1, 4, 6, 9, 11].contains(n)
        return try Raster.make(size) { c in
            let canvas = CGRect(origin: .zero, size: size)
            if mirror { c.translateBy(x: size.width, y: 0); c.scaleBy(x: -1, y: 1) }
            func gradient(_ colors: [String], _ from: CGFloat, _ to: CGFloat) {
                let g = CGGradient(colorsSpace: Raster.rgb, colors: colors.map(\.ink) as CFArray, locations: nil)!
                c.drawLinearGradient(g, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
            }
            func polygon(_ points: [CGPoint], _ color: CGColor) {
                let path = CGMutablePath()
                path.addLines(between: points)
                path.closeSubpath()
                c.paint(path, fill: color)
            }
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: CGColor) {
                c.fill(CGRect(x: x, y: y, width: w, height: h), color: color)
            }
            func line(_ a: CGPoint, _ b: CGPoint, _ width: CGFloat, _ color: CGColor) {
                c.setStrokeColor(color)
                c.setLineWidth(width)
                c.strokeLineSegments(between: [a, b])
            }
            func wave(_ x: CGFloat, _ y: CGFloat, _ span: CGFloat, _ width: CGFloat, _ ink: CGColor) {
                let p = CGMutablePath()
                p.move(to: CGPoint(x: x, y: y))
                p.addCurve(
                    to: CGPoint(x: x + span, y: y + 1), control1: CGPoint(x: x + span * 0.35, y: y - 3),
                    control2: CGPoint(x: x + span * 0.77, y: y + 3))
                c.paint(p, stroke: ink, width: width)
            }
            gradient(sky, 0, horizon + 2)
            for i in 0..<(day ? 0 : 118) {
                let pt = CGPoint(x: (139 * i + 17 * n) % 887, y: (i * i * 17 + i * 21 + 43) % 562)
                c.paint(.circle(pt, i % 8 == 0 ? 2.3 : 1.3), fill: "#b0fff5dd".ink)
            }
            c.saved {
                let glow = CGGradient(
                    colorsSpace: Raster.rgb, colors: ["#90ffce88".ink, "#00ffe8ab".ink] as CFArray, locations: nil)!
                c.drawRadialGradient(
                    glow, startCenter: moon, startRadius: 35, endCenter: moon, endRadius: 202, options: [])
            }
            c.paint(.circle(moon, day ? 76 : 93), fill: (day ? "#fff1b1" : "#fff2cc").ink)
            for i in 0..<12 {
                let y = CGFloat(i * 49 + 107)
                let start = CGFloat((i * 263 + 15 * n) % 1020) - 220
                let width = CGFloat(185 + (i * 77) % 311)
                let cloud = CGMutablePath()
                cloud.move(to: CGPoint(x: start, y: y))
                cloud.addQuadCurve(
                    to: CGPoint(x: start + width, y: y + 4),
                    control: CGPoint(x: start + 0.55 * width, y: y - 19 - CGFloat(i % 3) * 9))
                cloud.addQuadCurve(to: CGPoint(x: start, y: y), control: CGPoint(x: start + 0.42 * width, y: y + 9))
                c.paint(cloud, fill: (day ? "#5df5f8ed" : "#31e6d5ea").ink)
            }
            for i in 0..<4 {
                let x = CGFloat(96 + 48 * i + n % 3 * 33), y = CGFloat(522 - i * 27 + (i % 2) * 39)
                let scale = CGFloat(5 - i) * 4
                let p = CGMutablePath()
                p.move(to: CGPoint(x: x - scale, y: y))
                p.addQuadCurve(to: CGPoint(x: x, y: y + 7), control: CGPoint(x: x - 5, y: y - 1))
                p.addQuadCurve(to: CGPoint(x: x + scale, y: y - 2), control: CGPoint(x: x + 1, y: y - 4))
                c.paint(p, stroke: silhouette, width: 3)
            }
            for i in 0..<3 {
                var points = [CGPoint(x: 0, y: horizon + 2)]
                for j in 0...36 {
                    let x = CGFloat(j * 25)
                    let h = 92 * sin(x * 0.0034 + 1.23 + CGFloat(i) * 0.98) + 36 * sin(x * 0.018 + CGFloat(i))
                    let y = horizon - max(5, h + CGFloat(96 - 55 * i) + CGFloat((j * n * 9) % 17))
                    points.append(CGPoint(x: x, y: y))
                }
                points.append(CGPoint(x: 900, y: horizon + 2))
                polygon(points, ["#557080a2", "#99516b90", "#cf334971"][i].ink)
            }
            gradient(day ? ["#7fb7c4", "#24405c"] : ["#375880", "#152847"], horizon, canvas.maxY)
            for i in 0..<175 {
                let x = CGFloat((i * 431 + n * 31) % 941) - 35
                let y = horizon + CGFloat((i * i * 11 + 7 * i) % 440)
                wave(x, y, CGFloat(8 + i % 7 * 11), CGFloat(i % 3 + 1), "#508ec4d9".ink)
            }
            for i in 0..<43 {
                let x = moon.x + CGFloat((i * 199 + n * 13) % (55 + i * 4)) - CGFloat(51 + 3 * i)
                wave(x, horizon + 9 + CGFloat(8 * i), CGFloat(18 + i % 5 * 17), CGFloat(i % 4 + 2), "#a6ffd396".ink)
            }
            let house = CGPoint(x: 698, y: 645)
            if n > 5 {
                polygon([house, .init(x: -1, y: 526), .init(x: -1, y: 694)], "#2dfff2bd".ink)
            }
            polygon(
                [.init(x: 660, y: 679), .init(x: 736, y: 679), .init(x: 762, y: 928), .init(x: 636, y: 928)],
                "#f6d8aa".ink)
            polygon(
                [.init(x: 712, y: 679), .init(x: 736, y: 679), .init(x: 762, y: 928), .init(x: 727, y: 928)],
                "#6b6581".ink)
            polygon(
                [.init(x: 655, y: 728), .init(x: 742, y: 728), .init(x: 749, y: 796), .init(x: 649, y: 796)],
                "#c1534c".ink)
            rect(681, 840, 29, 69, silhouette)
            rect(690, 812, 12, 15, silhouette)
            rect(690, 752, 12, 17, silhouette)
            rect(669, 623, 58, 52, silhouette)
            rect(675, 627, 46, 36, backlight)
            for x: CGFloat in [689, 707] { rect(x, 625, 3, 41, silhouette) }
            rect(645, 677, 106, 10, silhouette)
            rect(645, 659, 106, 3, silhouette)
            for i in 0...6 { rect(645 + CGFloat(i) * 17, 658, 3, 22, silhouette) }
            rect(695, 575, 6, 40, silhouette)
            c.paint(.circle(CGPoint(x: 698, y: 575), 5), fill: backlight)
            polygon([.init(x: 654, y: 624), .init(x: 698, y: 590), .init(x: 742, y: 624)], silhouette)
            if n == 10 || n == 11 || n == 12 {
                let x = CGFloat((n - 10) * 75 + 122)
                line(.init(x: x, y: 697), .init(x: x, y: 822), 3, silhouette)
                polygon([.init(x: x - 4, y: 703), .init(x: x - 4, y: 808), .init(x: x - 58, y: 805)], "#fff4d6".ink)
                polygon([.init(x: x + 4, y: 742), .init(x: x + 4, y: 808), .init(x: x + 49, y: 806)], "#ffe6c4".ink)
                polygon(
                    [
                        .init(x: x - 63, y: 813), .init(x: x + 53, y: 813), .init(x: x + 34, y: 836),
                        .init(x: x - 43, y: 836),
                    ], silhouette)
            }
            polygon(
                [
                    .init(x: 900, y: 797), .init(x: 819, y: 836), .init(x: 765, y: 894), .init(x: 611, y: 893),
                    .init(x: 508, y: 960), .init(x: 482, y: 1006), .init(x: 369, y: 1056), .init(x: 309, y: 1163),
                    .init(x: 193, y: 1200), .init(x: 900, y: 1200),
                ], "#1e3150".ink)
            polygon(
                [
                    .init(x: 900, y: 915), .init(x: 640, y: 965), .init(x: 575, y: 1057), .init(x: 433, y: 1095),
                    .init(x: 390, y: 1150), .init(x: 279, y: 1200), .init(x: 900, y: 1200),
                ], silhouette)
            for i in 0..<24 {
                let x = CGFloat((i * 433) % 430 + 491)
                let y = 1220 - (x - 490) * 0.56
                line(.init(x: x, y: y), .init(x: x - 45, y: y - 45 - CGFloat(i % 7 * 13)), 3, silhouette)
            }
        }
    }
}
