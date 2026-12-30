import CoreGraphics
import Foundation

private extension CGPoint {
    func dot(_ p: CGPoint) -> CGFloat { x * p.x + y * p.y }
    func cross(_ p: CGPoint) -> CGFloat { x * p.y - y * p.x }
    var normal: CGPoint { CGPoint(x: -y, y: x) }
}

struct BezierTail {
    let root: CGPoint
    let tip: CGPoint
    let axis: CGPoint
    let length: CGFloat
    let first: CGPoint
    let second: CGPoint
    let curve: TailCurve
    let halfWidth: CGFloat

    init?(_ b: Balloon, index: Int, body: CGPath) {
        guard b.tail_shape == "bezier", b.tailVisible, b.tips.indices.contains(index), index < b.tail_count else {
            return nil
        }
        let tip = b.tips[index], curve = b.curve(index)
        guard tip.valid, curve.valid, !body.contains(tip) else { return nil }
        // The centre of a concave or multi-lobed outline need not be inside.
        // Cast from a real interior point and use the last outward crossing.
        let candidates = b.textBoxes.map(\.center) + [b.rect.center]
        guard let origin = candidates.filter({ body.contains($0) }).min(by: { ($0 - tip).length < ($1 - tip).length })
        else { return nil }
        let ray = tip - origin
        guard ray.length >= 3 else { return nil }
        let unit = ray * (1 / ray.length)
        var furthest: CGFloat = 0
        var last = CGPoint.zero, start = CGPoint.zero
        func visit(_ end: CGPoint) {
            let edge = end - last
            let denom = unit.cross(edge)
            defer { last = end }
            guard abs(denom) > 1e-9 else { return }
            let distance = (last - origin).cross(edge) / denom
            let t = (last - origin).cross(unit) / denom
            if t >= -1e-6, t <= 1 + 1e-6, distance <= ray.length { furthest = max(furthest, distance) }
        }
        body.flattened(threshold: 0.12).applyWithBlock { element in
            let step = element.pointee
            switch step.type {
            case .moveToPoint: start = step.points[0]; last = start
            case .addLineToPoint: visit(step.points[0])
            case .closeSubpath: visit(start)
            default: break
            }
        }
        guard furthest > 0 else { return nil }
        var lo = max(0, furthest - 0.6), hi = min(ray.length, furthest + 0.6)
        for _ in 0..<12 {
            let mid = (lo + hi) / 2
            if body.contains(origin + unit * mid) { lo = mid } else { hi = mid }
        }
        let root = origin + unit * lo
        let distance = (tip - root).length
        guard distance >= 3 else { return nil }
        self.root = root
        self.tip = tip
        self.axis = unit
        length = distance
        self.curve = curve
        first = root + (unit * curve.s1 + unit.normal * curve.b1) * distance
        second = root + (unit * curve.s2 + unit.normal * curve.b2) * distance
        halfWidth = min(CGFloat(b.tail_width) / 2, b.rect.size.short * 0.38, distance * 0.66)
    }

    func moved(_ handle: Int, to point: CGPoint) -> TailCurve {
        guard point.valid else { return curve }
        let p = (point - root) * (1 / length)
        let s = p.dot(axis), b = p.dot(axis.normal).bounded(-0.8, 0.8)
        var value = curve
        if handle == 0 {
            value.s1 = s.bounded(0.05, curve.s2 - 0.05)
            value.b1 = b
        } else {
            value.s2 = s.bounded(curve.s1 + 0.05, 0.95)
            value.b2 = b
        }
        return value.valid ? value : curve
    }

    func position(_ t: CGFloat) -> CGPoint {
        let k = 1 - t
        let a = root * (k * k * k) + first * (3 * k * k * t)
        let b = second * (3 * k * t * t) + tip * (t * t * t)
        return a + b
    }
    private func velocity(_ t: CGFloat) -> CGPoint {
        let k = 1 - t
        return (first - root) * (3 * k * k) + (second - first) * (6 * k * t) + (tip - second) * (3 * t * t)
    }

    func polygon() -> [CGPoint] {
        guard halfWidth > 0 else { return [] }
        var samples: [(t: CGFloat, point: CGPoint, arc: CGFloat)] = [(0, root, 0)]
        // Adaptive de Casteljau subdivision. Checking both control points also
        // handles S-curves whose midpoint lies on the chord.
        func subdivide(
            _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ t: CGFloat, _ step: CGFloat, _ level: Int
        ) {
            let chord = d - a
            let flatness = max(abs((b - a).cross(chord)), abs((c - a).cross(chord))) / max(chord.length, 1e-6)
            if level >= 8 || (level >= 3 && flatness <= 0.18) {
                samples.append((t + step, d, samples.last!.arc + chord.length))
                return
            }
            let ab = (a + b) * 0.5, bc = (b + c) * 0.5, cd = (c + d) * 0.5
            let left = (ab + bc) * 0.5, right = (bc + cd) * 0.5
            let mid = (left + right) * 0.5
            subdivide(a, ab, left, mid, t, step / 2, level + 1)
            subdivide(mid, right, cd, d, t + step / 2, step / 2, level + 1)
        }
        subdivide(root, first, second, tip, 0, 1, 0)
        let total = samples.last!.arc
        guard total > 0 else { return [] }
        var offsets = [CGPoint]()
        for (t, _, arc) in samples.dropLast() {
            let velocity = velocity(t)
            let acceleration = (second - first * 2 + root) * (6 * (1 - t)) + (tip - second * 2 + first) * (6 * t)
            let radius = pow(velocity.length, 3) / max(1e-8, abs(velocity.cross(acceleration)))
            let width = min(halfWidth * pow(max(0, 1 - arc / total), 1.25), radius * 0.72)
            offsets.append(velocity.normal * (width / max(velocity.length, 1e-8)))
        }
        // The overlap point sits inside the body. Union before stroking avoids
        // a dividing line at the base. Reject folds on extreme control drags.
        for i in 0...8 {
            let factor = pow(0.58, CGFloat(i))
            var left = [CGPoint](), right = [CGPoint]()
            for j in offsets.indices {
                left.append(samples[j].point + offsets[j] * factor)
                right.append(samples[j].point - offsets[j] * factor)
            }
            let overlap = root - axis * min(halfWidth * factor + 1, length * 0.32)
            let points = [overlap] + left + [tip] + right.reversed()
            if !Self.intersectsItself(points) { return points }
        }
        return []
    }
    static func intersectsItself(_ points: [CGPoint]) -> Bool {
        guard points.count > 3 else { return false }
        for i in 0..<(points.count - 2) {
            let a = points[i], b = points[i + 1], d = b - a
            for j in (i + 2)..<points.count where !(i == 0 && j == points.count - 1) {
                let c = points[j], end = points[(j + 1) % points.count]
                if max(c.x, end.x) < min(a.x, b.x) || min(c.x, end.x) > max(a.x, b.x)
                    || max(c.y, end.y) < min(a.y, b.y) || min(c.y, end.y) > max(a.y, b.y)
                {
                    continue
                }
                let e = end - c
                if d.cross(c - a) * d.cross(end - a) < 0 && e.cross(a - c) * e.cross(b - c) < 0 { return true }
            }
        }
        return false
    }
    var path: CGPath {
        let path = CGMutablePath()
        let points = polygon()
        if !points.isEmpty { path.addLines(between: points); path.closeSubpath() }
        return path
    }
}

extension Balloon {
    func bezier(at index: Int) -> BezierTail? {
        guard tail_shape == "bezier" else { return nil }
        return BezierTail(self, index: index, body: BalloonPaths.shared.body(style, rect, seed: ink_seed))
    }
}
