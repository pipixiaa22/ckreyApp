import AppKit

// The same screen-space policy drives drawing, hover, resize and corner rotation.
struct ResizeHandles {
    let points: [CGPoint]
    let visible: [Int]

    init(_ points: [CGPoint]) {
        self.points = points
        let width = (points[2] - points[0]).length
        let height = (points[6] - points[0]).length
        if min(width, height) < 28 {
            visible = [4]
        } else {
            visible = [0, 2, 4, 6] + (width >= 56 ? [1, 5] : []) + (height >= 56 ? [3, 7] : [])
        }
    }

    // Center the capsule on the layer's origin so the hover scale keeps
    // the midpoint fixed even for rotated or reflected selections.
    static func edgePath(_ points: [CGPoint], at index: Int, outset: CGFloat = 0) -> CGPath {
        let edge = points[(index + 1) % 8] - points[index - 1]
        var transform = CGAffineTransform(rotationAngle: atan2(edge.y, edge.x))
        let rect = CGRect(x: -5, y: -2.25, width: 10, height: 4.5).padded(outset)
        return CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: &transform)
    }

    func draw(_ c: CGContext, tint: CGColor, live: Bool) {
        let corners = CGMutablePath()
        for i in visible {
            let point = points[i]
            if i.isMultiple(of: 2) {
                corners.addPath(.circle(point, 3.5))
            } else {
                c.saved {
                    c.translateBy(x: point.x, y: point.y)
                    c.paint(Self.edgePath(points, at: i), fill: NSColor.white.cgColor, stroke: tint, width: 1.1)
                }
            }
        }
        c.saved {
            // Skip the blur while reshaping. A translation reuses the
            // complete handle image captured at the start of the drag.
            if !live {
                c.setShadow(offset: CGSize(width: 0, height: 1), blur: 2.5,
                    color: NSColor.black.withAlphaComponent(0.18).cgColor)
            }
            c.paint(corners, fill: NSColor.white.cgColor, stroke: tint, width: 1.3)
        }
    }
}

struct SnapFeedback {
    private var lastPulse = -Double.infinity

    // The pointer's correction changes continuously while pinned to the same line.
    mutating func entered(_ current: [SnapGuide], from previous: [SnapGuide], at time: Double) -> Bool {
        guard time - lastPulse >= 0.060, current.contains(where: { line in
            !previous.contains { $0.vertical == line.vertical && $0.coordinate == line.coordinate }
        }) else { return false }
        lastPulse = time
        return true
    }
}

extension StudioCanvas {
    enum HoverControl: Equatable {
        case corner(Int), edge(Int), tail(Int), curve(Int)
    }

    func showControl(_ control: Drag?) {
        let next: HoverControl?
        switch control {
        case .resize(_, let i): next = i.isMultiple(of: 2) ? .corner(i) : .edge(i)
        case .tail(_, let i): next = .tail(i)
        case .curve(_, _, let i): next = .curve(i)
        default: next = nil
        }
        guard next != hoverControl else { return }
        hoverControl = next
        hoverHighlight?.removeFromSuperlayer()
        hoverHighlight = nil
        guard let next, let item = studio.current, let layer = feedbackLayer else { return }
        let point: CGPoint, color: CGColor
        let mark = CAShapeLayer()
        switch next {
        case .corner(let index):
            point = handles(item)[index]
            color = tint
            mark.path = .circle(.zero, 3.5)
            mark.shadowPath = .circle(.zero, 6.5)
        case .edge(let index):
            let points = handles(item)
            point = points[index]
            color = tint
            mark.path = ResizeHandles.edgePath(points, at: index)
            mark.shadowPath = ResizeHandles.edgePath(points, at: index, outset: 3)
        case .tail(let index):
            point = screen(item.bubble.tips[index].applying(item.pose.transform))
            color = NSColor.systemOrange.cgColor
        case .curve(let index):
            guard let curve = item.bubble.bezier(at: studio.activeTail) else { return }
            point = screen((index == 0 ? curve.first : curve.second).applying(item.pose.transform))
            color = NSColor.systemBlue.cgColor
        }
        mark.position = point
        mark.strokeColor = color
        mark.lineWidth = 1.25
        mark.fillColor = NSColor.white.cgColor
        mark.shadowOpacity = 0.24
        mark.shadowColor = color
        mark.shadowOffset = .zero
        mark.shadowRadius = 1.5
        if mark.path == nil {
            mark.path = .circle(.zero, 7)
            mark.shadowPath = .circle(.zero, 10)
            let core = CAShapeLayer()
            core.path = .circle(.zero, 3.5)
            core.fillColor = color
            mark.addSublayer(core)
        }
        if !reducedMotion { mark.setAffineTransform(CGAffineTransform(scaleX: 1.22, y: 1.22)) }
        layer.addSublayer(mark)
        hoverHighlight = mark
        if !reducedMotion {
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 1
            pulse.toValue = 1.22
            pulse.duration = 0.10
            pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
            mark.add(pulse, forKey: "hover")
        }
    }

    // Render only the new topmost layer. The normal draw skips it until the
    // sprite hands back its dirty rect. No per-frame SwiftUI or document updates.
    func presentBubble(_ item: Element) {
        finishEntrance()
        guard !reducedMotion, textLayer == nil, let window, let host = feedbackLayer,
            studio.doc.layers.last?.id == item.id, !studio.loadingPage else { return }
        let area = screen(item.visualBounds).intersection(artwork).intersection(bounds).integral
        let retina = window.backingScaleFactor
        let pixels = area.size.scaled(retina)
        guard !area.isEmpty, pixels.width * pixels.height <= 2_097_152 else { return }
        let renderer = Renderer(doc: studio.doc, sources: studio.sources, scale: scale * retina)
        guard let image = try? Raster.make(pixels, draw: { c in
            c.scaleBy(x: retina, y: retina)
            c.translateBy(x: origin.x - area.minX, y: origin.y - area.minY)
            c.scaleBy(x: scale, y: scale)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            renderer.drawLayer(item, studio.doc.layers.count - 1, c)
        }) else { return }
        let sprite = CALayer()
        sprite.contents = image
        sprite.frame = area
        sprite.contentsScale = retina
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.86
        pop.toValue = 1
        pop.damping = 34
        pop.stiffness = 480
        pop.duration = 0.20
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.2
        fade.toValue = 1
        fade.duration = 0.12
        entrance = (item, sprite)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak sprite] in
            guard let self, let sprite, self.entrance?.sprite === sprite else { return }
            self.finishEntrance()
        }
        host.insertSublayer(sprite, at: 0)
        sprite.add(pop, forKey: "scale")
        sprite.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    func finishEntrance() {
        guard let current = entrance else { return }
        entrance = nil
        current.sprite.removeFromSuperlayer()
        setNeedsDisplay(current.sprite.frame.padded(2))
        redrawGuides()
    }
}
