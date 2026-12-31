import CoreGraphics
import Foundation

/// Use the wire-format shape identifiers, never the current array indices
/// or translated names. New shapes are appended to existing arrangements.
struct BubbleShapeOrder: Equatable {
    static let preferenceKey = "studio-bubble-shape-order-v1"
    static let favorites = ["oval", "thought", "rect", "cloud", "explode", "twin", "info", "text"]
    static let standard = favorites + Balloon.choices.filter { !favorites.contains($0) }
    static let collapsedCount = favorites.count
    private(set) var keys: [String]
    var isCustom: Bool { keys != Self.standard }

    init(_ saved: [String] = []) {
        var remaining = Set(Self.standard)
        let known = saved.filter { remaining.remove($0) != nil }
        keys = known + Self.standard.filter { remaining.contains($0) }
    }

    init(preferences: UserDefaults) {
        self.init(preferences.stringArray(forKey: Self.preferenceKey) ?? [])
    }

    func persist(_ preferences: UserDefaults) {
        if isCustom {
            preferences.set(keys, forKey: Self.preferenceKey)
        } else {
            preferences.removeObject(forKey: Self.preferenceKey)
        }
    }

    /// Keep the original reveal-current-style behaviour until the user
    /// picks their own first eight. A custom row never changes on selection.
    func displayOrder(revealing current: String?) -> [String] {
        guard !isCustom, let current, let index = keys.firstIndex(of: current),
            index >= Self.collapsedCount
        else { return keys }
        let first = Array(keys.prefix(Self.collapsedCount - 1)) + [current]
        return first + Balloon.choices.filter { !first.contains($0) }
    }

    func moving(_ key: String, to destination: Int) -> Self {
        guard let index = keys.firstIndex(of: key), keys.indices.contains(destination), index != destination
        else { return self }
        var result = self
        result.keys.remove(at: index)
        result.keys.insert(key, at: destination)
        return result
    }
}

extension Balloon {
    static let tailLabels = ["三角", "弧形", "细线", "思考圆点", "无尾巴", "贝塞尔小尾巴"]
    static let directionLabels = ["左上", "上", "右上", "右", "右下", "下", "左下", "左"]

    static func choiceLabel(_ key: String) -> String {
        guard let index = choices.firstIndex(of: key) else { return key }
        return choiceLabels[index]
    }
}

/// Lightweight defaults retain the application's sizing rules for each
/// canvas. A saved full preset can still be selected instead.
struct BubbleCreation: Codable, Equatable {
    var shape = "oval"
    var tail = "wedge"
    var count = 1
    var direction = "Bottom Center"

    static let irregular = BubbleCreation(shape: "blob", tail: "curved")
    static let shapes = Balloon.choices.filter { !["text", "info", "caption", "scrim"].contains($0) }
    var valid: Bool {
        Self.shapes.contains(shape) && shape != "thought" && Balloon.tailShapes.contains(tail)
            && (1...3).contains(count) && Balloon.directions.contains(direction)
    }
    var choice: String { shape == "oval" && tail == "dots" ? "thought" : shape }
    var summary: String {
        let index = Balloon.tailShapes.firstIndex(of: tail) ?? 0
        return Balloon.choiceLabel(choice) + " · " + Balloon.tailLabels[index]
    }

    mutating func choose(_ key: String) {
        guard Self.shapes.contains(key) else { return }
        if key == "thought" {
            shape = "oval"
            tail = "dots"
            direction = "Bottom Right"
        } else {
            shape = key
            if key == "oval" && tail == "dots" { tail = "wedge" }
            if key == "cloud" && tail == "wedge" { tail = "dots" }
        }
    }

    static func from(_ b: Balloon) -> Self {
        guard b.tailed else { return Self() }
        return Self(
            shape: b.style, tail: b.tailVisible ? b.tail_shape : "none", count: max(1, b.tail_count),
            direction: Balloon.directions.contains(b.tail_position) ? b.tail_position : "Bottom Center")
    }

    func make(in canvas: CGRect) -> Balloon {
        var bubble = Balloon.make(style: choice, canvas: canvas)
        bubble.tail_position = direction
        bubble.setTailShape(tail)
        // The "none" shape hides the tails. Retain their count so changing
        // back to a visible shape in the inspector works in a single step.
        bubble.setTails(count, reset: true)
        return bubble
    }
}
