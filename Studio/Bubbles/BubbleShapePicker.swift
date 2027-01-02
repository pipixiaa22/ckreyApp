import SwiftUI

struct BubbleShapePicker: View {
    let studio: Studio
    @State private var pinnedChoice: String?
    private struct Arrangement {
        let original: BubbleShapeOrder
        var visible: BubbleShapeOrder
    }
    @State private var arrangement: Arrangement?
    private var current: String? { studio.current?.bubble.choice }
    private var visibleKeys: [String] {
        studio.bubbleOrder.displayOrder(revealing: studio.allBubbleShapes ? pinnedChoice : current)
    }

    private func reorder(_ value: BubbleShapeOrder) {
        guard arrangement != nil else { return }
        arrangement?.visible = value
        studio.bubbleOrder = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(arrangement != nil ? "排列形状" : (studio.current == nil ? "添加气泡" : "气泡形状"))
                    .font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let arrangement {
                    Button("取消") {
                        studio.bubbleOrder = arrangement.original
                        self.arrangement = nil
                    }.keyboardShortcut(.cancelAction).help("还原本次排序前的位置")
                    Button("完成") { self.arrangement = nil }.fontWeight(.semibold).buttonStyle(.borderedProminent)
                } else {
                    Button {
                        studio.showSettings(.bubbles)
                    } label: {
                        Label("默认气泡", systemImage: studio.bubbleShelf.hasDefault ? "star.fill" : "star")
                    }.help("设置新建气泡 · " + studio.bubbleShelf.defaultSummary)
                    Button {
                        // Start with the icons exactly where the user sees
                        // them. Merely entering this mode saves nothing.
                        arrangement = Arrangement(original: studio.bubbleOrder, visible: BubbleShapeOrder(visibleKeys))
                    } label: {
                        Label("自定义", systemImage: "arrow.up.arrow.down")
                    }.help("拖动图标，调整形状的显示顺序")
                }
            }
            .controlSize(.small).studioButtons(.borderless).frame(height: 17)
            if let arrangement {
                BubbleSortingGrid(order: Binding(get: { arrangement.visible }, set: { reorder($0) }))
                    .padding(.vertical, 4)
                HStack {
                    Text("拖动排序，前 8 项收起后保留").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    Button("恢复原顺序") { reorder(BubbleShapeOrder()) }
                        .disabled(!arrangement.visible.isCustom)
                }.controlSize(.small)
            } else {
                choices
            }
        }
        .studioPanel(padding: 10)
        .padding(.horizontal, 10).padding(.top, 8)
        .onChange(of: studio.currentPage.id) { _, _ in arrangement = nil }
        .onChange(of: studio.selection) { _, _ in arrangement = nil }
    }

    @ViewBuilder private var choices: some View {
        let expanded = studio.allBubbleShapes
        let order = visibleKeys
        let first = Array(order.prefix(BubbleShapeOrder.collapsedCount))
        let more = Array(order.dropFirst(first.count))
        let height = BubbleGridLayout.height(for: more.count) + BubbleGridLayout.rowGap
        VStack(spacing: 0) {
            grid(first)
            grid(more)
                .padding(.top, BubbleGridLayout.rowGap)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: expanded ? height : 0, alignment: .top)
                .clipped()
                .disabled(!expanded)
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
        }
        HStack {
            Button(expanded ? "收起样式" : "全部 \(order.count) 种样式") {
                if !expanded { pinnedChoice = current }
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

    private func grid(_ keys: [String]) -> some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: BubbleGridLayout.columnGap), count: BubbleGridLayout.columns),
            spacing: BubbleGridLayout.rowGap
        ) {
            ForEach(keys, id: \.self) { key in
                let selected = current == key
                let isDefault = studio.bubbleShelf.defaultChoice == key
                Button {
                    studio.setStyle(key)
                } label: {
                    BubbleShapeTile(key: key, selected: selected)
                        .background(
                            selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.047),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.7))
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if isDefault {
                                Image(systemName: "star.fill").font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(.orange).padding(3).accessibilityHidden(true)
                            }
                        }
                }
                .buttonStyle(PressStyle(hover: .tile(8)))
                .help(Balloon.choiceLabel(key) + (isDefault ? " · 新建默认" : ""))
                .accessibilityLabel(Balloon.choiceLabel(key))
                .accessibilityValue(isDefault ? "新建默认" : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .studioAnimation(value: selected)
            }
        }
    }
}

struct BubbleShapeTile: View {
    let key: String
    var selected = false
    var hasHandle = false
    var body: some View {
        VStack(spacing: 3) {
            ShapeGlyph(style: key).frame(height: 28)
                .scaleEffect(hasHandle ? 0.90 : 1).offset(x: hasHandle ? 1.5 : 0)
            Text(key == "info" ? "信息框" : Balloon.choiceLabel(key))
                .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.vertical, 3).frame(maxWidth: .infinity)
        .frame(height: BubbleGridLayout.rowHeight)
        .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.84))
        .contentShape(Rectangle())
    }
}

/// Hit-test the original grid, not its animated children. Each icon keeps
/// the same grab offset when it crosses a row or the first-eight boundary.
struct BubbleGridLayout {
    static let columns = 4
    static let columnGap: CGFloat = 5
    static let rowHeight: CGFloat = 50
    static let rowGap: CGFloat = 6
    let width: CGFloat
    let count: Int

