import SwiftUI

private func pointSizes(_ range: ClosedRange<CGFloat>?) -> String {
    guard let range else { return "—" }
    let lo = String(format: "%.1f", range.lowerBound)
    let hi = String(format: "%.1f", range.upperBound)
    return lo == hi ? lo : "\(lo)–\(hi)"
}

struct TextContentControls: View {
    @ObservedObject var studio: Studio
    let layer: Element
    var body: some View {
        let b = layer.bubble
        let lobe = studio.selectedLobe
        let target = studio.textTarget(lobe)
        SectionBox(b.lobeCount == 0 ? "文字" : "文字 · 第 \(lobe + 1) 联 / 共 \(b.lobeCount) 联") {
            if b.lobeCount > 0 {
                Picker(
                    "编辑分联",
                    selection: Binding(
                        get: { lobe },
                        set: { index in
                            studio.canvas?.focus()
                            studio.canvas?.finishText()
                            if let next = studio.textTarget(index) {
                                studio.setTextSelection(next, range: NSRange(location: 0, length: 0))
                            }
                        })
                ) {
                    ForEach(0..<b.lobeCount, id: \.self) { Text("第 \($0+1) 联").tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
            }
            LetterField(studio: studio, target: target, value: b.string(lobe))
                .id(target)
                .frame(height: 84)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.22)))
            HStack {
                Text("\(b.string(lobe).count) 字").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("在画布上编辑") { studio.canvas?.startText(lobe) }.studioButtons(.link)
                    .disabled(!layer.pose.visible)
            }
            if !b.usesNewLayout {
                Button("启用新版排版…") {
                    studio.canvas?.focus()
                    if let target { studio.sheet = .upgradeLayout(target) }
                }
                Text("旧稿保持原排版。预览并启用后可使用竖排、局部样式和最小字号。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if b.usesNewLayout, let range = studio.selectedTextRange {
            InlineControls(studio: studio, balloon: b, range: range, lobe: lobe).id(studio.textSelection?.target)
        }
    }
}

private struct InlineControls: View {
    @ObservedObject var studio: Studio
    let balloon: Balloon
    let range: NSRange
    let lobe: Int
    @State private var customSize = ""
    private var parts: [TextRun] { balloon.partitions(lobe: lobe, range: range) }
    private var selected: String { (balloon.string(lobe) as NSString).substring(with: range) }
    private var sizeLabel: String {
        if Set(parts.map(\.size)).count > 1 { return "混合" }
        return parts.first?.size.map { String(format: "%.1f", $0) } ?? "继承"
    }
    var body: some View {
        let colors = Set(parts.map(\.color)), bolds = Set(parts.map(\.bold))
        let color = parts.first?.color ?? balloon.text_color
        let bold = parts.first?.bold ?? balloon.bold
        let actual = Lettering.actualSizes(balloon, lobe: lobe, selection: range)
        SectionBox("所选文字") {
            Text(selected).lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary)
            HStack(spacing: 9) {
                Text(colors.count > 1 ? "字色 · 混合" : "字色")
                ColorPicker(
                    "所选字色",
                    selection: Binding(
                        get: { Color(nsColor: NSColor(argb: color)) },
                        set: { new in
                            studio.styleSelectedText { $0.color = NSColor(new).hex }
                        })
                ).labelsHidden()
                ForEach(["#ffbd2436", "#ff235dba", "#ffed8526"], id: \.self) { value in
                    Button {
                        studio.styleSelectedText { $0.color = value }
                    } label: {
                        Circle().fill(Color(nsColor: NSColor(argb: value))).frame(width: 16, height: 16)
                    }.buttonStyle(PressStyle(hover: .swatch)).help(value == "#ffbd2436" ? "标红" : value)
                }
                Spacer()
                Button("继承") { studio.styleSelectedText { $0.color = nil } }.controlSize(.small)
            }
            HStack {
                Text("字号")
                TextField(sizeLabel, text: $customSize)
                    .frame(width: 50).textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if let size = Double(customSize), size.isFinite {
                            studio.styleSelectedText { $0.size = CGFloat(size.bounded(1, 4096)) }
                        }
                        customSize = ""
                    }
                Text("实际 \(pointSizes(actual))").font(.caption).monospacedDigit().lineLimit(1)
                Spacer()
                Button("继承") { studio.styleSelectedText { $0.size = nil } }.controlSize(.small)
            }
            HStack {
                Toggle(
                    bolds.count > 1 ? "粗体 · 混合" : "粗体",
                    isOn: Binding(
                        get: { bold },
                        set: { value in
                            studio.styleSelectedText { $0.bold = value }
                        })
                ).toggleStyle(.button).bold()
                Button("继承") { studio.styleSelectedText { $0.bold = nil } }.controlSize(.small)
                Spacer()
                Button("清除局部格式") { studio.styleSelectedText { $0 = InlineStyle() } }.controlSize(.small)
            }
        }.onChange(of: range) { _, _ in customSize = "" }
    }
}

