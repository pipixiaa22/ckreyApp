import AppKit
import SwiftUI

extension Studio {
    func field<V>(_ path: WritableKeyPath<Element, V>, _ fallback: V, _ title: String = "修改图层") -> Binding<V> {
        let target = selection
        let page = currentPage.id, owner = project?.id
        let kind = current?.kind
        return Binding(
            get: { self.doc.element(target)?[keyPath: path] ?? fallback },
            set: { value in
                guard self.project?.id == owner, self.currentPage.id == page, self.selection == target,
                    self.current?.kind == kind
                else { return }
                self.edit(title, merge: String(describing: path)) { $0[keyPath: path] = value }
            })
    }
    func pageField<V>(_ path: WritableKeyPath<Page, V>, _ fallback: V, _ rebuild: Bool = true) -> Binding<V> {
        let page = currentPage.id, owner = project?.id
        return Binding(
            get: { self.doc.page?[keyPath: path] ?? fallback },
            set: { value in
                guard self.project?.id == owner, self.currentPage.id == page else { return }
                self.editPage(rebuild: rebuild) { $0[keyPath: path] = value }
            })
    }
    func dualField<V>(_ path: WritableKeyPath<Dual, V>, _ fallback: V) -> Binding<V> {
        let page = currentPage.id, owner = project?.id
        return Binding(
            get: { self.doc.dual?[keyPath: path] ?? fallback },
            set: { value in
                guard self.project?.id == owner, self.currentPage.id == page else { return }
                self.change("调整双图") {
                    $0.dual?[keyPath: path] = value
                    $0.fitMedia()
                }
            })
    }
    func adjustField(_ path: WritableKeyPath<Adjustments, Int>) -> Binding<Int> {
        let page = currentPage.id, owner = project?.id
        let target = selection
        return Binding(
            get: { self.adjusted?[keyPath: path] ?? 0 },
            set: { value in
                guard self.project?.id == owner, self.currentPage.id == page, self.selection == target else { return }
                guard var settings = self.adjusted else { return }
                settings[keyPath: path] = value
                self.adjust(settings, merge: String(describing: path))
            })
    }
    func sliding(_ active: Bool) {
        if active { beginGroup("调整参数") } else { endGroup() }
    }
}
extension Binding where Value == String {
    var paint: Binding<Color> {
        Binding<Color>(get: { Color(nsColor: NSColor(argb: wrappedValue)) }, set: { wrappedValue = NSColor($0).hex })
    }
}
extension Binding where Value == Int {
    var scalar: Binding<CGFloat> {
        Binding<CGFloat>(get: { CGFloat(wrappedValue) }, set: { wrappedValue = Int($0.rounded()) })
    }
}
extension Binding where Value == CGFloat {
    func percent(_ multiplier: CGFloat = 100) -> Binding<CGFloat> {
        Binding<CGFloat>(get: { wrappedValue * multiplier }, set: { wrappedValue = $0 / multiplier })
    }
}

struct SectionBox<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    @ViewBuilder let content: () -> Content
    let compact: Bool
    init(_ title: String, compact: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.compact = compact
        self.title = title
        self.content = content
    }
    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 10 : 12)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(dark ? Color.white.opacity(0.045) : Color.primary.opacity(0.035))
                .strokeBorder(dark ? Color.white.opacity(0.07) : Color.primary.opacity(0.06), lineWidth: 0.75)
        }
        .padding(.horizontal, 10).padding(.top, 8)
    }
}

// Integrate each movement separately so changing modifiers mid-drag never
// rescales the distance already travelled. Keep sub-step motion until it adds up.
struct ValueScrub {
    var value: CGFloat
    private var previous: CGFloat = 0
    private var remainder: CGFloat = 0

    init(_ value: CGFloat) { self.value = value }

