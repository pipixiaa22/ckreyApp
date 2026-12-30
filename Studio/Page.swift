import CoreGraphics
import Foundation

struct Seeded {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(truncatingIfNeeded: seed) }
    mutating func unit() -> CGFloat {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return CGFloat(state >> 32) / 4_294_967_296
    }
    mutating func choose<T>(_ array: [T]) -> T { array[Int(unit() * CGFloat(array.count))] }
    mutating func weights(_ n: Int, _ low: CGFloat, _ delta: CGFloat) -> [CGFloat] {
        let raw = (0..<n).map { _ in max(0.001, 1 + delta * (2 * unit() - 1)) }
        let scale = (1 - CGFloat(n) * low) / raw.reduce(0, +)
        return raw.map { low + scale * $0 }
    }
}

struct Panel: Codable, Equatable {
    @FlatRect var rect = CGRect.zero
    var seed = Int.random(in: 0..<Int(Int32.max))
    @Nullable var image: AssetRef? = nil
    var crop: [CGFloat] = [1, 0, 0]
    var adjustments: Adjustments?
    var settings: Adjustments {
        get { adjustments ?? .init() }
        set { adjustments = newValue }
    }
    var valid: Bool {
        rect.safe && crop.count == 3 && (0.099...5.001).contains(crop[0]) && abs(crop[1]) < 1.01 && abs(crop[2]) < 1.01
            && settings.valid && (image == nil || (image?.valid == true && image?.isImage == true))
    }
    func target(_ size: CGSize, cover: Bool = false) -> CGRect {
        let scaled = size.scaled(size.cover(rect.size) * (cover ? 1 : crop[0]))
        let offset =
            cover
            ? .zero
            : CGPoint(
                x: crop[1] * max(0, scaled.width - rect.width) / 2,
                y: crop[2] * max(0, scaled.height - rect.height) / 2)
        return CGRect(center: rect.center + offset, size: scaled)
    }
    mutating func pan(_ delta: CGPoint, imageSize: CGSize) {
        let box = target(imageSize)
        let dx = box.width - rect.width
        let dy = box.height - rect.height
        crop[1] = dx > 0.001 ? (crop[1] + delta.x * 2 / dx).bounded(-1, 1) : 0
        crop[2] = dy > 0.001 ? (crop[2] + delta.y * 2 / dy).bounded(-1, 1) : 0
    }
    mutating func fit(_ imageSize: CGSize) {
        crop = [max(0.1, imageSize.fit(rect.size) / imageSize.cover(rect.size)), 0, 0]
    }
    mutating func replace(_ ref: AssetRef?) {
        image = ref
        crop = [1, 0, 0]
        adjustments = nil
    }
}

struct PageStyle: Codable, Equatable {
    var page_color = "#fff2eee5", empty_color = "#ffe8e1d5", border_color = "#ff241f1b", placeholder_color = "#ff746d65"
    var border_width: CGFloat = 6, roughness: CGFloat = 34
    var image_background = "blur"
    var corner_radius: CGFloat?
    static let ink = [
        ["#f2eee5", "#e8e1d5", "#241f1b", "#746d65"], ["#ffffff", "#f4f4f2", "#111111", "#777773"],
        ["#171717", "#282828", "#f0ece2", "#aaa59b"], ["#f3dadd", "#ead0d3", "#4b232b", "#9b6670"],
        ["#17202b", "#243241", "#d5e1ec", "#8196aa"],
    ]
    static let photos = [
        ["#ffffff", "#eeeeee", "#ffffff", "#787878"], ["#111318", "#252933", "#111318", "#8b93a1"],
        ["#efe5d3", "#e4d6c0", "#fffaf0", "#82705a"], ["#ead5d8", "#dfc5ca", "#ffffff", "#9a6e76"],
        ["#38404a", "#4b5663", "#e8edf2", "#a4afbb"],
    ]
    mutating func palette(_ colors: [String]) {
        page_color = colors[0]
        empty_color = colors[1]
        border_color = colors[2]
        placeholder_color = colors[3]
    }
}