struct FitControls: View {
    @ObservedObject var studio: Studio
    let layer: Element
    private var b: Balloon { layer.bubble }
    private func option<T>(_ path: WritableKeyPath<LayoutOptions, T>, _ value: T) -> Binding<T> {
        let key = studio.textTarget(studio.selectedLobe)
        return Binding(
            get: { b.layoutOptions?[keyPath: path] ?? value },
            set: { next in
                guard studio.textTarget(studio.selectedLobe) == key else { return }
                studio.editBubble("调整文字排版") { $0.layoutOptions?[keyPath: path] = next }
            })
    }
    var body: some View {
        if let options = b.layoutOptions {
            let result = Lettering.composed(b, lobe: studio.selectedLobe)
            SectionBox("方向与换行") {
                Picker("方向", selection: option(\.direction, .horizontal)) {
                    Text("横排").tag(WritingDirection.horizontal)
                    Text("竖排").tag(WritingDirection.verticalRL)
                }.pickerStyle(.segmented)
                Toggle("中文标点避头尾", isOn: option(\.punctuation, true))
                Toggle("均衡行长", isOn: option(\.balanced, true))
                if result.relaxedBreak {
                    Text("可用宽度不足，已按完整字素换行。").font(.caption).foregroundStyle(.orange)
                }
            }
            SectionBox("字号与适配") {
                ValueRow(
                    "最小字号", option(\.minimumSize, 1), 1...max(1.01, CGFloat(b.font_pt)), step: 0.5,
                    editing: studio.sliding
                )
                .disabled(b.font_pt <= 1)
                Toggle("优先扩大气泡", isOn: option(\.growFirst, true))
                Button("按文字扩框") { studio.growTextBox() }
                if b.runs.contains(where: { ($0.size ?? CGFloat(b.font_pt)) < options.minimumSize }) {
                    Text("局部字号低于下限。请增大局部字号或调低下限。").font(.caption).foregroundStyle(.orange)
                }
                if !b.overflowingLobes.isEmpty {
                    Label("文字超出 · 调整气泡或降低下限", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if result.factor < 0.999 {
                    Text("可用空间不足，文字已等比缩小至 \(Int((result.factor * 100).rounded()))%。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if studio.overlapsText(layer) {
                    Label("与其他文字框重叠", systemImage: "square.on.square").font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

struct UpgradeLayoutSheet: View {
    @ObservedObject var studio: Studio
    let target: TextTarget
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("预览新版排版").font(.title2.bold())
            if let e = studio.current, studio.textTarget(target.lobe) == target {
                let original = e.bubble
                let proposed = proposal(e)
                HStack(spacing: 12) {
                    example(original, title: "当前")
                    example(proposed.bubble, title: "启用后")
                }
                Text("仅更新此图层。保存后需要漫格 1.4 或更新版本，升级前的已保存版本可从项目历史恢复。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("取消") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
                    Button("启用新版排版") {
                        guard studio.textTarget(target.lobe) == target, studio.canEditOne else { return }
                        studio.change("启用新版排版") { $0.replace(proposed) }
                        studio.sheet = nil
                    }.keyboardShortcut(.defaultAction)
                }
            } else {
                Button("关闭") { studio.sheet = nil }
            }
        }.padding(22).frame(width: 586)
    }
    private func proposal(_ element: Element) -> Element {
        var updated = element
        updated.bubble.enableLayout()
        return updated.expandedText(in: studio.doc.rect)
    }
    private func preview(_ b: Balloon) -> CGImage? {
        var art = Artwork()
        art.rect = b.rect.padded(6)
        art.layers = [Element(.bubble(b))]
        return try? Renderer(doc: art, sources: studio.sources).image(maxEdge: 560)
    }
    private func example(_ b: Balloon, title: String) -> some View {
        VStack {
            Text(title).font(.headline)
            if let image = preview(b) {
                Image(decorative: image, scale: 2).resizable().scaledToFit().frame(width: 250, height: 220)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            Text("实际字号 " + pointSizes(Lettering.actualSizes(b, lobe: target.lobe))).font(.caption)
        }
    }
}

struct ActualSize: View {
    let b: Balloon
    let lobe: Int
    var body: some View {
        let sizes = Lettering.actualSizes(b, lobe: lobe)
        HStack {
            Text("设定 \(b.font_pt)")
            Spacer()
            Text("实际 " + pointSizes(sizes)).fontWeight(.medium)
        }.font(.callout).monospacedDigit().foregroundStyle(.secondary)
            .help("图层局部字号，与画布缩放和导出倍率无关")
    }
}