    mutating func move(to x: CGFloat, flags: NSEvent.ModifierFlags, step: CGFloat, range: ClosedRange<CGFloat>) {
        let speed: CGFloat = flags.contains(.option) ? 0.2 : (flags.contains(.shift) ? 5 : 1)
        remainder += (x - previous) * speed / 4
        previous = x
        let steps = remainder.rounded(.towardZero)
        remainder -= steps
        value = (value + steps * step).bounded(range.lowerBound, range.upperBound)
        if (value == range.lowerBound && remainder < 0) || (value == range.upperBound && remainder > 0) {
            remainder = 0
        }
    }
}

struct ValueRow: View {
    let title: String
    @Binding var value: CGFloat
    var range: ClosedRange<CGFloat>
    let step: CGFloat
    let unit: String
    let editing: (Bool) -> Void
    let symbols: PhotoScale?
    @State private var reading: CGFloat?
    @State private var scrub: ValueScrub?
    @GestureState private var dragging = false

    private func finishScrub() {
        guard scrub != nil else { return }
        scrub = nil
        reading = nil
        editing(false)
    }

    private func scrubGesture(_ limited: Binding<CGFloat>) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { drag in
                let delta = drag.translation
                guard scrub != nil || abs(delta.width) > abs(delta.height) else { return }
                var current = scrub ?? ValueScrub(limited.wrappedValue)
                let previous = current.value
                let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
                current.move(to: delta.width, flags: flags, step: step, range: range)
                if scrub == nil { editing(true) }
                scrub = current
                if current.value != previous {
                    limited.wrappedValue = current.value
                    if symbols != nil { reading = limited.wrappedValue }
                }
            }
            .onEnded { _ in finishScrub() }
    }

    init(
        _ title: String, _ binding: Binding<CGFloat>, _ range: ClosedRange<CGFloat>, step: CGFloat = 1,
        unit: String = "", symbols: PhotoScale? = nil, editing: @escaping (Bool) -> Void = { _ in }
    ) {
        self.title = title
        _value = binding
        self.range = range
        self.step = step
        self.unit = unit
        self.symbols = symbols
        self.editing = editing
    }
    init(
        _ title: String, _ binding: Binding<Int>, _ range: ClosedRange<CGFloat>, unit: String = "",
        editing: @escaping (Bool) -> Void = { _ in }
    ) {
        self.init(title, binding.scalar, range, unit: unit, editing: editing)
    }
    var body: some View {
        let limited = Binding<CGFloat>(
            get: { value.bounded(range.lowerBound, range.upperBound) },
            set: { newValue in
                if newValue.isFinite { value = newValue.bounded(range.lowerBound, range.upperBound) }
            })
        HStack(spacing: symbols == nil ? 8 : 5) {
            Text(title).font(.callout).frame(width: symbols == nil ? 63 : 52, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.83)
                .contentShape(Rectangle())
                .pointerStyle(.columnResize)
                .help("左右拖动调整，按住 ⇧ 加快，按住 ⌥ 精调")
                .gesture(scrubGesture(limited))
                .onChange(of: dragging) { _, active in if !active { finishScrub() } }
                .onDisappear { finishScrub() }
            if let symbols { symbols.icon(high: false) }
            Slider(
                value: Binding<CGFloat>(
                    get: { limited.wrappedValue },
                    set: { v in
                        limited.wrappedValue = (v / step).rounded() * step
                        if reading != nil { reading = limited.wrappedValue }
                    }), in: range, onEditingChanged: { active in
                        if symbols != nil { reading = active ? limited.wrappedValue : nil }
                        editing(active)
                    }
            ).controlSize(.small).accessibilityLabel(title)
            if let symbols { symbols.icon(high: true) }
            TextField(
                title,
                value: Binding<Double>(
                    get: { Double(reading ?? limited.wrappedValue) }, set: { limited.wrappedValue = CGFloat($0) }),
                format: .number.precision(.fractionLength(0...(step < 1 ? 1 : 0))).grouping(.never)
            )
            .font(.system(.callout, design: .monospaced)).multilineTextAlignment(.center)
            .textFieldStyle(.roundedBorder).frame(width: symbols == nil ? 51 : 45)
            if !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(.secondary).frame(width: 13) }
        }
    }
}
struct ChoiceRow: View {
    var label: String
    @Binding var value: String
    var keys: [String]
    var labels: [String]
    var body: some View {
        Picker(label, selection: $value) {
            ForEach(keys.indices, id: \.self) { i in Text(labels[i]).tag(keys[i]) }
        }.studioHover()
    }
}
struct TintRow: View {
    private static let presets = ["#ffffffff", "#ff1f2024", "#ffffd341", "#ffff6256", "#ff4b80ed"]
    let title: String
    @Binding var value: String
    init(_ title: String, _ value: Binding<String>) {
        self.title = title
        self._value = value
    }
    var body: some View {
        let selected = NSColor(argb: value).hex
        let custom = !Self.presets.contains(selected)
        HStack(spacing: 8) {
            Text(title).font(.callout).lineLimit(1).minimumScaleFactor(0.9)
            Spacer(minLength: 0)
            ForEach(Self.presets, id: \.self) { color in
                let active = selected == color
                Button {
                    value = color
                } label: {
                    Circle().fill(Color(nsColor: NSColor(argb: color))).frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(.primary.opacity(0.16)))
                }.buttonStyle(PressStyle(scale: 0.90, hover: active ? .none : .swatch))
                .overlay {
                    if active { Circle().strokeBorder(.primary, lineWidth: 1.5).padding(-3.5).allowsHitTesting(false) }
                }
                .accessibilityLabel(color)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
            ColorPicker(title, selection: $value.paint).labelsHidden().studioHover()
                .overlay {
                    if custom {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.65), lineWidth: 1.5)
                            .padding(-2).allowsHitTesting(false)
                    }
                }
                .accessibilityAddTraits(custom ? .isSelected : [])
        }
    }
}

