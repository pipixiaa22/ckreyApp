import SwiftUI

struct PageInspector: View {
    @ObservedObject var studio: Studio
    var body: some View {
        if let p = studio.doc.page {
            if p.manga { MangaControls(studio: studio, page: p) } else { CollageControls(studio: studio, page: p) }
            if case .panel(let i) = studio.selection, let selected = studio.currentPanel {
                PanelControls(studio: studio, panel: selected, index: i)
            }
            SectionBox("分格操作") {
                StudioTabs(
                    title: "拖动时", options: ["auto", "crop", "reorder"],
                    selection: studio.pageField(\.drag, "auto", false), showsTitle: true
                ) { $0 == "auto" ? "自动" : ($0 == "crop" ? "裁切" : "交换") }
                Text("自动模式下，在格内拖动调整构图，拖入另一格交换图片。滚轮可缩放单张图片。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            PageAppearance(studio: studio, p: p)
            if !p.manga { CollagePresets(studio: studio, p: p) }
        } else if let d = studio.doc.dual {
            SectionBox("双图设置") {
                Button(d.right == nil ? "添加右侧素材…" : "替换右侧素材…") { studio.pick(.right) }
                ValueRow("间隔", studio.dualField(\.gap, 4), 0...60, editing: studio.sliding)
                ValueRow("羽化", studio.dualField(\.feather, 0), 0...40, editing: studio.sliding)
                Toggle(
                    "显示分隔线",
                    isOn: Binding(get: { d.width > 0 }, set: { studio.dualField(\.width, 0).wrappedValue = $0 ? 3 : 0 })
                ).studioHover()
                TintRow("颜色", studio.dualField(\.color, "#485d76"))
                ValueRow("线条粗细", studio.dualField(\.width, 0), 0...30, step: 0.5, editing: studio.sliding)
            }
            if studio.doc.meme != nil { MemeFields(studio: studio) }
        }
    }
}
struct PanelControls: View {
    @ObservedObject var studio: Studio
    let panel: Panel, index: Int
    var body: some View {
        SectionBox(studio.doc.page?.split == true ? (index == 0 ? "上图" : "下图") : "第 \(index+1) 格") {
            HStack {
                Button(panel.image == nil ? "导入图片…" : "替换图片…") { studio.pick(.panels(index)) }
                if panel.image != nil {
                    Button("调色") { studio.showAdjust() }
                    Spacer()
                    Button("清空", role: .destructive, action: studio.deleteSelection)
                }
            }
            if panel.image != nil {
                ValueRow(
                    "图片缩放",
                    Binding<CGFloat>(
                        get: { panel.crop[0] * 100 },
                        set: { v in
                            guard studio.selection == .panel(index), studio.currentPanel != nil else { return }
                            studio.editPage("缩放分格", rebuild: false) { $0.panels[index].crop[0] = v / 100 }
                        }), 10...500, unit: "%", editing: studio.sliding)
                HStack {
                    Button("适应分格") { studio.fitPanel(index) }
                    Button("填满分格") { studio.editPage("填满分格", rebuild: false) { $0.panels[index].crop = [1, 0, 0] } }
                }
            }
        }.studioAnimation(StudioMotion.change, value: panel.image != nil)
    }
}

struct MangaControls: View {
    @ObservedObject var studio: Studio
    let page: Page
    var body: some View {
        SectionBox("漫画版式") {
            StudioTabs(
                title: "漫画版式", options: [true, false],
                selection: Binding(
                    get: { page.split },
                    set: { split in
                        studio.editPage { $0.layout.panel_count = split ? 2 : 6 }
                    })
            ) { $0 ? "竖屏双格" : "多格漫画" }
            VStack(alignment: .leading, spacing: 12) {
                if page.split { split } else { multi }
            }.studioReveal(on: page.split, x: 8)
        }
    }
    var split: some View {
        Group {
            HStack(spacing: 6) {
                ForEach([0, 1, -1], id: \.self) { v in
                    let chosen = v == 0 ? page.layout.split_angle == 0 : page.layout.split_angle * CGFloat(v) > 0
                    Button {
                        studio.editPage("切换分隔线") {
                            $0.layout.split_ratio = 0.5
                            $0.layout.split_angle = CGFloat(v) * 17
                        }
                    } label: {
                        VStack(spacing: 6) {
                            Canvas { ctx, s in
                                let x = s.width / 2
                                let r = CGRect(x: x - 14, y: 0, width: 28, height: 50)
                                ctx.fill(
                                    Path(roundedRect: r, cornerRadius: 3),
                                    with: .color(chosen ? .accentColor : .secondary))
                                let path = Path { path in
                                    path.move(to: CGPoint(x: x - 15, y: 25 - CGFloat(v) * 6))
                                    path.addLine(to: CGPoint(x: x + 15, y: 25 + CGFloat(v) * 6))
                                }
                                ctx.stroke(path, with: .color(.white), lineWidth: 2.5)
                            }.frame(height: 50)
                            Text(v == 0 ? "上下平分" : (v > 0 ? "左高右低" : "左低右高")).font(.caption)
                        }.frame(maxWidth: .infinity).padding(.vertical, 9)
                            .background(
                                chosen ? Color.accentColor.opacity(0.12) : .primary.opacity(0.045),
                                in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(PressStyle(hover: .tile(9)))
                        .studioAnimation(value: chosen)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            Button {
                studio.pick(.pair)
            } label: {
                Label("一次导入两张图…", systemImage: "photo.stack").frame(maxWidth: .infinity)
            }.studioButtons(.borderedProminent).controlSize(.large)
            HStack {
                ForEach(0..<3, id: \.self) { i in
                    Button(["上 1/3", "各一半", "上 2/3"][i]) {
                        studio.editPage("分隔比例") { $0.layout.split_ratio = [1 / 3, 0.5, 2 / 3][i] }
                    }
                }
                Spacer()
                Button {
                    studio.editPage("交换上下", rebuild: false) { $0.swap(0, 1) }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }.help("交换上下")
            }
            ValueRow(
                "上图占比", studio.pageField(\.layout.split_ratio, 0.5).percent(), 5...95, step: 0.1, unit: "%",
                editing: studio.sliding)
            ValueRow(
                "倾斜角度", studio.pageField(\.layout.split_angle, 0), -64...64, step: 0.1, unit: "°",
                editing: studio.sliding)
            ValueRow("分隔宽度", studio.pageField(\.layout.split_gap, 0), 0...80, editing: studio.sliding)
            ValueRow("页边距", studio.pageField(\.layout.split_margin, 0), 0...100, editing: studio.sliding)
            Text("拖动中间手柄调整占比，两端圆点调整斜度。按住 ⌥ 关闭吸附，Esc 取消。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    var multi: some View {
        Group {
            HStack {
                ForEach(0..<4, id: \.self) { i in
                    Button(["随机", "经典", "特写", "动作"][i]) {
                        studio.editPage("漫画构图", shuffle: true) {
                            $0.layout.panel_count = [0, 6, 4, 8][i]
                            $0.layout.composition = ["Random", "Balanced", "Feature", "Action"][i]
                        }
                    }
                }
            }.controlSize(.small)
            StudioTabs(
                title: "格数", options: [4, 6, 7, 8], selection: studio.pageField(\.layout.panel_count, 4),
                showsTitle: true
            ) { String($0) }
            ChoiceRow(
                label: "构图", value: studio.pageField(\.layout.composition, "Random"),
                keys: ["Random", "Feature", "Balanced", "Dialogue", "Action"], labels: ["随机", "特写", "均衡", "对话", "动作"])
            ChoiceRow(
                label: "阅读顺序", value: studio.pageField(\.layout.reading_direction, "Right to left"),
                keys: ["Right to left", "Left to right"], labels: ["从右到左", "从左到右"])
            Toggle("显示分格编号", isOn: studio.pageField(\.layout.show_numbers, false, false)).studioHover()
            ValueRow("页边距", studio.pageField(\.layout.margin, 22), 0...100, editing: studio.sliding)
            ValueRow("行间距", studio.pageField(\.layout.row_gutter, 18), 0...80, editing: studio.sliding)
            ValueRow("格间距", studio.pageField(\.layout.column_gutter, 12), 0...80, editing: studio.sliding)
            ValueRow("尺寸差异", studio.pageField(\.layout.variation, 48), 0...100, unit: "%", editing: studio.sliding)
            Button("重新生成版式") { studio.editPage("重新排版", shuffle: true) { _ in } }
        }
    }
}

struct CollageControls: View {
    @ObservedObject var studio: Studio
    let page: Page
    var body: some View {
        SectionBox("拼图布局") {
            HStack {
                Stepper(
                    "照片数量    \(page.layout.photo_count)", value: studio.pageField(\.layout.photo_count, 4), in: 2...9)
                    .studioHover()
                Button {
                    studio.editPage {
                        $0.layout.aspect_ratio =
                            page.size.height > page.size.width ? Layout.ratios[3] : Layout.ratios[1]
                    }
                } label: {
                    Image(systemName: "rectangle.portrait.rotate")
                }.help("切换横竖方向")
            }
            ChoiceRow(
                label: "比例", value: studio.pageField(\.layout.aspect_ratio, Layout.ratios[1]), keys: Layout.ratios,
                labels: ["方形 1:1", "竖版 4:5", "故事 9:16", "横版 16:9", "照片 3:2"])
            HStack(spacing: 4) {
                ForEach(Layout.templates.indices, id: \.self) { i in
                    let key = Layout.templates[i]
                    let on = key == page.layout.layout_type
                    Button {
                        studio.editPage { $0.layout.layout_type = key }
                    } label: {
                        VStack(spacing: 6) {
                            LayoutGlyph(page: page, kind: key).equatable().frame(height: 43)
                            Text(["自动", "网格", "错落", "主图", "胶片"][i]).font(.caption)
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                            .foregroundStyle(on ? Color.accentColor : Color.secondary)
                            .background(
                                on ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(PressStyle())
                        .studioAnimation(value: on)
                        .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack {
                Button("批量导入…") { studio.pick(.panels(0)) }
                Button {
                    studio.editPage("切换模板", shuffle: true) { p in
                        let current = p.layout.layout_type
                        p.layout.layout_type =
                            Layout.templates.dropFirst().filter { $0 != current }.randomElement() ?? "Grid"
                    }
                } label: {
                    Label("换个模板", systemImage: "shuffle")
                }
            }
            ValueRow("间距", studio.pageField(\.layout.gap, 18), 0...120, editing: studio.sliding)
            ValueRow("外边距", studio.pageField(\.layout.margin, 28), 0...160, editing: studio.sliding)
        }
    }
}
struct LayoutGlyph: View, Equatable {
    var page: Page, kind: String
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.page.seed == rhs.page.seed && lhs.page.layout == rhs.page.layout
    }
    var body: some View {
        Canvas { ctx, size in
            var p = page
            p.layout.layout_type = kind
            p.rebuild()
            let k = p.size.fit(CGSize(width: size.width - 6, height: size.height))
            let box = CGRect(center: CGPoint(x: size.width / 2, y: size.height / 2), size: p.size.scaled(k))
            for panel in p.panels {
                let r = panel.rect.applying(CGAffineTransform(scaleX: k, y: k)).moved(box.origin)
                ctx.fill(Path(roundedRect: r.padded(-0.55), cornerRadius: 1), with: .foreground)
            }
        }
    }
}
struct PageAppearance: View {
    @ObservedObject var studio: Studio
    let p: Page
    var body: some View {
        SectionBox("页面外观") {
            let colors = p.manga ? PageStyle.ink : PageStyle.photos
            HStack(spacing: 8) {
                ForEach(colors.indices, id: \.self) { i in
                    Button {
                        studio.editPage("更改主题", rebuild: false) { $0.style.palette(colors[i]) }
                    } label: {
                        HStack(spacing: 0) {
                            ForEach(0..<3, id: \.self) { j in Color(nsColor: NSColor(argb: colors[i][j])) }
                        }.frame(height: 28).clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.12)))
                    }.buttonStyle(PressStyle(hover: .tile(6))).help(
                        (p.manga ? ["暖纸", "经典墨色", "黑白", "玫瑰", "夜蓝"] : ["展览白", "午夜", "奶油", "浅粉", "石板灰"])[i])
                }
            }
            TintRow("纸张颜色", studio.pageField(\.style.page_color, "#ffffff", false))
            TintRow("边框颜色", studio.pageField(\.style.border_color, "#000000", false))
            TintRow("空白区域", studio.pageField(\.style.empty_color, "#eeeeee", false))
            if p.manga { TintRow("提示标记", studio.pageField(\.style.placeholder_color, "#746d65", false)) }
            if p.split {
                ValueRow("边框粗细", studio.pageField(\.layout.split_border, 0), 0...18, editing: studio.sliding)
            } else {
                ValueRow(
                    "边框粗细", studio.pageField(\.style.border_width, 0, false), 0...(p.manga ? 18 : 40),
                    editing: studio.sliding)
                if p.manga {
                    ValueRow(
                        "手绘感", studio.pageField(\.style.roughness, 34, false), 0...100, unit: "%",
                        editing: studio.sliding)
                } else {
                    ValueRow(
                        "圆角半径",
                        Binding<CGFloat>(
                            get: { p.style.corner_radius ?? 0 },
                            set: { v in studio.editPage(rebuild: false) { $0.style.corner_radius = v } }), 0...180,
                        editing: studio.sliding)
                }
            }
            StudioTabs(
                title: "留白", options: ["blur", "solid"], selection: studio.pageField(\.style.image_background, "blur", false),
                showsTitle: true
            ) { $0 == "blur" ? "模糊背景" : "纯色背景" }
        }
    }
}
struct CollagePresets: View {
    @ObservedObject var studio: Studio
    let p: Page
    @State private var presets = Preferences.presets
    @State private var selection: UUID?
    @State private var standard = Preferences.defaultID
    var body: some View {
        SectionBox("拼图预设") {
            Picker("预设", selection: $selection) {
                Text("当前布局").tag(Optional<UUID>.none)
                ForEach(presets) { preset in
                    Text(preset.name + (preset.id.uuidString == standard ? " · 默认" : "")).tag(Optional(preset.id))
                }
            }.studioHover().onChange(of: selection) { _, id in
                if let choice = presets.first(where: { $0.id == id }) {
                    studio.editPage("应用预设") {
                        $0.layout = choice.layout
                        $0.style = choice.style
                    }
                }
            }
            HStack {
                Button("存为新预设…") {
                    if let name = studio.prompt("保存拼图预设", initial: "布局 \(presets.count+1)") {
                        let item = CollagePreset(name: name, style: p.style, layout: p.layout)
                        presets.append(item)
                        Preferences.presets = presets
                        selection = item.id
                    }
                }
                if let i = presets.firstIndex(where: { $0.id == selection }) {
                    Menu("管理") {
                        Button("更新所选预设") {
                            presets[i].style = p.style
                            presets[i].layout = p.layout
                            Preferences.presets = presets
                        }
                        Button("重命名…") {
                            if let n = studio.prompt("重命名预设", initial: presets[i].name) {
                                presets[i].name = n
                                Preferences.presets = presets
                            }
                        }
                        Button("设为默认预设") {
                            standard = presets[i].id.uuidString
                            Preferences.defaultID = standard
                        }
                        Button("删除预设", role: .destructive) {
                            if studio.confirm("删除预设？", "不会更改现有项目。") {
                                if standard == presets[i].id.uuidString {
                                    standard = ""
                                    Preferences.defaultID = ""
                                }
                                selection = nil
                                presets.remove(at: i)
                                Preferences.presets = presets
                            }
                        }
                    }
                }
            }
        }
    }
}
