import SwiftUI

// Only the SwiftUI overlays subscribe to these values. Geometry comes from
// AppKit, including zoom/pan changes which don't publish a document revision.
@MainActor @Observable final class CanvasOverlays {
    static let bottom: CGFloat = 12
    static let height: CGFloat = 30
    static let clearance = bottom + height + 6
    static let buttonWidth: CGFloat = 26
    static let spacing: CGFloat = 3
    static let inset: CGFloat = 10

    static func paletteWidth(for item: Element) -> CGFloat {
        let count: CGFloat = item.kind == .bubble && !item.bubble.tailed ? 5 : 6
        return count * buttonWidth + (count - 1) * spacing + 2 * inset
    }

    struct Placement: Equatable {
        let page: UUID
        let id: UUID
        let frame: CGRect
    }
    var palette: Placement?
    var hideZoom = false

    static func frame(for box: CGRect, width: CGFloat, in bounds: CGRect, avoiding controls: [CGPoint]) -> CGRect? {
        let viewport = bounds.insetBy(dx: 8, dy: 8)
        let size = CGSize(width: width, height: height)
        guard viewport.width >= size.width, box.intersects(viewport) else { return nil }
        let x = (box.midX - size.width / 2).bounded(viewport.minX, viewport.maxX - size.width)
        let y = (box.midY - size.height / 2).bounded(viewport.minY, max(viewport.minY, viewport.maxY - size.height))
        let options = [
            CGPoint(x: x, y: box.minY - size.height - 14), CGPoint(x: x, y: box.maxY + 14),
            CGPoint(x: box.maxX + 14, y: y), CGPoint(x: box.minX - size.width - 14, y: y),
        ]
        for origin in options {
            let rect = CGRect(origin: origin, size: size)
            if viewport.contains(rect), !controls.contains(where: { rect.padded(13).contains($0) }) { return rect }
        }
        // No room at high zoom. The top menu and inspector stay available.
        return nil
    }
}

extension StudioCanvas {
    func refreshOverlays() {
        guard let overlays else { return }
        let hide = textLayer != nil || drag != nil || holdingSpace
        if overlays.hideZoom != hide { overlays.hideZoom = hide }
        var next: CanvasOverlays.Placement?
        defer { if overlays.palette != next { overlays.palette = next } }
        guard !hide, !viewportMoving, !studio.inGesture, studio.activeTextEditor == nil,
            studio.tool == .select, !studio.samplingWhite, studio.busy == nil, !studio.loadingPage,
            studio.resourceProblem == nil, let id = studio.primaryID, studio.canEditOne,
            let item = studio.current, item.pose.visible, item.kind != .lines
        else { return }
        var controls = [CGPoint]()
        if case .bubble(let bubble) = item.content, bubble.tailVisible {
            controls = bubble.tips.prefix(bubble.tail_count).map { screen($0.applying(item.pose.transform)) }
            if let curve = bubble.bezier(at: studio.activeTail) {
                controls += [curve.first, curve.second].map { screen($0.applying(item.pose.transform)) }
            }
        }
        if let page = studio.doc.page, page.split, showDivider {
            controls += [page.divider.left, page.divider.mid, page.divider.right].map { screen($0) }
        }
        let viewport = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - CanvasOverlays.clearance))
        if let frame = CanvasOverlays.frame(for: screen(item.bounds), width: CanvasOverlays.paletteWidth(for: item),
            in: viewport, avoiding: controls) {
            next = .init(page: studio.currentPage.id, id: id, frame: frame)
        }
    }
}

extension View {
    func canvasCapsule() -> some View {
        padding(.horizontal, CanvasOverlays.inset)
            .frame(height: CanvasOverlays.height)
            .background {
                Capsule().fill(.regularMaterial)
                    .strokeBorder(.primary.opacity(0.10), lineWidth: 0.75)
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
            }
    }
}

struct SelectionPalette: View {
    let studio: Studio
    let overlays: CanvasOverlays