struct Inspector: View {
    let studio: Studio
    @State private var entrance: InspectorTab?
    @State private var offset: CGFloat = 0
    var tabs: [InspectorTab] {
        if studio.selectedIDs.count > 1 { return [.object, .layers] }
        var tabs: [InspectorTab] = []
        if studio.doc.page != nil || studio.doc.dual != nil { tabs.append(.page) }
        switch studio.current?.kind {
        case .bubble: tabs += [.object, .type, .effects]
        case .lines, .redaction: tabs += [.effects]
        case .media:
            tabs += [.object]
            if studio.current?.media.image != nil { tabs += [.photo] }
        default:
            if studio.currentPanel?.image != nil { tabs.append(.photo) }
            if studio.doc.meme != nil { tabs.append(.type) }
            if tabs.isEmpty { tabs.append(.object) }
        }
        if studio.inspector == .photo && !tabs.contains(.photo) { tabs.append(.photo) }
        return tabs + [.layers]
    }
    var body: some View {
        #if DEBUG
            let _ = { if BodyProbe.hit("inspector") { Self._printChanges() } }()
        #endif
        let options = tabs
        let displayed = options.contains(studio.inspector) ? studio.inspector : (options.first ?? .object)
        let media = studio.current?.kind == .media
        VStack(spacing: 0) {
            StudioTabs(title: "属性", options: options, selection: Binding(get: { displayed }, set: { studio.tab($0) })) { tab in
                tab == .object && studio.selectedIDs.count > 1 ? "共同属性" : (tab == .object && media ? "图片" : tab.rawValue)
            }.padding(.horizontal, 16).frame(height: 41)
            Divider()
            // Replace the old scroll view immediately. Only the newly
            // mounted inspector participates in the entrance animation.
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if displayed != .layers && !studio.canEditOne {
                            LayerSelectionInfo(studio: studio)
                        } else {
                            switch displayed {
                            case .layers: LayersInspector(studio: studio, scroll: scroll)
                            case .photo: AdjustInspector(studio: studio)
                            case .object:
                                if let e = studio.current, e.kind == .media {
                                    MediaInspector(studio: studio, e: e)
                                } else {
                                    VStack(alignment: .leading, spacing: 0) {
                                        ShapeInspector(studio: studio)
                                    }
                                    .studioAnimation(.easeInOut(duration: 0.26), value: studio.allBubbleShapes)
                                }
                            case .type: TypeInspector(studio: studio).id(studio.currentPage.id)
                            case .effects: EffectsInspector(studio: studio)
                            case .page: PageInspector(studio: studio).id(studio.currentPage.id)
                            }
                        }
                    }.padding(.bottom, 16)
                }.studioScrollFade()
            }
            .studioButtons(.automatic)
            .id(displayed)
            .transition(.identity)
            .animation(nil, value: displayed)
            .studioReveal(on: entrance, x: offset, from: 0.72, duration: 0.16)
            .onChange(of: displayed) { previous, next in
                // A selection may replace the tab set. Only slide between visible peers.
                if let from = options.firstIndex(of: previous), let to = options.firstIndex(of: next) {
                    offset = to > from ? 6 : -6
                } else {
                    offset = 0
                }
                entrance = next
            }
            .clipped()
        }.background(.bar)
    }
}