    static func height(for count: Int) -> CGFloat {
        let rows = (count + columns - 1) / columns
        return max(0, CGFloat(rows) * (rowHeight + rowGap) - rowGap)
    }
    var cellWidth: CGFloat {
        max(1, (width - CGFloat(Self.columns - 1) * Self.columnGap) / CGFloat(Self.columns))
    }
    func rect(_ index: Int) -> CGRect {
        CGRect(
            x: CGFloat(index % Self.columns) * (cellWidth + Self.columnGap),
            y: CGFloat(index / Self.columns) * (Self.rowHeight + Self.rowGap),
            width: cellWidth, height: Self.rowHeight)
    }
    func slot(at point: CGPoint, dropping: Bool) -> Int? {
        let area = CGRect(x: 0, y: 0, width: width, height: Self.height(for: count))
        guard count > 0, area.contains(point) else { return nil }
        let column = Int((point.x + Self.columnGap / 2) / (cellWidth + Self.columnGap))
        let row = Int((point.y + Self.rowGap / 2) / (Self.rowHeight + Self.rowGap))
        let index = row * Self.columns + column
        // The empty cells on the last row are a natural place to drop at the end.
        if dropping { return min(index, count - 1) }
        return index < count && rect(index).contains(point) ? index : nil
    }
}

private struct BubbleSortingGrid: View {
    @Binding var order: BubbleShapeOrder
    @GestureState private var drag: DragGesture.Value?
    @Environment(\.studioReduceMotion) private var reduced

    var body: some View {
        GeometryReader { geometry in
            let layout = BubbleGridLayout(width: geometry.size.width, count: order.keys.count)
            let source = drag.flatMap { layout.slot(at: $0.startLocation, dropping: false) }
            let target = drag.flatMap { layout.slot(at: $0.location, dropping: true) }
            let dragging = source.map { order.keys[$0] }
            let preview = dragging.flatMap { key in target.map { order.moving(key, to: $0) } } ?? order
            ZStack(alignment: .topLeading) {
                if dragging != nil, let index = target ?? source {
                    let slot = layout.rect(index)
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(0.12))
                        .strokeBorder(Color.accentColor.opacity(0.8), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
                        .frame(width: slot.width, height: slot.height)
                        .offset(x: slot.minX, y: slot.minY)
                }
                ForEach(order.keys, id: \.self) { key in
                    let active = dragging == key
                    let index = (active ? source : preview.keys.firstIndex(of: key)) ?? 0
                    let rect = layout.rect(index)
                    let travel = active ? drag?.translation ?? .zero : .zero
                    FloatingShape(key: key, index: index, lifted: active)
                        .frame(width: rect.width, height: rect.height)
                        .opacity(active && target == nil ? 0.5 : 1)
                        // One position keeps the drop animation local to the
                        // pointer, even if it crossed several rows.
                        .offset(x: rect.minX + travel.width, y: rect.minY + travel.height)
                        .studioAnimation(StudioMotion.slide, value: index)
                        .zIndex(active ? 1 : 0)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Balloon.choiceLabel(key))
                        .accessibilityValue("第 \(index + 1) 项，共 \(order.keys.count) 项")
                        .accessibilityHint("向上调整可前移，向下调整可后移")
                        .accessibilityAdjustableAction { direction in
                            order = order.moving(key, to: index + (direction == .increment ? -1 : 1))
                        }
                        .accessibilityAction(named: "移至最前") { order = order.moving(key, to: 0) }
                        .accessibilityAction(named: "移至最后") { order = order.moving(key, to: order.keys.count - 1) }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .pointerStyle(source == nil ? .grabIdle : .grabActive)
            .highPriorityGesture(
                DragGesture(minimumDistance: 3)
                    .updating($drag) { value, state, transaction in
                        transaction.animation = nil
                        state = value
                    }
                    .onEnded { value in
                        guard let start = layout.slot(at: value.startLocation, dropping: false),
                            let end = layout.slot(at: value.location, dropping: true), start != end
                        else { return }
                        let result = order.moving(order.keys[start], to: end)
                        withAnimation(reduced ? nil : StudioMotion.change) { order = result }
                    }
            )
        }.frame(height: BubbleGridLayout.height(for: order.keys.count))
    }
}

private struct FloatingShape: View {
    let key: String
    let index: Int
    let lifted: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.studioReduceMotion) private var reduced
    @State private var hovering = false

    var body: some View {
        let active = hovering || lifted
        let tint = Color.accentColor
        let tile = BubbleShapeTile(key: key, hasHandle: true)
            .background(scheme == .dark ? Color(white: 0.235) : .white, in: RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .topLeading) {
                Canvas { context, _ in
                    for i in 0..<6 {
                        let dot = CGRect(x: (i % 2) * 3, y: (i / 2) * 3, width: 2, height: 2)
                        context.fill(Path(ellipseIn: dot), with: .foreground)
                    }
                }
                .frame(width: 5, height: 8)
                .foregroundStyle(index < BubbleShapeOrder.collapsedCount ? tint : .secondary)
                .padding(.leading, 4).padding(.top, 6)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(active ? tint : Color.primary.opacity(0.14), lineWidth: active ? 1.5 : 0.75)
            }
            .shadow(
                color: .black.opacity(scheme == .dark ? 0.34 : 0.14),
                radius: lifted ? 7 : 2, y: lifted ? 5 : 2
            )
            .scaleEffect(reduced ? 1 : (lifted ? 1.07 : (hovering ? 1.025 : 1)))
            .offset(y: reduced ? 0 : (lifted ? -3 : (hovering ? -1 : 0)))
            .studioAnimation(StudioMotion.change, value: active)
            .onHover { hovering = $0 }
        if reduced {
            tile
        } else {
            tile.phaseAnimator([false, true]) { content, phase in
                let sign: CGFloat = index.isMultiple(of: 2) == phase ? 1 : -1
                content.offset(y: active ? 0 : sign * 0.8)
            } animation: { _ in
                .easeInOut(duration: 0.68 + Double(index % 3) * 0.06)
            }
        }
    }
}
