import AppKit

/// Keep fractional trackpad motion with its page, layer and modifier only.
struct BubbleWheel {
    let page: UUID
    let layer: UUID
    let action: BubbleWheelAction
    let merge = UUID().uuidString
    var last: TimeInterval = 0
    var remainder: CGFloat = 0

    mutating func steps(_ delta: CGFloat, precise: Bool) -> Int {
        guard delta.isFinite, delta != 0 else { return 0 }
        // A notched wheel can report several lines for one detent.
        if !precise { return delta > 0 ? 1 : -1 }
        remainder += delta / 14
        let whole = remainder.rounded(.towardZero)
        remainder -= whole
        return Int(whole.bounded(-6, 6))
    }
}

extension StudioCanvas {
    func handleBubbleWheel(_ event: NSEvent) -> Bool {
        // Don't let the tail of a swipe change the bubble or move the canvas
        // after the modifier is released.
        if !event.momentumPhase.isEmpty {
            guard bubbleWheel != nil else { return false }
            if event.momentumPhase == .ended || event.momentumPhase == .cancelled { bubbleWheel = nil }
            return true
        }
        guard let action = studio.shortcuts.wheelAction(for: event.modifierFlags),
              drag == nil, !holdingSpace, textView == nil, studio.activeTextEditor == nil,
              studio.sheet == nil, !studio.inGesture, !studio.loadingPage, !studio.showingFilm,
              studio.introduction == nil, studio.canEditOne, let item = studio.current,
              item.pose.visible, case .bubble(let bubble) = item.content, bubble.tailed else {
            bubbleWheel = nil
            return false
        }
        let page = studio.currentPage.id
        let now = ProcessInfo.processInfo.systemUptime
        if event.phase == .began || bubbleWheel?.action != action || bubbleWheel?.layer != item.id ||
            bubbleWheel?.page != page || now - (bubbleWheel?.last ?? 0) > 0.45 {
            bubbleWheel = BubbleWheel(page: page, layer: item.id, action: action)
        }
        bubbleWheel?.last = now
        guard let steps = bubbleWheel?.steps(event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas),
              steps != 0, let merge = bubbleWheel?.merge else { return true }
        finishViewport()
        finishEntrance()
        studio.adjustBubble(action, steps: steps, merge: merge)
        return true
    }
}

extension Studio {
    func adjustBubble(_ action: BubbleWheelAction, steps: Int, merge: String) {
        guard steps != 0, canEditOne, let item = current, item.pose.visible,
              case .bubble(let bubble) = item.content, bubble.tailed else { return }
        switch action {
        case .size:
            let rect = bubble.rect
            let size = rect.size
            guard rect.safe, item.bounds.safe else { return }
            let factor = pow(1.05, CGFloat(steps))
            let limit = min(32768 / size.long, item.bounds.size.fit(doc.rect.size))
            let ratio = steps > 0 ? min(limit, factor) : max(8 / size.short, factor)
            guard steps > 0 ? ratio > 1 : ratio < 1 else { return }
            var resized = item
            resized.bubble.rect = CGRect(center: rect.center, size: size.scaled(ratio))
            guard resized.bubble.rect.safe else { return }
            resized.bubble.fit_display = []
            resized.clamp(to: doc.rect)
            // Preserve the point at which the tail meets the speaker when
            // the canvas edge nudges the resized balloon away from its center.
            if resized.pose.pos != item.pose.pos {
                let inverse = resized.pose.transform.inverted()
                resized.bubble.tips = bubble.tips.map { $0.applying(item.pose.transform).applying(inverse) }
            }
            guard resized.bubble.valid, resized.pose.valid else { return }
            change(action.title, merge: merge) { $0.replace(resized) }
        case .font:
            let size = (bubble.font_pt + steps).bounded(1, 4096)
            guard size != bubble.font_pt else { return }
            editBubble(action.title, merge: merge) {
                $0.setFont(size: size)
                $0.fit_mode = false
                $0.fit_display = []
            }
        }
    }
}
