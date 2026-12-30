import SwiftUI

struct ReorderSheet: View {
    @ObservedObject var studio: Studio
    let preview: ReorderPreview
    @State private var image: CGImage?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("预览图层顺序").font(.title2.bold())
            Text(preview.crossingLock ? "这次移动会跨过锁定图层。请确认新的遮挡关系。" : "组内图层将按原顺序连在一起，请确认遮挡关系。")
                .foregroundStyle(.secondary)
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(.quaternary)
                    if let image {
                        Image(decorative: image, scale: 2).resizable().scaledToFit().padding(8)
                    } else if let error {
                        Text(error).padding()
                    } else {
                        ProgressView()
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(preview.proposed.layers.reversed()) { layer in
                            HStack {
                                Image(systemName: preview.proposed.isLocked(layer.id) ? "lock" : layer.symbol)
                                Text(layer.kind == .bubble ? layer.bubble.text : layer.title).lineLimit(1)
                                Spacer()
                            }.foregroundStyle(layer.pose.visible ? .primary : .secondary)
                        }
                    }
                }.frame(width: 164)
            }.frame(height: 300)
            HStack {
                Spacer()
                Button("取消") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("应用顺序") { studio.commitReorder(preview) }.keyboardShortcut(.defaultAction).disabled(image == nil)
            }
        }
        .padding(22).frame(width: 606)
        .task {
            let render = Renderer(
                doc: preview.proposed, sources: studio.sources, frames: studio.player.frames, previewEdge: 800)
            do { image = try await Task.detached { try render.image(maxEdge: 800) }.value } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct LayerTools: View {
    @ObservedObject var studio: Studio
    var body: some View {
        let group = studio.selectedGroup
        let locked = studio.selectionLocked
        Label("\(studio.selectedIDs.count) 个图层", systemImage: group != nil ? "square.stack.3d.up" : "rectangle.stack")
            .fontWeight(.medium).fixedSize()
        Divider().frame(height: 14)
        Menu("对齐") {
            ForEach(0..<6, id: \.self) { i in Button(alignmentNames[i]) { studio.align(i) } }
        }.fixedSize().disabled(locked)
        Menu("分布") {
            Button("水平等距") { studio.distribute(horizontal: true) }
            Button("垂直等距") { studio.distribute(horizontal: false) }
        }.fixedSize().disabled(locked || studio.selectionUnits.count < 3)
        if group != nil {
            Button("解组") { studio.ungroupSelection() }.disabled(!studio.canUngroup)
        } else {
            Button("编组") { studio.groupSelection() }.disabled(!studio.canGroup)
        }
        if let group {
            Button {
                studio.setLock(!group.locked, ids: group.members)
            } label: {
                Image(systemName: group.locked ? "lock.open" : "lock")
            }.help(group.locked ? "解锁图层组" : "锁定图层组")
        } else {
            Button {
                studio.setLock(!locked, ids: studio.selectedIDs)
            } label: {
                Image(systemName: locked ? "lock.open" : "lock")
            }.help(locked ? "解锁选区" : "锁定选区")
        }
        Spacer(minLength: 1)
        Button {
            studio.duplicate()
        } label: {
            Image(systemName: "plus.square.on.square")
        }.help("复制选中的图层")
        Button(role: .destructive, action: studio.deleteSelection) { Image(systemName: "trash") }.disabled(locked)
    }
}

struct LayerSelectionInfo: View {
    @ObservedObject var studio: Studio
    @ObservedObject private var fonts = FontCatalog.shared

    private func common<T: Equatable>(_ values: [T]) -> T? {
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }
    var body: some View {
        let ids = Set(studio.selectedIDs)
        let members = studio.doc.layers.filter { ids.contains($0.id) }
        let opacity = common(members.map { $0.pose.opacity })
        let bubbles = studio.selectedBalloons
        SectionBox(studio.selectedGroup?.name ?? "已选 \(members.count) 个图层") {
            HStack {
                Button(studio.selectionLocked ? "解锁" : "锁定") {
                    studio.setLock(!studio.selectionLocked, ids: studio.selectedIDs)
                }
                if studio.canUngroup { Button("解组") { studio.ungroupSelection() } }
                if studio.canGroup { Button("编组") { studio.groupSelection() } }
                Button("查看图层") { studio.tab(.layers) }
            }
            if studio.selectionLocked {
                Label("选区含锁定图层，解锁后才能修改。", systemImage: "lock").foregroundStyle(.secondary)
            } else {
                if opacity == nil { Text("不透明度 · 混合").foregroundStyle(.secondary) }
                ValueRow("不透明度", Binding<CGFloat>(
                    get: { (opacity ?? members.first?.pose.opacity ?? 1) * 100 },
                    set: { value in studio.editSelection("批量调整不透明度") { $0.pose.opacity = value / 100 } }
                ), 0...100, unit: "%", editing: studio.sliding)
            }
        }
        if !bubbles.isEmpty && !studio.selectionLocked {
            let family = common(bubbles.map(\.family))
            let size = common(bubbles.map(\.font_pt))
            let direction = common(bubbles.map { $0.layoutOptions?.direction ?? .horizontal })
            SectionBox("气泡 · \(bubbles.count) 个") {
                Button("粘贴气泡样式") { studio.pasteBalloonStyle() }.disabled(!studio.canPasteStyle)
                if common(bubbles.map { [$0.fill, $0.border, $0.text_color] }) == nil {
                    Text("配色 · 混合").foregroundStyle(.secondary)
                }
                BubblePalette { fill, border, text in
                    studio.editBalloons("批量配色") { $0.fill = fill; $0.border = border; $0.text_color = text }
                }
                Menu("字体　" + (family ?? "混合")) {
                    ForEach(fonts.families, id: \.self) { name in
                        Button(name) { studio.editBalloons("批量修改字体") { $0.setFont(name); $0.fit_display = [] } }
                    }
                }
                if size == nil { Text("字号 · 混合").foregroundStyle(.secondary) }
                ValueRow("字号", Binding<Int>(
                    get: { size ?? bubbles.first?.font_pt ?? 24 },
                    set: { value in studio.editBalloons("批量修改字号") { $0.setFont(size: value); $0.fit_display = [] } }
                ), 1...max(256, CGFloat(bubbles.map(\.font_pt).max() ?? 24)), unit: "pt", editing: studio.sliding)
                HStack {
                    Text("方向")
                    Spacer()
                    if direction == nil { Text("混合").foregroundStyle(.secondary) }
                    ForEach(WritingDirection.allCases, id: \.self) { d in
                        Button(d == .horizontal ? "横排" : "竖排") {
                            studio.editBalloons("批量修改文字方向") { $0.enableLayout(); $0.layoutOptions?.direction = d }
                        }.foregroundStyle(direction == d ? Color.accentColor : .primary)
                    }
                }
                option("标点避头尾", \.punctuation, bubbles)
                option("均衡行长", \.balanced, bubbles)
            }
            BubblePresets(studio: studio)
        }
    }

    private func option(_ title: String, _ key: WritableKeyPath<LayoutOptions, Bool>, _ bubbles: [Balloon]) -> some View {
        let state = common(bubbles.map { $0.layoutOptions?[keyPath: key] ?? false })
        return Toggle(title + (state == nil ? " · 混合" : ""), isOn: Binding(
            get: { state ?? false },
            set: { value in studio.editBalloons(title) { $0.enableLayout(); $0.layoutOptions?[keyPath: key] = value } }))
    }
}
