import CoreGraphics
import Foundation

extension CGPath {
    static func circle(_ point: CGPoint, _ radius: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(center: point, size: .init(width: 2 * radius, height: 2 * radius)), transform: nil)
    }
    func mapped(into r: CGRect) -> CGPath {
        let box = boundingBoxOfPath
        var t = CGAffineTransform(translationX: r.minX, y: r.minY).scaledBy(
            x: r.width / box.width, y: r.height / box.height
        )
        .translatedBy(x: -box.minX, y: -box.minY)
        return copy(using: &t) ?? self
    }
}

/// Both NSCaches synchronize lookup/eviction and store only completed paths
/// or immutable curve descriptions. No mutable path is shared while building it.
final class BalloonPaths: @unchecked Sendable {
    static let shared = BalloonPaths()
    private let cache = NSCache<NSString, CGPath>()
    private final class Geometry {
        let tail: BezierTail?
        init(_ tail: BezierTail?) { self.tail = tail }
    }
    private let curves = NSCache<NSString, Geometry>()
    init() {
        cache.countLimit = 400
        curves.countLimit = 128
    }

    // Geometry depends on local shape only, not the layer's page transform.
    // A duplicated balloon with identical geometry can share the same entry.
    func bezier(_ b: Balloon, index: Int, body outline: CGPath? = nil) -> BezierTail? {
        guard b.tail_shape == "bezier", b.tailVisible, b.tips.indices.contains(index), index < b.tail_count else {
            return nil
        }
        let key = "\(b.style):\(b.rect):\(b.ink_seed):\(b.tail_width):\(index):\(b.tips[index]):\(b.curve(index))" as NSString
        if let entry = curves.object(forKey: key) { return entry.tail }
        let tail = BezierTail(b, index: index, body: outline ?? body(b.style, b.rect, seed: b.ink_seed))
        curves.setObject(Geometry(tail), forKey: key)
        return tail
    }
    func outline(_ b: Balloon) -> CGPath {
        let key =
            "\(b.style):\(b.rect):\(b.tail_shape):\(b.tail_count):\(b.tail_width):\(b.tips):\(b.tailCurves ?? []):\(b.ink_seed)"
            as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let base = body(b.style, b.rect, seed: b.ink_seed)
        var p = base
        if b.tailVisible {
            for (index, tip) in b.tips.prefix(b.tail_count).enumerated() {
                let extra: CGPath
                if b.tail_shape == "bezier" {
                    guard let curve = bezier(b, index: index, body: base) else { continue }
                    extra = curve.path
                } else {
                    extra = tail(b, tip, base)
                }
                if !extra.isEmpty { p = p.union(extra) }
            }
        }
        cache.setObject(p, forKey: key)
        return p
    }
    func body(_ style: String, _ r: CGRect, seed: CGFloat = 0) -> CGPath {
        if let curve = Outlines.authored[style] {
            if style == "explode" || seed == 0 { return curve.mapped(into: r) }
            // A small phase shift in the control points varies the ink without flattening the curves.
            var index: CGFloat = 0
            let p = CGMutablePath()
            curve.applyWithBlock { element in
                let e = element.pointee
                func wobble(_ pt: CGPoint) -> CGPoint {
                    index += 1
                    return pt + CGPoint(x: cos(index * 3.4 + seed), y: sin(index * 2.1 + seed)) * 0.85
                }
                switch e.type {
                case .moveToPoint: p.move(to: e.points[0])
                case .addCurveToPoint:
                    p.addCurve(to: e.points[2], control1: wobble(e.points[0]), control2: wobble(e.points[1]))
                case .addLineToPoint: p.addLine(to: e.points[0])
                case .addQuadCurveToPoint: p.addQuadCurve(to: e.points[1], control: wobble(e.points[0]))
                case .closeSubpath: p.closeSubpath()
                @unknown default: break
                }
            }
            return p.mapped(into: r)
        }
        let p = CGMutablePath()
        func polar(_ f: CGFloat, _ k: CGFloat) -> CGPoint {
            let a = f * 2 * .pi - .pi / 2
            return r.center + CGPoint(x: cos(a) * r.width * k / 2, y: sin(a) * r.height * k / 2)
        }
        switch style {
        case "twin", "triple":
            let parts: [[CGFloat]] =
                style == "twin"
                ? [[0.34, 0.30, 0.68, 0.60], [0.63, 0.70, 0.74, 0.62]]
                : [[0.31, 0.22, 0.58, 0.44], [0.67, 0.52, 0.64, 0.46], [0.35, 0.79, 0.64, 0.42]]
            return parts.reduce(CGPath(rect: .zero, transform: nil)) { path, f in
                let box = CGRect(
                    center: r.relative(.init(x: f[0], y: f[1])),
                    size: .init(width: r.width * f[2], height: r.height * f[3]))
                return path.union(body("oval", box, seed: seed))
            }
        case "cloud":
            let bumps: [[CGFloat]] = [
                [0.14, 0.62, 0.22], [0.28, 0.42, 0.28], [0.48, 0.34, 0.31], [0.68, 0.42, 0.28],
                [0.84, 0.62, 0.22], [0.80, 0.78, 0.23], [0.62, 0.84, 0.26], [0.38, 0.84, 0.26], [0.18, 0.78, 0.21],
            ]
            return bumps.reduce(CGPath(ellipseIn: r.insetBy(dx: r.width * 0.16, dy: r.height * 0.2), transform: nil)) {
                $0.union(.circle(r.relative(CGPoint(x: $1[0], y: $1[1])), $1[2] * r.size.short))
            }
        case "burst", "spiky":
            let burst = style == "burst"
            let n = burst ? 52 : 36
            for i in 0..<n {
                let variation = burst ? 0.05 * sin(CGFloat(i) * 2.3 + 0.6) : 0.22 * sin(CGFloat(i) * 1.9 + 0.8)
                let pt = polar(CGFloat(i) / CGFloat(n), i % 2 == 0 ? 1 + variation : (burst ? 0.8 : 0.64))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
        case "scallop":
            p.move(to: polar(0, 0.86))
            for i in 0..<12 {
                p.addQuadCurve(to: polar(CGFloat(i + 1) / 12, 0.86), control: polar((CGFloat(i) + 0.5) / 12, 1.24))
            }
        case "wobbly":
            let corners = [
                r.origin, CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY),
            ]
            p.move(to: r.origin)
            for i in 0..<4 {
                let a = corners[i]
                let v = corners[(i + 1) % 4] - a
                let normal = CGPoint(x: -v.y, y: v.x) * ((r.size.short * 0.045).bounded(2.5, 7) / max(1, v.length))
                let n = max(2, Int(v.length / 60))
                for j in 0..<n {
                    let mid = a + v * ((CGFloat(j) + 0.5) / CGFloat(n))
                    p.addQuadCurve(
                        to: a + v * (CGFloat(j + 1) / CGFloat(n)), control: mid + normal * (j % 2 == 0 ? -1 : 1))
                }
            }
        case "rect":
            return CGPath(
                roundedRect: r, cornerWidth: min(16, r.size.short / 3), cornerHeight: min(16, r.size.short / 3),
                transform: nil)
        default: return CGPath(rect: r, transform: nil)
        }
        p.closeSubpath()
        return p
    }
    private func tail(_ b: Balloon, _ tip: CGPoint, _ body: CGPath) -> CGPath {
        let p = CGMutablePath()
        let origin = b.rect.center
        let delta = tip - origin
        let angle = atan2(delta.y, delta.x)
        let distance = delta.length
        func unit(_ a: CGFloat) -> CGPoint { .init(x: cos(a), y: sin(a)) }
        func edge(_ a: CGFloat) -> CGFloat {
            var lo: CGFloat = 0
            var hi = b.rect.size.long * 1.6
            let u = unit(a)
            for _ in 0..<13 {
                let m = (lo + hi) / 2
                if body.contains(origin + u * m) { lo = m } else { hi = m }
            }
            return lo
        }
        let d = edge(angle)
        guard distance > d + 3 else { return p }
        let u = unit(angle)
        let v = CGPoint(x: -u.y, y: u.x)
        let available = distance - d
        if b.tail_shape == "dots" {
            let scale = (available / 60).bounded(0.45, 2.2)
            let specs: [(CGFloat, CGFloat)] = [(0.12, 11), (0.38, 8), (0.60, 6), (0.75, 4), (0.87, 3)]
            for (fraction, radius) in specs.prefix(available > 140 ? 5 : (available > 80 ? 4 : 3)) {
                let r = max(0.8, min(radius * scale, available * 0.096 * radius / 11))
                if fraction * available + r < available {
                    p.addPath(.circle(origin + u * (d + fraction * available), r))
                }
            }
        } else {
            let curved = b.tail_shape == "curved"
            let half =
                b.tail_shape == "line"
                ? max(1, CGFloat(b.tail_width) * 0.08) : CGFloat(b.tail_width) * (curved ? 0.65 : 0.5)
            let spread = min(.pi / 3, atan2(half, max(10, d)))
            var depth = d
            for i in 0...8 { depth = min(depth, edge(angle - spread + CGFloat(i) * spread / 4)) }
            depth = max(1, depth - (curved ? max(3, b.rect.size.short * 0.13) : 1))
            let a = origin + unit(angle - spread) * depth
            let z = origin + unit(angle + spread) * depth
            p.move(to: a)
            if curved {
                let bend = v * ((tip - (a + z) * 0.5).length * 0.24)
                p.addQuadCurve(to: tip, control: (a + tip) * 0.5 + bend)
                p.addQuadCurve(to: z, control: (z + tip) * 0.5 + bend)
            } else if b.tail_shape == "line" {
                p.addLine(to: tip - v * half)
                p.addLine(to: tip + v * half)
                p.addLine(to: z)
            } else {
                p.addLine(to: tip)
                p.addLine(to: z)
            }
            p.closeSubpath()
        }
        return p
    }
}

extension Balloon {
    var textBoxes: [CGRect] {
        if lobeCount > 0 {
            let parts: [[CGFloat]] =
                lobeCount == 2
                ? [[10, 14, 48, 30], [34, 56, 52, 30]] : [[9, 10, 44, 22], [41, 40, 48, 24], [9, 68, 50, 22]]
            return parts.map { f in
                CGRect(
                    x: rect.minX + rect.width * f[0] / 100, y: rect.minY + rect.height * f[1] / 100,
                    width: rect.width * f[2] / 100, height: rect.height * f[3] / 100)
            }
        }
        let x: CGFloat
        let y: CGFloat
        switch style {
        case "info":
            x = 0.06
            y = 0.06
        case "text", "caption", "scrim":
            x = 0.025
            y = 0.02
        case "panel", "rect", "softbox", "wobbly", "wobble":
            x = 0.08
            y = 0.08
        case "spiky", "explode":
            x = 0.23
            y = 0.22
        case "puffy", "burst":
            x = 0.2
            y = 0.18
        default:
            x = 0.14
            y = 0.14
        }
        return [rect.insetBy(dx: rect.width * x, dy: rect.height * y)]
    }
}
