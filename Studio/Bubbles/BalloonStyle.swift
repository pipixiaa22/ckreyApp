import Foundation

/// A value snapshot, deliberately separate from both the layer pasteboard and
/// the user's persistent new-balloon default.
struct BalloonStyle {
    private let source: Balloon
    init(_ balloon: Balloon) {
        var look = balloon
        look.text = ""
        look.lobes = []
        look.runs = []
        look.tips = []
        look.inset = nil
        look.fit_display = []
        source = look
    }

    /// Returns whether the body shape was compatible. Copy only appearance
    /// fields so a shape change cannot initialize the target's text or pose.
    @discardableResult
    func apply(to target: inout Balloon) -> Bool {
        let compatible =
            (source.tailed && target.tailed && source.lobeCount == target.lobeCount)
            || source.style == target.style
        if compatible { target.style = source.style }
        target.fill = source.fill
        target.border = source.border
        target.border_width = source.border_width
        target.outline = source.outline
        target.shadow = source.shadow
        target.accents = source.accents
        target.accent_amount = source.accent_amount
        target.font = source.font
        target.font_pt = source.font_pt
        target.font_locked = source.font_locked
        target.text_color = source.text_color
        target.text_outline_width = source.text_outline_width
        target.text_halo = source.text_halo
        target.capitalization = source.capitalization
        target.letter_spacing = source.letter_spacing
        target.line_spacing = source.line_spacing
        target.text_alignment = source.text_alignment
        if target.style == "text" && source.style == "text" { target.line_bars = source.line_bars }
        target.layoutOptions = source.layoutOptions
        if !target.runs.isEmpty && !target.usesNewLayout { target.enableLayout() }
        target.fit_mode = !target.usesNewLayout && source.fit_mode
        target.fit_display = []
        if source.tailed && target.tailed {
            let previous = target.tailCurves ?? []
            target.tail_width = source.tail_width
            target.setTailShape(source.tail_shape)
            if source.tail_shape == "bezier" {
                target.tailCurves = (0..<target.tail_count).map { index in
                    if index < source.tail_count { return source.curve(index) }
                    return previous.indices.contains(index) ? previous[index] : TailCurve()
                }
            }
        }
        return compatible
    }
}

extension Studio {
    var canCopyStyle: Bool { current?.kind == .bubble && selectedIDs.count == 1 }
    var selectedBalloons: [Balloon] {
        let ids = Set(selectedIDs)
        return doc.layers.compactMap { ids.contains($0.id) && $0.kind == .bubble ? $0.bubble : nil }
    }
    var canPasteStyle: Bool { !selectionLocked && styleClipboard != nil && !selectedBalloons.isEmpty }

    func editSelection(_ title: String, _ update: (inout Element) -> Void) {
        guard !selectionLocked, !selectedIDs.isEmpty else { return }
        let ids = Set(selectedIDs)
        change(title) { art in
            for i in art.layers.indices where ids.contains(art.layers[i].id) { update(&art.layers[i]) }
        }
    }
    func editBalloons(_ title: String, _ update: (inout Balloon) -> Void) {
        guard !selectionLocked else { return }
        editSelection(title) { element in
            guard element.kind == .bubble else { return }
            update(&element.bubble)
        }
    }
    func copyBalloonStyle() {
        guard canCopyStyle, let current else { return }
        styleClipboard = BalloonStyle(current.bubble)
        status = "已复制气泡样式"
    }
    func pasteBalloonStyle() {
        guard canPasteStyle, let styleClipboard else { return }
        applyBalloonStyle(styleClipboard)
    }
    func applyBalloonStyle(_ style: BalloonStyle) {
        canvas?.finishText()
        guard !selectionLocked, !selectedBalloons.isEmpty else { return }
        var incompatible = 0
        let skipped = selectedIDs.count - selectedBalloons.count
        editBalloons("粘贴气泡样式") { b in
            if !style.apply(to: &b) { incompatible += 1 }
        }
        status = "已应用样式" + (incompatible > 0 ? "，保留 \(incompatible) 个不兼容框的形状与联数" : "")
            + (skipped > 0 ? "，跳过 \(skipped) 个非气泡图层" : "")
    }
}

struct BubbleShelf: Codable, Equatable {
    struct Slot: Codable, Identifiable, Equatable {
        var id = UUID()
        var name: String
        var look: Balloon
    }
    var slots = [Slot]()
    var defaultID: UUID? {
        didSet { if defaultID != nil { creation = nil } }
    }
    private(set) var creation: BubbleCreation?
    var defaultSlot: Slot? { slots.first { $0.id == defaultID } }
    var defaultLook: Balloon? {
        if let preset = defaultSlot { return preset.look }
        guard let creation else { return nil }
        // Compatible snapshot for builds that only know the old default key.
        var result = creation.make(in: CGRect(x: 0, y: 0, width: 1080, height: 1080))
        result.ink_seed = 1.8
        return result
    }
    var hasDefault: Bool { defaultSlot != nil || creation != nil }
    var defaultChoice: String? { defaultSlot?.look.choice ?? creation?.choice }
    var defaultSummary: String { defaultSlot?.name ?? (creation ?? BubbleCreation()).summary }
    private static let key = "studio-bubble-presets"

    mutating func setCreation(_ value: BubbleCreation) {
        guard value.valid else { return }
        defaultID = nil
        creation = value == BubbleCreation() ? nil : value
    }

    func makeBubble(_ explicitChoice: String? = nil, in canvas: CGRect) -> Balloon {
        if let explicitChoice { return Balloon.make(style: explicitChoice, canvas: canvas) }
        if let preset = defaultSlot { return Balloon.make(style: nil, canvas: canvas, preset: preset.look) }
        return (creation ?? BubbleCreation()).make(in: canvas)
    }

    static func load(_ preferences: UserDefaults) -> BubbleShelf {
        if let data = preferences.data(forKey: key),
           var shelf = try? JSONDecoder().decode(Self.self, from: data), shelf.slots.count <= 6,
           Set(shelf.slots.map(\.id)).count == shelf.slots.count,
           shelf.slots.allSatisfy({ $0.look.valid && $0.look.inset == nil }) {
            if shelf.defaultSlot == nil { shelf.defaultID = nil }
            if shelf.defaultID != nil || shelf.creation?.valid == false { shelf.creation = nil }
            return shelf
        }
        var shelf = BubbleShelf()
        if let data = preferences.data(forKey: "bubble-default"),
           let old = try? JSONDecoder().decode(Balloon.self, from: data), old.valid {
            shelf.save(old, name: "原默认样式")
            shelf.defaultID = shelf.slots.first?.id
        }
        return shelf
    }

    func persist(_ preferences: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { preferences.set(data, forKey: Self.key) }
        if let look = defaultLook {
            preferences.set(try? JSONEncoder().encode(look), forKey: "bubble-default")
        } else { preferences.removeObject(forKey: "bubble-default") }
    }

    mutating func save(_ source: Balloon, name: String, replacing id: UUID? = nil) {
        var b = source
        b.inset = nil
        b.text = "输入文字…"
        b.lobes = []
        b.runs = []
        b.fit_display = []
        b.setTails(b.tail_count, reset: true)
        guard b.valid else { return }
        if let i = slots.firstIndex(where: { $0.id == id }) {
            slots[i].look = b
        } else if slots.count < 6 {
            slots.append(Slot(name: name, look: b))
        }
    }

    mutating func remove(_ id: UUID) {
        if defaultID == id { defaultID = nil }
        slots.removeAll { $0.id == id }
    }
}