struct MediaInspector: View {
    let studio: Studio
    let e: Element
    var body: some View {
        SectionBox(e.media.video == nil ? "图片" : "视频") {
            Text(e.title).lineLimit(2).foregroundStyle(.secondary)
            if let ref = e.ref, let img = studio.sources[ref] {
                MediaThumbnail(image: img, ref: ref).id(ref)
                Text("\(img.width) × \(img.height) px").monospacedDigit().foregroundStyle(.secondary)
            }
            HStack {
                Button("水平翻转") { studio.flip(true) }
                Button("垂直翻转") { studio.flip(false) }
            }
            Toggle("锁定宽高比", isOn: studio.field(\.media.lock, true)).studioHover()
            ForEach([true, false], id: \.self) { width in
                let binding = Binding<CGFloat>(
                    get: { width ? e.media.size.width : e.media.size.height },
                    set: { v in
                        guard studio.current?.id == e.id else { return }
                        studio.edit("调整尺寸", merge: width ? "width" : "height") { item in
                            var size = item.media.size
                            if item.media.lock {
                                size = size.scaled(v / (width ? size.width : size.height))
                            } else if width {
                                size.width = v
                            } else {
                                size.height = v
                            }
                            if size.safe { item.media.size = size }
                        }
                        if studio.selection != .layer(e.id) { studio.fit() }
                    })
                ValueRow(width ? "宽度" : "高度", binding, 8...max(4096, e.media.size.long * 1.25), editing: studio.sliding)
            }
            if let image = studio.sources[e.ref] {
                Button("还原原始尺寸") {
                    studio.edit("还原尺寸") { $0.media.size = image.size }
                    studio.fit()
                }
            }
            if studio.selection == .right { Button("替换右侧素材…") { studio.pick(.right) } }
        }
        TransformInspector(studio: studio)
        if studio.doc.meme != nil { MemeFields(studio: studio) }
    }
}

private struct MediaThumbnail: View {
    let image: CGImage
    let ref: AssetRef
    @State private var preview: CGImage?

    var body: some View {
        // Reserve the final geometry without uploading a full-resolution photo
        // to SwiftUI for a 273 × 160 pt inspector preview.
        let small = image.size.long <= 560
        Color.clear
            .aspectRatio(image.size.width / image.size.height, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 160)
            .overlay {
                if let bitmap = small ? image : preview {
                    Image(decorative: bitmap, scale: 1).resizable().scaledToFit()
                }
            }
            .studioAnimation(value: preview != nil)
            .task {
                guard !small, preview == nil else { return }
                let result = await Task.detached(priority: .userInitiated) {
                    Filters.shared.image(image, key: ref.asset, recipe: .init(), maxEdge: 560)
                }.value
                if !Task.isCancelled { preview = result }
            }
    }
}

