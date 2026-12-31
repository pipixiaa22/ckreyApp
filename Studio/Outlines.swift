// Bézier control points from shapes.py · Long Weekend Labs, GPL v3.
import CoreGraphics

enum Outlines {
    // Freeze the mutable builders before sharing the Core Graphics paths.
    private struct Frozen: @unchecked Sendable { let paths: [String: CGPath] }
    static var authored: [String: CGPath] { frozen.paths }
    private static let frozen: Frozen = {
        var shapes = [String: CGPath]()
        do {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 51, y: 2))
            p.addCurve(to: CGPoint(x: 98, y: 49), control1: CGPoint(x: 78, y: 3), control2: CGPoint(x: 99, y: 22))
            p.addCurve(to: CGPoint(x: 49, y: 97), control1: CGPoint(x: 97, y: 76), control2: CGPoint(x: 75, y: 98))
            p.addCurve(to: CGPoint(x: 2, y: 47), control1: CGPoint(x: 23, y: 96), control2: CGPoint(x: 1, y: 74))
            p.addCurve(to: CGPoint(x: 51, y: 2), control1: CGPoint(x: 3, y: 20), control2: CGPoint(x: 25, y: 1))
            p.closeSubpath()
            shapes["oval"] = p
        }
        do {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 50, y: 2))
            p.addCurve(to: CGPoint(x: 95, y: 30), control1: CGPoint(x: 74, y: 2), control2: CGPoint(x: 90, y: 12))
            p.addCurve(to: CGPoint(x: 92, y: 73), control1: CGPoint(x: 99, y: 44), control2: CGPoint(x: 98, y: 61))
            p.addCurve(to: CGPoint(x: 50, y: 98), control1: CGPoint(x: 85, y: 89), control2: CGPoint(x: 68, y: 98))
            p.addCurve(to: CGPoint(x: 8, y: 73), control1: CGPoint(x: 32, y: 98), control2: CGPoint(x: 15, y: 89))
            p.addCurve(to: CGPoint(x: 5, y: 30), control1: CGPoint(x: 2, y: 61), control2: CGPoint(x: 1, y: 44))
            p.addCurve(to: CGPoint(x: 50, y: 2), control1: CGPoint(x: 10, y: 12), control2: CGPoint(x: 26, y: 2))
            p.closeSubpath()
            shapes["round"] = p
        }
        do {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 12, y: 5))
            p.addCurve(to: CGPoint(x: 88, y: 5), control1: CGPoint(x: 38, y: 2), control2: CGPoint(x: 62, y: 2))
            p.addCurve(to: CGPoint(x: 97, y: 24), control1: CGPoint(x: 95, y: 6), control2: CGPoint(x: 98, y: 12))
            p.addCurve(to: CGPoint(x: 97, y: 76), control1: CGPoint(x: 96, y: 44), control2: CGPoint(x: 96, y: 58))
            p.addCurve(to: CGPoint(x: 86, y: 96), control1: CGPoint(x: 98, y: 89), control2: CGPoint(x: 94, y: 96))
            p.addCurve(to: CGPoint(x: 14, y: 96), control1: CGPoint(x: 60, y: 99), control2: CGPoint(x: 38, y: 99))
            p.addCurve(to: CGPoint(x: 3, y: 77), control1: CGPoint(x: 6, y: 95), control2: CGPoint(x: 2, y: 89))
            p.addCurve(to: CGPoint(x: 3, y: 24), control1: CGPoint(x: 4, y: 58), control2: CGPoint(x: 4, y: 44))
            p.addCurve(to: CGPoint(x: 12, y: 5), control1: CGPoint(x: 2, y: 12), control2: CGPoint(x: 5, y: 6))
            p.closeSubpath()
            shapes["softbox"] = p
        }
        do {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 26, y: 34))
            p.addCurve(to: CGPoint(x: 44, y: 10), control1: CGPoint(x: 20, y: 20), control2: CGPoint(x: 30, y: 8))
            p.addCurve(to: CGPoint(x: 70, y: 10), control1: CGPoint(x: 50, y: 2), control2: CGPoint(x: 64, y: 2))
            p.addCurve(to: CGPoint(x: 92, y: 29), control1: CGPoint(x: 84, y: 6), control2: CGPoint(x: 95, y: 16))
            p.addCurve(to: CGPoint(x: 90, y: 56), control1: CGPoint(x: 100, y: 36), control2: CGPoint(x: 99, y: 51))
            p.addCurve(to: CGPoint(x: 68, y: 74), control1: CGPoint(x: 92, y: 70), control2: CGPoint(x: 80, y: 79))
            p.addCurve(to: CGPoint(x: 36, y: 74), control1: CGPoint(x: 60, y: 84), control2: CGPoint(x: 44, y: 84))
            p.addCurve(to: CGPoint(x: 16, y: 54), control1: CGPoint(x: 22, y: 78), control2: CGPoint(x: 12, y: 66))
            p.addCurve(to: CGPoint(x: 26, y: 34), control1: CGPoint(x: 6, y: 48), control2: CGPoint(x: 8, y: 36))
            p.closeSubpath()
            shapes["puffy"] = p
        }
        do {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 50, y: 1))
            p.addLine(to: CGPoint(x: 60, y: 14))
            p.addLine(to: CGPoint(x: 74, y: 6))
            p.addLine(to: CGPoint(x: 74, y: 21))
            p.addLine(to: CGPoint(x: 90, y: 17))
            p.addLine(to: CGPoint(x: 82, y: 30))
            p.addLine(to: CGPoint(x: 99, y: 34))
            p.addLine(to: CGPoint(x: 86, y: 44))
            p.addLine(to: CGPoint(x: 98, y: 55))
            p.addLine(to: CGPoint(x: 82, y: 58))
            p.addLine(to: CGPoint(x: 90, y: 72))
            p.addLine(to: CGPoint(x: 74, y: 69))
            p.addLine(to: CGPoint(x: 74, y: 85))
            p.addLine(to: CGPoint(x: 61, y: 76))
            p.addLine(to: CGPoint(x: 52, y: 99))
            p.addLine(to: CGPoint(x: 43, y: 76))
            p.addLine(to: CGPoint(x: 29, y: 86))
            p.addLine(to: CGPoint(x: 27, y: 69))
            p.addLine(to: CGPoint(x: 11, y: 73))
            p.addLine(to: CGPoint(x: 19, y: 58))
            p.addLine(to: CGPoint(x: 2, y: 54))
            p.addLine(to: CGPoint(x: 15, y: 44))
            p.addLine(to: CGPoint(x: 1, y: 33))
            p.addLine(to: CGPoint(x: 18, y: 30))
            p.addLine(to: CGPoint(x: 10, y: 16))
            p.addLine(to: CGPoint(x: 27, y: 21))
            p.addLine(to: CGPoint(x: 27, y: 5))
            p.addLine(to: CGPoint(x: 40, y: 14))
            p.closeSubpath()
            shapes["explode"] = p
        }
        do {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 9, y: 10))
            p.addCurve(to: CGPoint(x: 91, y: 10), control1: CGPoint(x: 34, y: 6), control2: CGPoint(x: 66, y: 6))
            p.addCurve(to: CGPoint(x: 97, y: 26), control1: CGPoint(x: 96, y: 11), control2: CGPoint(x: 98, y: 16))
            p.addCurve(to: CGPoint(x: 97, y: 76), control1: CGPoint(x: 96, y: 44), control2: CGPoint(x: 96, y: 60))
            p.addCurve(to: CGPoint(x: 87, y: 91), control1: CGPoint(x: 98, y: 86), control2: CGPoint(x: 94, y: 91))
            p.addCurve(to: CGPoint(x: 13, y: 91), control1: CGPoint(x: 62, y: 95), control2: CGPoint(x: 38, y: 95))
            p.addCurve(to: CGPoint(x: 3, y: 76), control1: CGPoint(x: 6, y: 90), control2: CGPoint(x: 2, y: 86))
            p.addCurve(to: CGPoint(x: 3, y: 26), control1: CGPoint(x: 4, y: 60), control2: CGPoint(x: 4, y: 44))
            p.addCurve(to: CGPoint(x: 9, y: 10), control1: CGPoint(x: 2, y: 16), control2: CGPoint(x: 4, y: 11))
            p.closeSubpath()
            shapes["panel"] = p
        }
        do {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 44, y: 3))
            p.addCurve(to: CGPoint(x: 94, y: 25), control1: CGPoint(x: 66, y: 1), control2: CGPoint(x: 86, y: 9))
            p.addCurve(to: CGPoint(x: 88, y: 68), control1: CGPoint(x: 100, y: 39), control2: CGPoint(x: 96, y: 56))
            p.addCurve(to: CGPoint(x: 46, y: 95), control1: CGPoint(x: 79, y: 81), control2: CGPoint(x: 62, y: 92))
            p.addCurve(to: CGPoint(x: 6, y: 74), control1: CGPoint(x: 30, y: 98), control2: CGPoint(x: 12, y: 90))
            p.addCurve(to: CGPoint(x: 12, y: 24), control1: CGPoint(x: 1, y: 58), control2: CGPoint(x: 3, y: 38))
            p.addCurve(to: CGPoint(x: 44, y: 3), control1: CGPoint(x: 20, y: 12), control2: CGPoint(x: 30, y: 5))
            p.closeSubpath()
            shapes["blob"] = p
        }
        do {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 50, y: 3))
            p.addCurve(to: CGPoint(x: 94, y: 18), control1: CGPoint(x: 70, y: 3), control2: CGPoint(x: 88, y: 8))
            p.addCurve(to: CGPoint(x: 94, y: 37), control1: CGPoint(x: 98, y: 25), control2: CGPoint(x: 90, y: 30))
            p.addCurve(to: CGPoint(x: 94, y: 56), control1: CGPoint(x: 98, y: 44), control2: CGPoint(x: 90, y: 49))
            p.addCurve(to: CGPoint(x: 93, y: 76), control1: CGPoint(x: 98, y: 63), control2: CGPoint(x: 90, y: 68))
            p.addCurve(to: CGPoint(x: 50, y: 97), control1: CGPoint(x: 88, y: 89), control2: CGPoint(x: 70, y: 97))
            p.addCurve(to: CGPoint(x: 7, y: 76), control1: CGPoint(x: 30, y: 97), control2: CGPoint(x: 12, y: 89))
            p.addCurve(to: CGPoint(x: 6, y: 56), control1: CGPoint(x: 10, y: 68), control2: CGPoint(x: 2, y: 63))
            p.addCurve(to: CGPoint(x: 6, y: 37), control1: CGPoint(x: 10, y: 49), control2: CGPoint(x: 2, y: 44))
            p.addCurve(to: CGPoint(x: 6, y: 18), control1: CGPoint(x: 10, y: 30), control2: CGPoint(x: 2, y: 25))
            p.addCurve(to: CGPoint(x: 50, y: 3), control1: CGPoint(x: 12, y: 8), control2: CGPoint(x: 30, y: 3))
            p.closeSubpath()
            shapes["wobble"] = p
        }
        return Frozen(paths: shapes.mapValues { $0.copy() ?? $0 })
    }()
}
