import Foundation

struct LayerGroup: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = "图层组"
    var members: [UUID]
    var locked = false
}

extension Artwork {
    var groups: [LayerGroup] {
        get { layerGroups ?? [] }
        set { layerGroups = newValue.isEmpty ? nil : newValue }
    }
    func group(containing id: UUID) -> LayerGroup? { groups.first { $0.members.contains(id) } }
    func isLocked(_ id: UUID) -> Bool {
        element(target(id))?.editorLocked == true || group(containing: id)?.locked == true
    }
    var validGroups: Bool {
        guard !groups.isEmpty else { return true }
        let ids = Set(layers.map(\.id))
        var groupsSeen = Set<UUID>(), assigned = Set<UUID>()
        for group in groups {
            guard groupsSeen.insert(group.id).inserted, !ids.contains(group.id),
                group.members.count >= 2, group.members.count <= layers.count
            else { return false }
            for member in group.members {
                guard ids.contains(member), assigned.insert(member).inserted else { return false }
            }
        }
        return true
    }
    mutating func repairGroups() {
        guard layerGroups != nil else { return }
        let ids = Set(layers.map(\.id))
        groups = groups.compactMap { group in
            var next = group
            next.members.removeAll { !ids.contains($0) }
            return next.members.count > 1 ? next : nil
        }
    }
    var requiresV3: Bool {
        !groups.isEmpty
            || elements.contains { item in
                item.editorLocked || (item.kind == .bubble && item.bubble.requiresV3)
            }
    }
}

enum WritingDirection: String, Codable, CaseIterable {
    case horizontal, verticalRL
}

struct LayoutOptions: Codable, Equatable, Hashable {
    var version = 1
    var direction = WritingDirection.horizontal
    var punctuation = true
    var balanced = true
    var minimumSize: CGFloat = 12
    var growFirst = true
    init(size: Int = 12) { minimumSize = CGFloat(size.bounded(1, 12)) }
}

struct TailCurve: Codable, Equatable, Hashable {
    var s1: CGFloat = 0.30, b1: CGFloat = 0.26
    var s2: CGFloat = 0.72, b2: CGFloat = 0.18
    var valid: Bool {
        s1.isFinite && s2.isFinite && b1.isFinite && b2.isFinite
            && s1 >= 0.05 && s2 <= 0.95 && s2 - s1 >= 0.05 - 1e-9 && abs(b1) <= 0.8 && abs(b2) <= 0.8
    }
    var mirrored: TailCurve { TailCurve(s1: s1, b1: -b1, s2: s2, b2: -b2) }
}

struct InlineStyle: Hashable {
    var color: String?
    var size: CGFloat?
    var bold: Bool?
    var inherited: Bool { color == nil && size == nil && bold == nil }
}

struct TextRun: Codable, Equatable, Hashable {
    var lobe: Int
    var startUTF16: Int
    var lengthUTF16: Int
    var color: String?
    var size: CGFloat?
    var bold: Bool?
    var range: NSRange { NSRange(location: startUTF16, length: lengthUTF16) }
    var style: InlineStyle { InlineStyle(color: color, size: size, bold: bold) }
    var validStyle: Bool {
        guard !style.inherited, size.map({ (1...4096).contains($0) }) ?? true else { return false }
        if let color {
            return color.utf8.count == 9 && color.first == "#"
                && color.dropFirst().allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        return true
    }
}

extension TextRun {
    init(lobe: Int, range: NSRange, style: InlineStyle) {
        self.init(
            lobe: lobe, startUTF16: range.location, lengthUTF16: range.length,
            color: style.color, size: style.size, bold: style.bold)
    }
}

extension Balloon {
    var runs: [TextRun] {
        get { textRuns ?? [] }
        set { textRuns = newValue.isEmpty ? nil : newValue }
    }
    var requiresV3: Bool {
        layoutOptions != nil || !runs.isEmpty || tail_shape == "bezier" || tailCurves != nil
    }
    var usesNewLayout: Bool { layoutOptions != nil }
    var validEditingData: Bool {
        if let options = layoutOptions {
            guard options.version == 1, options.minimumSize.isFinite, options.minimumSize >= 1,
                options.minimumSize <= CGFloat(font_pt)
            else { return false }
        }
        if tail_shape == "bezier", tips.count < tail_count { return false }
        if let curves = tailCurves {
            guard tail_shape == "bezier", curves.count == tail_count, curves.allSatisfy(\.valid) else { return false }
        }
        guard !runs.isEmpty else { return true }
        guard usesNewLayout else { return false }
        var lastLobe = -1, lastEnd = 0, length = 0
        var boundaries = Set<Int>()
        for run in runs {
            guard run.lobe >= lastLobe, (0..<max(1, lobeCount)).contains(run.lobe), run.validStyle else { return false }
            if run.lobe != lastLobe {
                lastLobe = run.lobe
                lastEnd = 0
                let value = string(run.lobe)
                length = value.utf16.count
                boundaries = value.graphemeBoundaries
            }
            guard run.startUTF16 >= lastEnd, run.startUTF16 < length, run.lengthUTF16 > 0,
                run.lengthUTF16 <= length - run.startUTF16, boundaries.contains(run.startUTF16)
            else { return false }
            lastEnd = run.startUTF16 + run.lengthUTF16
            guard boundaries.contains(lastEnd) else { return false }
        }
        return true
    }
    mutating func enableLayout() {
        if layoutOptions == nil { layoutOptions = LayoutOptions(size: font_pt) }
        fit_mode = false
        fit_display = []
    }
    mutating func setTailShape(_ value: String) {
        guard Self.tailShapes.contains(value) else { return }
        tail_shape = value
        if value == "bezier" && tips.count < tail_count { setTails(tail_count) } else { syncCurves() }
    }
    mutating func syncCurves() {
        guard tail_shape == "bezier" else { tailCurves = nil; return }
        var curves = Array((tailCurves ?? []).prefix(tail_count))
        while curves.count < tail_count { curves.append(TailCurve()) }
        tailCurves = curves
    }
    func curve(_ index: Int) -> TailCurve {
        if let curves = tailCurves, curves.indices.contains(index) { return curves[index] }
        return TailCurve()
    }
}

extension String {
    var graphemeBoundaries: Set<Int> {
        var offset = 0, result: Set<Int> = [0]
        for c in self {
            offset += c.utf16.count
            result.insert(offset)
        }
        return result
    }
    func containsTextRange(_ range: NSRange) -> Bool {
        let n = utf16.count
        guard range.location >= 0, range.location <= n, range.length >= 0, range.length <= n - range.location else {
            return false
        }
        return Range(range, in: self) != nil
    }
}
