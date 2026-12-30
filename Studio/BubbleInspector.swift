import AppKit
import SwiftUI

struct ShapeInspector: View {
    @ObservedObject var studio: Studio
    @State private var pinnedChoice: String?
    private let columns = 4
    private let rowHeight: CGFloat = 50
    private let rowGap: CGFloat = 6

    // Preserve the collapsed rows when expanding, including a selected
    // uncommon shape. Choosing an extra style must not reorder an open grid.
    private var favorites: [Int] {
        var list = [0, 20, 14, 10, 6, 8, 16, 17]
        let choice = studio.allBubbleShapes ? pinnedChoice : studio.current?.bubble.choice
        if let choice, let i = Balloon.choices.firstIndex(of: choice), !list.contains(i) {
            list[7] = i
        }
        return list
    }

    private func grid(_ styles: [Int]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns), spacing: rowGap) {
            ForEach(styles, id: \.self) { i in
                let key = Balloon.choices[i]
                let selected = studio.current?.bubble.choice == key
                Button {
                    studio.setStyle(key)
                } label: {
                    VStack(spacing: 3) {
                        ShapeGlyph(style: key).frame(height: 28)
                        Text(key == "info" ? "信息框" : Balloon.choiceLabels[i]).font(.caption).lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }.padding(.vertical, 3)
                        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight)
                        .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.84))
                        .background(
                            selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.047),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.7))
                            }
                        }
                }.buttonStyle(PressStyle(hover: .tile(8))).help(Balloon.choiceLabels[i])
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .studioAnimation(value: selected)
            }
        }
    }

    var body: some View {
        let item = studio.current
        let common = favorites
        let extra = Balloon.choices.indices.filter { !common.contains($0) }
        let extraRows = (extra.count + columns - 1) / columns
        let expanded = studio.allBubbleShapes
        SectionBox(item == nil ? "添加气泡" : "气泡形状", compact: true) {
            VStack(spacing: 0) {
                grid(common)
                grid(extra)
                    .padding(.top, rowGap)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: expanded ? CGFloat(extraRows) * (rowHeight + rowGap) : 0, alignment: .top)
                    .clipped()
                    .disabled(!expanded)
                    .allowsHitTesting(expanded)
                    .accessibilityHidden(!expanded)
            }
            HStack {
                Button(expanded ? "收起样式" : "全部 \(Balloon.choices.count) 种样式") {
                    if !expanded { pinnedChoice = item?.bubble.choice }
                    studio.allBubbleShapes.toggle()
                }
                Spacer()
                if studio.canCopyStyle {
                    Button("复制样式") { studio.copyBalloonStyle() }.help(studio.shortcuts.help(.copyStyle))
                    Button("粘贴样式") { studio.pasteBalloonStyle() }
                        .disabled(!studio.canPasteStyle).help(studio.shortcuts.help(.pasteStyle))
                }
            }.controlSize(.small)
        }
        if let item, item.kind == .bubble {
            let b = item.bubble
            SectionBox("填充与描边", compact: true) {
                BubblePalette { fill, border, text in
                    studio.editBubble("应用配色") { $0.fill = fill; $0.border = border; $0.text_color = text }
                }
                TintRow("填充", studio.field(\.bubble.fill, "#ffffff"))
                ValueRow(
                    "填充不透明度",
                    Binding<CGFloat>(
                        get: { NSColor(argb: b.fill).alphaComponent * 100 },
                        set: { percent in
                            studio.editBubble("修改填充不透明度", merge: "alpha") {
                                $0.fill = NSColor(argb: $0.fill).withAlphaComponent(percent / 100).hex
                            }
                        }), 0...100, unit: "%", editing: studio.sliding)
                TintRow("描边", studio.field(\.bubble.border, "#141414"))
                HStack(spacing: 5) {
                    ForEach([0.0, 1, 2, 3.5, 5, 8], id: \.self) { width in
                        Button {
                            studio.editBubble { $0.border_width = width * max(0.4, b.rect.size.short / 150) }
                        } label: {
                            ZStack {
                                if width > 0 { Capsule().frame(height: width) } else { Image(systemName: "nosign") }
                            }.frame(width: 22, height: 16)
                        }.controlSize(.small)
                    }
                }
                ValueRow(
                    "粗细", studio.field(\.bubble.border_width, 2), 0...max(24, b.border_width), step: 0.5,
                    editing: studio.sliding)
            }
            if b.tailed {
                SectionBox("尾巴", compact: true) {
                    ChoiceRow(
                        label: "形状",
                        value: Binding(
                            get: { b.tail_shape },
                            set: { value in
                                studio.editBubble("更换尾巴") { $0.setTailShape(value) }
                            }), keys: Balloon.tailShapes,
                        labels: ["三角", "弧形", "细线", "思考圆点", "无尾巴", "贝塞尔小尾巴"])
                    if b.tailVisible && b.tail_shape != "dots" {
                        ValueRow(
                            "尾巴宽度", studio.field(\.bubble.tail_width, 40), 6...max(200, CGFloat(b.tail_width)),
                            editing: studio.sliding)
                    }
                    StudioTabs(
                        title: "数量", options: Array(0...3),
                        selection: Binding(
                            get: { b.tail_count }, set: { count in studio.editBubble { $0.setTails(count) } }),
                        showsTitle: true
                    ) { String($0) }
                    if b.tailVisible {
                        ChoiceRow(
                            label: "方向",
                            value: Binding(
                                get: { b.tail_position },
                                set: { v in
                                    studio.editBubble {
                                        $0.tail_position = v
                                        $0.setTails($0.tail_count, reset: true)
                                    }
                                }), keys: Balloon.directions, labels: ["左上", "上", "右上", "右", "右下", "下", "左下", "左"])
                        if b.tail_shape == "bezier" {
                            CurveInspector(studio: studio, balloon: b)
                        } else {
                            Text("拖动画布上的橙色圆点改变指向。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.studioAnimation(StudioMotion.change, value: b.tailVisible)
            }
            if b.style == "scrim" {
                SectionBox("字幕条") {
                    HStack {
                        Button("吸附顶部") { studio.align(3) }
                        Button("吸附底部") { studio.align(5) }
                        Button("铺满宽度") {
                            let r = studio.doc.rect
                            studio.edit("铺满宽度") {
                                $0.bubble.rect.origin.x = -r.width / 2
                                $0.bubble.rect.size.width = r.width
                                $0.pose.pos.x = r.midX
                            }
                        }
                    }
                }
            }
            TransformInspector(studio: studio)
            BubblePresets(studio: studio)
        }
    }
}
struct ShapeGlyph: View {
    let style: String
    var body: some View {
        Canvas { ctx, size in
            let box = CGRect(
                center: .init(x: size.width / 2, y: size.height * 0.45), size: .init(width: 39, height: 23))
            if style == "thought" {
                let x = size.width / 2
                ctx.stroke(Path(ellipseIn: CGRect(x: x - 17, y: 1, width: 34, height: 17)), with: .foreground, lineWidth: 1.35)
                for (dx, y, radius) in [(7.0, 21.0, 2.6), (1.0, 24.0, 1.8), (-4.0, 26.0, 1.05)] {
                    ctx.stroke(Path(ellipseIn: CGRect(x: x + dx - radius, y: y - radius, width: 2 * radius, height: 2 * radius)),
                               with: .foreground, lineWidth: 1)
                }
            } else if ["caption", "scrim", "text"].contains(style) {
                if style == "scrim" { ctx.fill(Path(box), with: .color(.secondary)) }
                ctx.draw(
                    Text(style == "caption" ? "Aa" : "T").font(.system(size: 17, weight: .bold)).foregroundColor(
                        style == "scrim" ? .white : .primary), at: box.center)
            } else {
                var b = Balloon()
                b.style = style
                b.rect = box
                b.tail_width = 9
                b.tips = [box.center + CGPoint(x: -12, y: 18)]
                if style == "cloud" { b.tail_shape = "dots" }
                ctx.stroke(
                    Path(BalloonPaths.shared.outline(b)), with: .foreground,
                    style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
            }
        }
    }
}

struct MemeFields: View {
    @ObservedObject var studio: Studio
    var body: some View {
        let pageID = studio.currentPage.id
        let owner = studio.project?.id
        SectionBox("表情包文字") {
            ForEach(0..<2, id: \.self) { i in
                TextField(
                    i == 0 ? "上方文字" : "下方文字",
                    text: Binding(
                        get: { studio.doc.meme?[i] ?? "" },
                        set: { value in
                            guard studio.project?.id == owner, studio.currentPage.id == pageID,
                                studio.doc.meme?.indices.contains(i) == true
                            else { return }
                            studio.change("编辑表情包", merge: "meme-\(i)") { $0.meme?[i] = value }
                        }), axis: .vertical
                ).textFieldStyle(.roundedBorder).lineLimit(1...4)
            }
        }
    }
}

struct TypeInspector: View {
    @ObservedObject var studio: Studio
    @ObservedObject private var fonts = FontCatalog.shared
    private static let alignments = [
        1: ("text.alignleft", "左对齐"), 132: ("text.aligncenter", "居中"),
        2: ("text.alignright", "右对齐"), 8: ("text.justify", "两端对齐"),
    ]
    var body: some View {
        if let e = studio.current, e.kind == .bubble {
            let b = e.bubble
            let vertical = b.layoutOptions?.direction == .verticalRL
            TextContentControls(studio: studio, layer: e).id(e.id)
            SectionBox("字体与排版") {
                Menu {
                    ForEach(
                        [
                            "PingFang SC", "Songti SC", "Hiragino Sans GB", "Comic Neue", "Inter", "Bangers", "Anton",
                            "Montserrat", "Klee One", "Yusei Magic", "Patrick Hand", "Permanent Marker",
                            "Dela Gothic One", "Luckiest Guy", "Mochiy Pop One", "Zen Kurenaido",
                        ], id: \.self
                    ) { family in
                        Button(family) { studio.editBubble("修改字体") { $0.setFont(family) } }
                    }
                    Divider()
                    Menu("所有系统字体") {
                        ForEach(fonts.families, id: \.self) { family in
                            Button(family) { studio.editBubble("修改字体") { $0.setFont(family) } }
                        }
                    }
                } label: {
                    HStack {
                        Text(b.family)
                        Spacer()
                    }
                }.studioHover()
                HStack {
                    Toggle(
                        "粗体",
                        isOn: Binding(get: { b.bold }, set: { value in studio.editBubble { $0.setFont(bold: value) } })
                    ).toggleStyle(.button).bold().studioHover()
                    Toggle(
                        "斜体",
                        isOn: Binding(
                            get: { b.italic }, set: { value in studio.editBubble { $0.setFont(italic: value) } })
                    ).toggleStyle(.button).italic().studioHover()
                    StudioTabs(
                        title: "对齐", options: [1, 132, 2, 8], selection: studio.field(\.bubble.text_alignment, 132),
                        symbol: { key in
                            if vertical {
                                return [
                                    1: "align.vertical.top", 132: "align.vertical.center", 2: "align.vertical.bottom",
                                    8: "text.justify",
                                ][key] ?? "align.vertical.center"
                            }
                            return Self.alignments[key]?.0 ?? "text.aligncenter"
                        }
                    ) { key in
                        if vertical { return [1: "上对齐", 132: "居中", 2: "下对齐", 8: "两端对齐"][key] ?? "居中" }
                        return Self.alignments[key]?.1 ?? "居中"
                    }
                }
                ValueRow(
                    "字号",
                    Binding<Int>(
                        get: { b.font_pt },
                        set: { n in
                            studio.editBubble("修改字号", merge: "font") {
                                $0.setFont(size: n)
                                $0.fit_mode = false
                                $0.fit_display = []
                            }
                        }), 1...max(300, CGFloat(b.font_pt)), editing: studio.sliding)
                ActualSize(b: b, lobe: studio.selectedLobe)
                TintRow("文字颜色", studio.field(\.bubble.text_color, "#000000"))
            }
            FitControls(studio: studio, layer: e)
            DisclosureGroup("更多排版选项") {
                VStack(spacing: 12) {
                    TintRow("文字描边", studio.field(\.bubble.outline, "#000000"))
                    ValueRow(
                        "描边宽度", studio.field(\.bubble.text_outline_width, 0), 0...30, step: 0.5, editing: studio.sliding
                    )
                    ValueRow(
                        vertical ? "列距" : "行距", studio.field(\.bubble.line_spacing, 0), -20...200,
                        editing: studio.sliding)
                    ValueRow("字距", studio.field(\.bubble.letter_spacing, 0), -10...100, editing: studio.sliding)
                    if !b.usesNewLayout {
                        Toggle(
                            "文字适应文本框",
                            isOn: Binding(
                                get: { b.fit_mode },
                                set: { fit in
                                    studio.editBubble {
                                        $0.fit_mode = fit
                                        $0.fit_display = []
                                    }
                                })
                        ).studioHover()
                    }
                    Toggle(
                        "英文大写",
                        isOn: Binding(
                            get: { b.capitalization == 1 },
                            set: { on in studio.editBubble { $0.capitalization = on ? 1 : 0 } })
                    ).studioHover()
                }.padding(.top, 10)
            }.padding(16)
            if b.style == "text" {
                SectionBox("文字样式") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                        ForEach(Balloon.textPresets.indices, id: \.self) { i in
                            Button(Balloon.textPresets[i]) { studio.editBubble("文字预设") { $0.textPreset(i) } }
                        }
                    }
                    Toggle("文字光晕", isOn: studio.field(\.bubble.text_halo, false)).studioHover()
                    Toggle("逐行底色", isOn: studio.field(\.bubble.line_bars, false)).studioHover()
                    TintRow("背景", studio.field(\.bubble.fill, "#000000"))
                }
            }
        }
        if studio.doc.meme != nil { MemeFields(studio: studio) }
    }
}

struct EffectsInspector: View {
    @ObservedObject var studio: Studio
    var body: some View {
        if let e = studio.current {
            switch e.kind {
            case .bubble: bubble(e)
            case .lines:
                SectionBox("速度线") {
                    ChoiceRow(
                        label: "线条", value: studio.field(\.lines.kind, "radial"), keys: ["radial", "burst", "streak"],
                        labels: ["集中线", "爆发线", "横向动感线"])
                    TintRow("颜色", studio.field(\.lines.color, "#000000"))
                    ValueRow("密度", studio.field(\.lines.density, 110), 4...320, editing: studio.sliding)
                    ValueRow(
                        "粗细", studio.field(\.lines.thickness, 4), 1...max(90, e.lines.thickness),
                        editing: studio.sliding)
                    ValueRow("中心留白", studio.field(\.lines.inner, 55), 5...90, unit: "%", editing: studio.sliding)
                    Button("焦点居中") { studio.edit("焦点居中") { $0.lines.focus = e.lines.frame.center } }
                    Text("拖动画布上的橙色圆点移动焦点。").font(.caption).foregroundStyle(.secondary)
                }
            case .redaction:
                SectionBox("局部遮挡") {
                    StudioTabs(
                        title: "方式", options: ["blur", "pixelate"], selection: studio.field(\.mask.mode, "blur"),
                        showsTitle: true
                    ) { $0 == "blur" ? "模糊" : "马赛克" }
                    ValueRow("强度", studio.field(\.mask.intensity, 55), 1...100, unit: "%", editing: studio.sliding)
                }
            case .media: EmptyView()
            }
            TransformInspector(studio: studio)
        }
    }
    @ViewBuilder func bubble(_ e: Element) -> some View {
        let b = e.bubble
        if b.tailed {
            SectionBox("漫画强调") {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 2),
                    alignment: .leading, spacing: 8
                ) {
                    ForEach(Balloon.accentKinds.indices, id: \.self) { i in
                        let key = Balloon.accentKinds[i]
                        Toggle(
                            ["网点", "强调线", "冲击星", "烟团", "闪电"][i],
                            isOn: Binding(
                                get: { b.accents.contains(key) },
                                set: { on in
                                    studio.editBubble("强调装饰") { value in
                                        value.accents.removeAll { $0 == key }
                                        if on { value.accents.append(key) }
                                    }
                                })).studioHover()
                    }
                    Button("全部清除") { studio.editBubble { $0.accents = [] } }.studioButtons(.link)
                }
                ValueRow("强度", studio.field(\.bubble.accent_amount, 50), 0...100, unit: "%", editing: studio.sliding)
            }
        }
        SectionBox("阴影") {
            HStack {
                Toggle("启用", isOn: studio.field(\.bubble.shadow.enabled, false)).studioHover()
                Spacer()
                Button("柔和") {
                    studio.editBubble {
                        $0.shadow = .init(enabled: true, blur: 16, offset_x: 7, offset_y: 8, opacity: 55)
                    }
                }
                Button("硬边") {
                    studio.editBubble {
                        $0.shadow = .init(enabled: true, blur: 0, offset_x: 9, offset_y: 10, opacity: 100)
                    }
                }
            }
            if b.shadow.enabled {
                TintRow("颜色", studio.field(\.bubble.shadow.color, "#000000"))
                ValueRow("模糊", studio.field(\.bubble.shadow.blur, 12), 0...160, editing: studio.sliding)
                ValueRow("水平偏移", studio.field(\.bubble.shadow.offset_x, 4), -150...150, editing: studio.sliding)
                ValueRow("垂直偏移", studio.field(\.bubble.shadow.offset_y, 4), -150...150, editing: studio.sliding)
                ValueRow("不透明度", studio.field(\.bubble.shadow.opacity, 80), 0...100, unit: "%", editing: studio.sliding)
            }
        }.studioAnimation(StudioMotion.change, value: b.shadow.enabled)
        SectionBox("气泡内嵌图片") {
            HStack {
                Button(b.inset == nil ? "选择图片…" : "替换图片…") { studio.pick(.inset(e.id)) }
                if b.inset != nil { Button("移除", role: .destructive) { studio.editBubble { $0.inset = nil } } }
            }
            if b.inset != nil {
                ValueRow("内边距", studio.field(\.bubble.inset_spacing, 25), 0...90, unit: "%", editing: studio.sliding)
                ValueRow("羽化", studio.field(\.bubble.inset_blur, 3), 0...40, editing: studio.sliding)
                ValueRow("不透明度", studio.field(\.bubble.inset_opacity, 100), 0...100, unit: "%", editing: studio.sliding)
                ValueRow("缩放", studio.field(\.bubble.inset_zoom, 100), 50...400, unit: "%", editing: studio.sliding)
                ValueRow("水平位置", studio.field(\.bubble.inset_dx, 0), -100...100, editing: studio.sliding)
                ValueRow("垂直位置", studio.field(\.bubble.inset_dy, 0), -100...100, editing: studio.sliding)
                Button("重置图片位置") {
                    studio.editBubble {
                        $0.inset_dx = 0
                        $0.inset_dy = 0
                        $0.inset_zoom = 100
                    }
                }
            }
        }.studioAnimation(StudioMotion.change, value: b.inset != nil)
    }
}