struct Layout: Codable, Equatable {
    static let ratios = ["Square · 1:1", "Portrait · 4:5", "Story · 9:16", "Landscape · 16:9", "Photo · 3:2"]
    static let templates = ["Auto", "Grid", "Mosaic", "Hero", "Filmstrip"]
    static let counts = [2, 4, 6, 7, 8]
    var panel_count = 2, margin = 22, row_gutter = 18, column_gutter = 12, variation = 48
    var composition = "Random", reading_direction = "Right to left"
    var show_numbers = false
    var split_angle: CGFloat = 0, split_ratio: CGFloat = 0.5
    var split_gap = 0, split_margin = 0, split_border = 0
    var photo_count = 4, gap = 18
    var layout_type = "Mosaic", aspect_ratio = "Portrait · 4:5"
    init() {}
    // Manga and collage store different subsets. Portrait fields were added after v1.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ field: inout T, _ key: CodingKeys) throws {
            if c.contains(key) { field = try c.decode(T.self, forKey: key) }
        }
        try read(&panel_count, .panel_count)
        try read(&margin, .margin)
        try read(&row_gutter, .row_gutter)
        try read(&column_gutter, .column_gutter)
        try read(&variation, .variation)
        try read(&composition, .composition)
        try read(&reading_direction, .reading_direction)
        try read(&show_numbers, .show_numbers)
        try read(&split_angle, .split_angle)
        try read(&split_ratio, .split_ratio)
        try read(&split_gap, .split_gap)
        try read(&split_margin, .split_margin)
        try read(&split_border, .split_border)
        try read(&photo_count, .photo_count)
        try read(&gap, .gap)
        try read(&layout_type, .layout_type)
        try read(&aspect_ratio, .aspect_ratio)
    }
    var valid: Bool {
        (Self.counts + [0]).contains(panel_count) && (2...9).contains(photo_count) && (0...160).contains(margin)
            && (0...120).contains(gap) && (0...100).contains(variation) && (0...80).contains(row_gutter)
            && (0...80).contains(column_gutter) && (0...100).contains(split_margin) && (0...80).contains(split_gap)
            && (0...100).contains(split_border) && (0.04999...0.95001).contains(split_ratio) && abs(split_angle) < 90
    }
}

struct DividerGeometry {
    enum Handle { case left, middle, right }
    let margin: CGFloat, gap: CGFloat, width: CGFloat, height: CGFloat
    let ratio: CGFloat, angle: CGFloat
    var start: CGFloat { margin + gap / 2 }
    var mid: CGPoint { .init(x: 540, y: start + height * ratio) }
    var rise: CGFloat { width * tan(angle * .pi / 180) }
    var left: CGPoint { mid - CGPoint(x: width / 2, y: rise / 2) }
    var right: CGPoint { mid + CGPoint(x: width / 2, y: rise / 2) }
    init(_ l: Layout) {
        margin = CGFloat(l.split_margin)
        gap = CGFloat(l.split_gap)
        width = 1080 - margin * 2
        height = 1920 - margin * 2 - gap
        ratio = l.split_ratio.bounded(0.05, 0.95)
        let limit = atan2(2 * height * max(0, min(ratio, 1 - ratio) - 0.05), width) * 180 / .pi
        angle = l.split_angle.bounded(-limit, limit)
    }
    func dragged(_ handle: Handle, dy: CGFloat, snap: CGFloat) -> (CGFloat, CGFloat) {
        if handle == .middle {
            var r = ratio + dy / height
            for mark: CGFloat in [1 / 3, 0.5, 2 / 3] where abs(mark - r) * height <= snap { r = mark }
            let edge = 0.05 + abs(rise) / (2 * height)
            return (r.bounded(edge, 1 - edge), angle)
        }
        let fixed = handle == .left ? right.y : left.y
        var y = ((handle == .left ? left.y : right.y) + dy).bounded(start + 0.05 * height, start + 0.95 * height)
        if abs(y - fixed) <= snap { y = fixed }
        let r = ((y + fixed) / 2 - start) / height
        return (r, atan2(handle == .left ? fixed - y : y - fixed, width) * 180 / .pi)
    }
    var rects: [CGRect] {
        let y = min(left.y, right.y) + gap / 2
        return [
            .init(x: margin, y: margin, width: width, height: max(left.y, right.y) - gap / 2 - margin),
            .init(x: margin, y: y, width: width, height: 1920 - margin - y),
        ]
    }
    func path(_ index: Int, overlap: CGFloat = 0) -> CGPath {
        let a = left
        let b = right
        let p = CGMutablePath()
        if index == 0 {
            p.addLines(between: [
                CGPoint(x: a.x, y: margin), CGPoint(x: b.x, y: margin),
                CGPoint(x: b.x, y: b.y - gap / 2 + overlap), CGPoint(x: a.x, y: a.y - gap / 2 + overlap),
            ])
        } else {
            p.addLines(between: [
                CGPoint(x: a.x, y: a.y + gap / 2 - overlap), CGPoint(x: b.x, y: b.y + gap / 2 - overlap),
                CGPoint(x: b.x, y: 1920 - margin), CGPoint(x: a.x, y: 1920 - margin),
            ])
        }
        p.closeSubpath()
        return p
    }
}