    var body: some View {
        let placement = overlays.palette
        ZStack {
            if let placement, placement.page == studio.currentPage.id, placement.id == studio.primaryID,
                let item = studio.current {
                PaletteButtons(studio: studio, placement: placement, item: item)
                    .id(placement.id)
                    .position(placement.frame.center)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(placement != nil)
        .studioAnimation(.easeOut(duration: 0.1), value: placement?.id)
    }
}

private struct PaletteButtons: View {
    let studio: Studio
    let placement: CanvasOverlays.Placement
    let item: Element
    @State private var shapes = false

    // A popover or menu can outlive its selection.
    private func perform(_ edit: () -> Void) {
        guard studio.currentPage.id == placement.page, studio.primaryID == placement.id, studio.canEditOne,
            studio.busy == nil, !studio.inGesture, studio.canvas?.textLayer == nil else { return }
        studio.canvas?.focus()
        edit()
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).frame(width: CanvasOverlays.buttonWidth, height: 24).contentShape(Rectangle())
    }

    private func action(_ title: String, _ symbol: String, role: ButtonRole? = nil,
        _ edit: @escaping () -> Void) -> some View {
        Button(role: role) { perform(edit) } label: { icon(symbol) }
            .accessibilityLabel(title).help(title)
    }

    var body: some View {
        HStack(spacing: CanvasOverlays.spacing) {
            if case .bubble(let bubble) = item.content {
                Button { shapes.toggle() } label: { icon("bubble.left") }
                    .help("更改形状").accessibilityLabel("更改形状")
                    .popover(isPresented: $shapes) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                            ForEach(studio.bubbleOrder.keys, id: \.self) { key in
                                let active = key == bubble.choice
                                Button {
                                    shapes = false
                                    perform { studio.setStyle(key) }
                                } label: {
                                    BubbleShapeTile(key: key, selected: active)
                                        .background(active ? Color.accentColor.opacity(0.16) : .clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                                }.buttonStyle(PressStyle()).accessibilityLabel(Balloon.choiceLabel(key))
                                    .accessibilityAddTraits(active ? .isSelected : [])
                            }
                        }.frame(width: 266).padding(12)
                    }
                if bubble.tailed {
                    Menu {
                        ForEach(Balloon.tailShapes.indices, id: \.self) { i in
                            let shape = Balloon.tailShapes[i]
                            Button {
                                perform {
                                    studio.editBubble("更换尾巴") {
                                        $0.setTailShape(shape)
                                        if shape != "none" && $0.tail_count == 0 { $0.setTails(1) }
                                    }
                                }
                            } label: {
                                if shape == (bubble.tailVisible ? bubble.tail_shape : "none") {
                                    Label(Balloon.tailLabels[i], systemImage: "checkmark")
                                } else { Text(Balloon.tailLabels[i]) }
                            }
                        }
                    } label: { icon("point.topleft.down.to.point.bottomright.curvepath") }
                    .accessibilityLabel("尾巴").help("添加或更换尾巴")
                }
            } else {
                Menu {
                    ForEach(alignmentNames.indices, id: \.self) { i in
                        Button(alignmentNames[i]) { perform { studio.align(i) } }
                    }
                } label: { icon("align.horizontal.center") }
                .accessibilityLabel("对齐").help("对齐")
                action("水平翻转", "arrow.left.and.right.righttriangle.left.righttriangle.right") { studio.flip(true) }
            }
            action("复制图层", "plus.square.on.square") { studio.duplicate() }
            action("上移一层", "square.2.layers.3d.top.filled") { studio.raise(1) }
                .disabled(studio.doc.layers.last?.id == item.id)
            action("下移一层", "square.2.layers.3d.bottom.filled") { studio.raise(-1) }
                .disabled(studio.doc.layers.first?.id == item.id)
            action("删除图层", "trash", role: .destructive) { studio.deleteSelection() }
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(PressStyle(scale: 0.90, hover: .control))
        .font(.system(size: 13, weight: .medium))
        .canvasCapsule()
    }
}
