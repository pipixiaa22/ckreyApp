import SwiftUI

struct BubbleSettings: View {
    @ObservedObject var studio: Studio
    @Binding var shelf: BubbleShelf
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)

    private var selectedBubble: Balloon? {
        guard studio.canCopyStyle, let bubble = studio.current?.bubble, bubble.tailed else { return nil }
        return bubble
    }
    private var attributes: BubbleCreation {
        shelf.defaultSlot.map { BubbleCreation.from($0.look) } ?? shelf.creation ?? BubbleCreation()
    }
    private var supportsTail: Bool { shelf.defaultSlot?.look.tailed ?? true }

    private func change(_ edit: (inout BubbleCreation) -> Void) {
        var value = attributes
        edit(&value)
        shelf.setCreation(value)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                preview
                VStack(alignment: .leading, spacing: 7) {
                    Text("气泡形状").font(.headline)
                    LazyVGrid(columns: columns, spacing: 5) {
                        ForEach(studio.bubbleOrder.keys.filter(BubbleCreation.shapes.contains), id: \.self) { key in
                            option(Balloon.choiceLabel(key), selected: supportsTail && key == attributes.choice) {
                                change { $0.choose(key) }
                            } icon: {
                                ShapeGlyph(style: key)
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text("尾巴形状").font(.headline)
                    LazyVGrid(columns: columns, spacing: 5) {
                        ForEach(Balloon.tailShapes.indices, id: \.self) { i in
                            let key = Balloon.tailShapes[i]
                            option(Balloon.tailLabels[i], selected: supportsTail && attributes.tail == key) {
                                change { $0.tail = key }
                            } icon: {
                                TailGlyph(style: key)
                            }
                        }
                    }
                    HStack {
                        Picker(
                            "尾巴数量",
                            selection: Binding(
                                get: { attributes.count },
                                set: { count in change { $0.count = count } })
                        ) {
                            ForEach(1...3, id: \.self) { n in Text("\(n)").tag(n) }
                        }.pickerStyle(.segmented).frame(width: 205)
                        Spacer()
                        ChoiceRow(
                            label: "方向",
                            value: Binding(
                                get: { attributes.direction }, set: { direction in change { $0.direction = direction } }
                            ),
                            keys: Balloon.directions, labels: Balloon.directionLabels
                        )
                        .frame(width: 177)
                    }.padding(.top, 5).disabled(attributes.tail == "none")
                }.disabled(!supportsTail)
            }.padding(.horizontal, 2).padding(.bottom, 4)
        }
    }

    private var preview: some View {
        HStack(spacing: 15) {
            DefaultBubblePreview(shelf: shelf)
                .frame(width: 156, height: 94)
                .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
                .clipShape(RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 9) {
                Text(shelf.defaultSummary).font(.title3.weight(.semibold)).lineLimit(1)
                Text(
                    shelf.defaultSlot == nil
                        ? "用于新建气泡，已画好的气泡保持原样。"
                        : "沿用整套常用样式。下方调整会改用自定形状与尾巴。"
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 9) {
                    Button("不规则＋弧形") { shelf.setCreation(.irregular) }
                    if let selectedBubble {
                        Button("取当前形状和尾巴") { shelf.setCreation(.from(selectedBubble)) }
                    }
                }.controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    private func option<Icon: View>(
        _ title: String, selected: Bool, action: @escaping () -> Void, @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                icon().frame(height: 28)
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity).frame(height: 46)
            .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.83))
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045))
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.96, hover: .tile(8)))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .studioAnimation(value: selected)
    }
}

private struct TailGlyph: View {
    let style: String
    var body: some View {
        Canvas { context, size in
            var sample = Balloon()
            sample.style = "rect"
            sample.rect = CGRect(x: size.width / 2 - 19, y: -24, width: 38, height: 31)
            sample.tips = [CGPoint(x: size.width / 2 + 6, y: size.height - 2)]
            sample.tail_width = 12
            sample.setTailShape(style)
            context.stroke(
                Path(BalloonPaths.shared.outline(sample)), with: .foreground,
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }.clipped()
    }
}

/// Use the actual shape, typography and tail renderer, but never display
/// text or artwork from the user's project in the settings preview.
private struct DefaultBubblePreview: View {
    let shelf: BubbleShelf
    var body: some View {
        Canvas { context, size in
            var art = Artwork()
            art.rect = CGRect(x: 0, y: 0, width: 1080, height: 1080)
            var b = shelf.makeBubble(in: art.rect)
            b.ink_seed = 1.8
            for i in 0..<max(1, b.lobeCount) {
                b.setText(b.lobeCount > 0 ? ["你好", "你好", "呀"][i] : "你好呀！", lobe: i)
            }
            let bounds = BalloonPaths.shared.outline(b).boundingBoxOfPath.union(b.rect).padded(b.border_width + 2)
            let scale = min((size.width - 18) / bounds.width, (size.height - 16) / bounds.height)
            let item = Element(.bubble(b))
            let renderer = Renderer(doc: art, sources: ResourceSet(), scale: scale)
            context.withCGContext { c in
                c.translateBy(x: size.width / 2, y: size.height / 2)
                c.scaleBy(x: scale, y: scale)
                c.translateBy(x: -bounds.midX, y: -bounds.midY)
                c.setLineJoin(.round)
                renderer.drawLayer(item, 0, c)
            }
        }
        .accessibilityLabel("新建气泡预览，" + shelf.defaultSummary)
    }
}