struct Page: Codable, Equatable {
    var mode: String
    var hiddenSourceIDs: [UUID]?
    var panels = [Panel]()
    var drag = "auto"
    var style = PageStyle()
    var layout = Layout()
    var seed = Int.random(in: 0..<Int(Int32.max))
    var manga: Bool { mode == "manga" }
    var split: Bool { manga && layout.panel_count == 2 }
    var divider: DividerGeometry { DividerGeometry(layout) }
    var size: CGSize {
        if manga { return split ? .init(width: 1080, height: 1920) : .init(width: 1600, height: 2263) }
        let h: [CGFloat] = [1600, 2000, 1600 * 16 / 9, 900, 1600 * 2 / 3]
        return .init(width: 1600, height: h[Layout.ratios.firstIndex(of: layout.aspect_ratio) ?? 0])
    }
    var valid: Bool {
        guard ["manga", "collage"].contains(mode), layout.valid, (1...9).contains(panels.count),
            panels.allSatisfy(\.valid), (0...256).contains(style.border_width),
            (0...100).contains(style.roughness), (0...1024).contains(style.corner_radius ?? 0)
        else { return false }
        return !split || (panels.count == 2 && abs(divider.angle - layout.split_angle) < 0.0001)
    }
    init(manga: Bool) {
        mode = manga ? "manga" : "collage"
        if !manga {
            layout.margin = 28
            style.palette(PageStyle.photos[1])
            style.corner_radius = 24
            style.border_width = 0
            style.roughness = 0
        }
        rebuild()
    }
    func path(_ i: Int, overlap: CGFloat = 0) -> CGPath {
        if split { return divider.path(i, overlap: overlap) }
        let r = panels[i].rect
        let radius = min(r.size.short / 2, style.corner_radius ?? 0)
        if radius > 0 { return CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }
        if !manga || style.roughness <= 0 { return CGPath(rect: r, transform: nil) }
        var rng = Seeded(panels[i].seed)
        let p = CGMutablePath()
        let corners = [
            r.origin, CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY),
        ]
        p.move(to: r.origin)
        for i in 0..<4 {
            let a = corners[i]
            let b = corners[(i + 1) % 4]
            for j in 1...28 {
                let v = (rng.unit() - 0.5) * style.roughness * 0.075
                let offset = j == 28 ? CGPoint.zero : (i % 2 == 0 ? CGPoint(x: 0, y: v) : CGPoint(x: v, y: 0))
                p.addLine(to: a + (b - a) * (CGFloat(j) / 28) + offset)
            }
        }
        p.closeSubpath()
        return p
    }
    func hit(_ point: CGPoint) -> Int? { panels.indices.first { path($0).contains(point) } }
    mutating func swap(_ a: Int, _ b: Int) {
        guard panels.indices.contains(a), panels.indices.contains(b), a != b else { return }
        let x = panels[a]
        let y = panels[b]
        panels[a].image = y.image
        panels[a].crop = y.crop
        panels[a].adjustments = y.adjustments
        panels[b].image = x.image
        panels[b].crop = x.crop
        panels[b].adjustments = x.adjustments
    }
    mutating func rebuild(shuffle: Bool = false) {
        if shuffle { seed = Int.random(in: 0..<Int(Int32.max)) }
        var rng = Seeded(seed)
        let loaded = panels.filter { $0.image != nil }
        let rects: [CGRect]
        if manga {
            if layout.panel_count == 0 {
                let choices = Layout.counts.filter { $0 >= max(4, loaded.count) }
                if !choices.isEmpty { layout.panel_count = rng.choose(choices) }
            }
            layout.panel_count = Layout.counts.first { $0 >= max(layout.panel_count, loaded.count) } ?? 8
            if split {
                let d = divider
                layout.split_ratio = d.ratio
                layout.split_angle = d.angle
                rects = d.rects
            } else {
                rects = comic(&rng)
            }
        } else {
            layout.photo_count = max(loaded.count, layout.photo_count.bounded(2, 9))
            rects = collage(&rng)
        }
        if panels.count > rects.count {
            let extras = panels.dropFirst(rects.count).filter { $0.image != nil }
            panels = Array(panels.prefix(rects.count))
            for p in extras {
                if let i = panels.firstIndex(where: { $0.image == nil }) { panels[i] = p }
            }
        }
        while panels.count < rects.count { panels.append(Panel()) }
        for i in rects.indices { panels[i].rect = rects[i] }
    }
    private func comic(_ rng: inout Seeded) -> [CGRect] {
        let patterns = [
            4: [[2, 2], [1, 2, 1], [1, 1, 2], [2, 1, 1]], 6: [[2, 2, 2], [1, 2, 3], [2, 1, 3], [3, 2, 1]],
            7: [[2, 2, 3], [1, 3, 3], [2, 3, 2], [3, 1, 3]], 8: [[2, 3, 3], [3, 2, 3], [2, 2, 4], [1, 3, 4]],
        ]
        let candidates = patterns[layout.panel_count] ?? [[2, 2]]
        let filtered = candidates.filter { p in
            let hi = p.max() ?? 1
            let lo = p.min() ?? 1
            switch layout.composition {
            case "Feature": return lo == 1
            case "Balanced": return hi - lo <= 1
            case "Dialogue": return hi <= 3
            case "Action": return hi >= 3 || lo == 1
            default: return true
            }
        }
        let rows = rng.choose(filtered.isEmpty ? candidates : filtered)
        let m = CGFloat(layout.margin)
        let rg = CGFloat(layout.row_gutter)
        let cg = CGFloat(layout.column_gutter)
        let v = CGFloat(layout.variation) / 100
        var heights = rng.weights(rows.count, rows.count == 3 ? 0.22 : 0.32, v)
        if layout.composition != "Balanced" {
            let index = rows.firstIndex(of: 1) ?? rng.choose(Array(rows.indices))
            heights[index] *= 1 + v * (0.18 + 0.30 * rng.unit())
        }
        let usable = (size.height - 2 * m - CGFloat(rows.count - 1) * rg) / heights.reduce(0, +)
        var y = m
        var result = [CGRect]()
        for (index, n) in rows.enumerated() {
            let w = size.width - 2 * m - CGFloat(n - 1) * cg
            let h = usable * heights[index]
            var x = m
            var row = [CGRect]()
            for fraction in rng.weights(n, n >= 4 ? 0.17 : 0.22, v) {
                row.append(CGRect(x: x, y: y, width: w * fraction, height: h))
                x += w * fraction + cg
            }
            if layout.reading_direction == "Right to left" { row.reverse() }
            result += row
            y += h + rg
        }
        return result
    }
    private func collage(_ rng: inout Seeded) -> [CGRect] {
        let box = CGRect(origin: .zero, size: size).padded(-CGFloat(layout.margin))
        let gap = CGFloat(layout.gap)
        let n = layout.photo_count
        let portrait = box.height >= box.width
        func grid(_ area: CGRect, _ count: Int) -> [CGRect] {
            let cols = Int(sqrt(CGFloat(count) * area.width / area.height).rounded()).bounded(1, count)
            let rows = (count + cols - 1) / cols
            let dy = min(gap, area.height / CGFloat(rows) * 0.85)
            let h = (area.height - dy * CGFloat(rows - 1)) / CGFloat(rows)
            return (0..<count).map { i in
                let row = i / cols
                let c = min(cols, count - row * cols)
                let dx = min(gap, area.width / CGFloat(c) * 0.85)
                let w = (area.width - dx * CGFloat(c - 1)) / CGFloat(c)
                return CGRect(
                    x: area.minX + CGFloat(i % cols) * (w + dx), y: area.minY + CGFloat(row) * (h + dy), width: w,
                    height: h)
            }
        }
        let type = layout.layout_type == "Auto" ? rng.choose(Array(Layout.templates.dropFirst())) : layout.layout_type
        switch type {
        case "Hero" where n > 2:
            let fraction: CGFloat = portrait ? 0.52 : 0.56
            let length = ((portrait ? box.height : box.width) - gap) * fraction
            let (hero, rest) = box.divided(atDistance: length + gap, from: portrait ? .minYEdge : .minXEdge)
            return [
                CGRect(
                    origin: hero.origin,
                    size: portrait
                        ? CGSize(width: box.width, height: length) : CGSize(width: length, height: box.height))
            ] + grid(rest, n - 1)
        case "Filmstrip":
            let length = portrait ? box.height : box.width
            let d = min(gap, 0.85 * length / CGFloat(n))
            let span = (length - d * CGFloat(n - 1)) / CGFloat(n)
            return (0..<n).map { i in
                let shift = (span + d) * CGFloat(i)
                if portrait { return CGRect(x: box.minX, y: box.minY + shift, width: box.width, height: span) }
                return CGRect(x: box.minX + shift, y: box.minY, width: span, height: box.height)
            }
        case "Mosaic":
            var rects = [box]
            while rects.count < n {
                let i =
                    rects.indices.max { rects[$0].width * rects[$0].height < rects[$1].width * rects[$1].height } ?? 0
                let r = rects.remove(at: i)
                let vertical = r.width / r.height > 0.82 + 0.36 * rng.unit()
                let length = vertical ? r.width : r.height
                let d = min(gap, length / 3)
                let pivot = (length - d) * (0.42 + 0.2 * rng.unit())
                let (a, rest) = r.divided(atDistance: pivot, from: vertical ? .minXEdge : .minYEdge)
                rects += [a, rest.divided(atDistance: d, from: vertical ? .minXEdge : .minYEdge).remainder]
            }
            return rects.sorted { $0.minY == $1.minY ? $0.minX < $1.minX : $0.minY < $1.minY }
        default: return grid(box, n)
        }
    }
}

extension Artwork {
    mutating func updatePage(_ page: Page) {
        self.page = page
        rect = CGRect(origin: .zero, size: page.size)
        for i in layers.indices {
            var e = layers[i]
            if e.kind == .lines, let p = e.lines.panel {
                let target = min(page.panels.count - 1, p)
                let new = page.panels[target].rect
                let old = e.lines.frame
                let pt = e.lines.focus
                e.lines.focus = new.relative(.init(x: (pt.x - old.minX) / old.width, y: (pt.y - old.minY) / old.height))
                e.lines.frame = new
                e.lines.panel = target
            } else if e.kind == .redaction, let p = e.mask.panel {
                let target = min(page.panels.count - 1, p)
                let new = page.panels[target].rect
                let old = e.mask.frame
                if old.width > 0 && old.height > 0 {
                    let pt = e.pose.pos
                    e.pose.pos = new.relative(
                        .init(x: (pt.x - old.minX) / old.width, y: (pt.y - old.minY) / old.height))
                    e.mask.rect = e.mask.rect.applying(.init(scaleX: new.width / old.width, y: new.height / old.height))
                }
                e.mask.frame = new
                e.mask.panel = target
            }
            layers[i] = e
        }
    }
}