private struct CurveInspector: View {
    @ObservedObject var studio: Studio
    let balloon: Balloon
    var body: some View {
        let index = studio.activeTail.bounded(0, max(0, balloon.tail_count - 1))
        let presets: [(String, TailCurve)] = [
            ("左弯", .init(s1: 0.30, b1: 0.40, s2: 0.71, b2: 0.26)),
            ("右弯", .init(s1: 0.30, b1: -0.40, s2: 0.71, b2: -0.26)),
            ("轻 S", .init(s1: 0.28, b1: 0.36, s2: 0.72, b2: -0.28)),
            ("镜像", balloon.curve(index).mirrored), ("重置曲线", .init()),
        ]
        HStack {
            Text("尾巴 \(index + 1) / \(balloon.tail_count)").font(.callout.weight(.medium))
            Spacer()
            if balloon.tail_count > 1 {
                Picker("尾巴", selection: $studio.activeTail) {
                    ForEach(0..<balloon.tail_count, id: \.self) { Text("\($0 + 1)").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 116)
            }
        }
        HStack(spacing: 4) {
            ForEach(presets.indices, id: \.self) { i in
                Button(presets[i].0) {
                    studio.editBubble("调整尾巴曲线") { value in
                        guard value.tail_shape == "bezier", index < value.tail_count else { return }
                        value.syncCurves()
                        value.tailCurves?[index] = presets[i].1
                    }
                }
            }
        }.controlSize(.small)
        Text(balloon.bezier(at: index) == nil ? "把橙色尾尖拉出主体即可调整曲线。" : "拖动橙点改变指向，拖动蓝点分别调整尾根和尾尖的弯曲。")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