struct TransformInspector: View {
    let studio: Studio
    @State private var liveRotation: CGFloat?
    var body: some View {
        if let e = studio.current {
            SectionBox("图层属性") {
                ValueRow("不透明度", studio.field(\.pose.opacity, 1).percent(), 0...100, unit: "%", editing: studio.sliding)
                if case .layer = studio.selection, e.kind != .lines {
                    let angle = studio.field(\.pose.rotation, 0)
                    ValueRow("旋转", Binding(
                        get: { liveRotation ?? angle.wrappedValue },
                        set: { value in
                            angle.wrappedValue = value
                            if studio.previewingInteraction { liveRotation = value }
                        }), -180...180, unit: "°") { active in
                            studio.sliding(active)
                            if !active { liveRotation = nil }
                        }
                    HStack {
                        ForEach(0..<6, id: \.self) { i in
                            Button {
                                studio.align(i)
                            } label: {
                                Image(
                                    systemName: [
                                        "align.horizontal.left", "align.horizontal.center", "align.horizontal.right",
                                        "align.vertical.top", "align.vertical.center", "align.vertical.bottom",
                                    ][i]
                                ).frame(width: 16)
                            }
                            .help(alignmentNames[i])
                        }
                    }.controlSize(.small)
                }
            }
        }
    }
}

@MainActor final class AdjustmentReadout: ObservableObject {
    private var last = 0.0
    @Published private(set) var displayed: Adjustments?
    var recipe: Adjustments? {
        didSet {
            guard oldValue != recipe else { return }
            let now = CACurrentMediaTime()
            guard recipe == nil || now - last >= 0.050 else { return }
            last = now
            displayed = recipe
        }
    }
}

struct AdjustInspector: View {
    let studio: Studio
    @GestureState private var comparing = false
    @Environment(\.studioReduceMotion) private var reduced
    private func control(
        _ symbols: PhotoScale, _ title: String, _ field: WritableKeyPath<Adjustments, Int>,
        _ range: ClosedRange<CGFloat> = -100...100, scale: CGFloat = 1
    ) -> some View {
        let amount = studio.adjustField(field)
        return ValueRow(title, amount.scalar.percent(scale), range, step: scale, symbols: symbols, editing: studio.sliding)
        .contextMenu {
            Button("还原“\(title)”") { amount.wrappedValue = 0 }.disabled(amount.wrappedValue == 0)
        }
        .help(symbols == .exposure ? "曝光补偿（EV），右键可还原此项" : "\(title)，右键可还原此项")
    }

    var ref: AssetRef? { studio.currentPanel?.image ?? studio.current?.ref }
    var body: some View {
        if let a = studio.adjusted, let ref {
            SectionBox("调整颜色") {
                LevelsControl(studio: studio, changes: studio.adjustedPreview, image: studio.sources[ref], ref: ref, committed: a)
                    .disabled(studio.loadingPage || studio.resourceProblem != nil)
                    .id(studio.currentPage.id.uuidString + ref.asset)
                Divider()
                VStack(spacing: 6) {
                    control(.exposure, "曝光", \.exposure, -3...3, scale: 0.1)
                    control(.contrast, "对比度", \.contrast)
                    control(.highlights, "高亮标记", \.highlights, 0...100)
                    control(.shadows, "阴影", \.shadows, 0...100)
                }
                Divider()
                VStack(spacing: 6) {
                    control(.saturation, "饱和度", \.saturation)
                    control(.temperature, "色温", \.temperature)
                    control(.tint, "色调", \.tint)
                    control(.sepia, "棕褐色", \.sepia, 0...100)
                }
                Divider()
                control(.sharpness, "清晰度", \.sharpness)
                HStack {
                    Text("按住查看原图").padding(.horizontal, 12).frame(height: 25)
                        .background(
                            comparing ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 6))
                        .scaleEffect(comparing && !reduced ? 0.95 : 1)
                        .studioAnimation(comparing ? StudioMotion.highlight : StudioMotion.release, value: comparing)
                        .contentShape(Rectangle())
                        .studioHover(.tile(6))
                        .gesture(
                            DragGesture(minimumDistance: 0).updating($comparing) { _, pressed, _ in pressed = true }
                        )
                        .onChange(of: comparing) { _, pressed in studio.compare = pressed ? studio.selection : .none }
                        .onDisappear { if studio.compare != .none { studio.compare = .none } }
                    Spacer()
                    Button("全部还原") { studio.adjust(.init()) }.disabled(a == Adjustments())
                }
                if studio.currentPanel != nil {
                    Button("同步到其他分格", action: studio.syncAdjustments)
                } else if studio.doc.dual?.right?.media.image != nil, studio.doc.base?.media.image != nil,
                    studio.selection == .base || studio.selection == .right
                {
                    Button("同步到另一张图片", action: studio.syncAdjustments)
                }
            }
            .onDisappear { if studio.samplingWhite { studio.samplingWhite = false } }
            SectionBox("压暗与模糊") {
                Button {
                    var b = a
                    b.darken = 55
                    b.blur = 32
                    studio.adjust(b)
                } label: {
                    Label("一键压暗并模糊", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                }
                .controlSize(.large).help("压暗 55%，高斯模糊 32%")
                ValueRow("压暗", studio.adjustField(\.darken), 0...100, unit: "%", editing: studio.sliding)
                ValueRow("高斯模糊", studio.adjustField(\.blur), 0...100, unit: "%", editing: studio.sliding)
            }
            if let panel = studio.currentPanel, case .panel(let i) = studio.selection {
                PanelControls(studio: studio, panel: panel, index: i)
            } else {
                TransformInspector(studio: studio)
            }
            SectionBox("局部处理") {
                HStack {
                    Button("模糊区域") { studio.addEffect("blur") }
                    Button("马赛克") { studio.addEffect("pixelate") }
                }
            }
        } else {
            ContentUnavailableView(
                "选择一张图片", systemImage: "slider.horizontal.3", description: Text("选择底图、图片图层或已有图片的分格。"))
        }
    }
}

struct LayersInspector: View {
    @State private var hoverID: UUID?
    let studio: Studio
    let scroll: ScrollViewProxy
    var body: some View {
        SectionBox("图层") {
            HStack {
                Button {
                    studio.pick(.overlay)
                } label: {
                    Label("添加图层", systemImage: "plus")
                }
                Spacer()
                Group {
                    Button {
                        studio.raise(1)
                    } label: {
                        Image(systemName: "chevron.up")
                    }.help("上移一层")
                    Button {
                        studio.raise(-1)
                    } label: {
                        Image(systemName: "chevron.down")
                    }.help("下移一层")
                    Button(role: .destructive, action: studio.deleteSelection) { Image(systemName: "trash") }.help(
                        "删除选中图层")
                }.disabled(studio.selectionLocked)
            }
            let layers = studio.doc.layers
            VStack(spacing: 3) {
                if !layers.isEmpty {
                    ReorderStack(
                        ids: layers.reversed().map(\.id), axis: .vertical, length: 34, spacing: 3, scroll: scroll,
                        move: { id, index in studio.reorder(id, to: layers.count - 1 - index) }
                    ) { index in
                        let layer = layers[layers.count - 1 - index]
                        row(layer, .layer(layer.id))
                    }
                }
                if let page = studio.doc.page {
                    ForEach(page.panels.indices, id: \.self) { i in
                        Button {
                            activate(.panel(i))
                        } label: {
                            Label("分格 \(i+1)", systemImage: "photo").frame(maxWidth: .infinity, alignment: .leading)
                                .padding(9).background(
                                    studio.selection == .panel(i) ? Color.accentColor.opacity(0.17) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(PressStyle(scale: 0.98))
                            .studioAnimation(value: studio.selection == .panel(i))
                            .accessibilityAddTraits(studio.selection == .panel(i) ? .isSelected : [])
                    }
                } else {
                    if let right = studio.doc.dual?.right { row(right, .right) }
                    if let base = studio.doc.base { row(base, .base) }
                }
            }
            Text(studio.selectionLocked ? "选区含锁定图层，解锁后才能修改。" : "⌘ 点选多个图层，⇧ 连选。拖动可调整顺序。")
                .font(.caption).foregroundStyle(.secondary)
        }
        if studio.canEditOne { TransformInspector(studio: studio) }
    }
    // A separate double-tap recognizer defers the first click. Check AppKit's
    // click count only for mouse events, keeping keyboard actions and drags native.
    private func activate(_ target: Selection) {
        let event = NSApp.currentEvent
        let mouse = event?.type == .leftMouseUp || event?.type == .leftMouseDown
        let open = studio.selection == target && mouse && event?.clickCount == 2
        studio.canvas?.focus()
        if case .layer(let id) = target {
            if event?.modifierFlags.contains(.command) == true { studio.toggleSelection(id); return }
            if event?.modifierFlags.contains(.shift) == true { studio.selectRange(to: id); return }
            if open { studio.enterGroup(at: id) }
        }
        studio.select(target, openTab: open)
    }

    func row(_ e: Element, _ selection: Selection) -> some View {
        let selected = studio.selection == selection || studio.selectedIDs.contains(e.id)
        let group = studio.doc.group(containing: e.id)
        let title = studio.layerTitle(e)
        let active = hoverID == e.id || selected
        return HStack(spacing: 0) {
            if let group, let i = studio.doc.groups.firstIndex(where: { $0.id == group.id }) {
                RoundedRectangle(cornerRadius: 2).fill([Color.teal, .indigo, .orange][i % 3].opacity(0.78))
                    .frame(width: 3, height: 30).padding(.leading, 5).help(group.name)
            }
            Button {
                activate(selection)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: group != nil ? "square.stack.3d.up" : e.symbol).frame(width: 19)
                    Text(title).lineLimit(1).opacity(e.pose.visible ? 1 : 0.5)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 9).frame(maxWidth: .infinity, minHeight: 34).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.98))
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: "打开属性") { studio.select(selection) }
            .help(group.map { $0.name + " · " + title } ?? title)
            .contextMenu {
                if case .layer = selection, e.kind != .bubble {
                    Button("重命名图层…") { studio.renameLayer(e.id) }.disabled(studio.doc.isLocked(e.id))
                }
                if case .layer = selection, selected && studio.canPasteStyle {
                    Button("粘贴气泡样式") { studio.pasteBalloonStyle() }
                }
            }
            if case .layer = selection {
                if let group, group.locked {
                    Button {
                        studio.setLock(false, ids: group.members)
                    } label: {
                        Image(systemName: "lock.rectangle.stack.fill").frame(width: 28, height: 34)
                    }.buttonStyle(PressStyle(scale: 0.84)).help("解锁图层组")
                } else {
                    Button {
                        studio.setLock(!e.editorLocked, ids: [e.id], individual: true)
                    } label: {
                        Image(systemName: e.editorLocked ? "lock.fill" : "lock.open")
                            .foregroundStyle(e.editorLocked ? .primary : .secondary)
                            .opacity(active || e.editorLocked ? 1 : 0)
                            .frame(width: 28, height: 34).contentShape(Rectangle())
                    }.buttonStyle(PressStyle(scale: 0.84)).help(e.editorLocked ? "解锁图层" : "锁定图层")
                        .accessibilityLabel(e.editorLocked ? "解锁图层" : "锁定图层")
                }
            }
            Button {
                studio.change("显示或隐藏图层") { d in
                    guard var layer = d.element(selection), layer.id == e.id else { return }
                    layer.pose.visible.toggle()
                    d.replace(layer)
                }
                if e.kind == .media && e.media.video != nil { studio.player.reload(studio) }
            } label: {
                Image(systemName: e.pose.visible ? "eye" : "eye.slash")
                    .opacity(active || !e.pose.visible ? 1 : 0)
                    .frame(width: 38, height: 34).contentShape(Rectangle())
                    .studioReveal(on: e.pose.visible, y: 2)
            }.buttonStyle(PressStyle(scale: 0.84)).accessibilityLabel(e.pose.visible ? "隐藏图层" : "显示图层")
                .disabled(studio.doc.isLocked(e.id))
        }
        .background(
            selected ? Color.accentColor.opacity(0.17) : Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 7)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoverID = e.id } else if hoverID == e.id { hoverID = nil }
        }
        .studioAnimation(value: active)
        .studioAnimation(value: selected)
    }
}
