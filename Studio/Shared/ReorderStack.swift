import SwiftUI

// Layers and publication pages have uniform slots. Keep the reorder preview
// local to this stack and change the document once, on a valid drop.
struct ReorderStack<Row: View>: View {
    let ids: [UUID]
    let axis: Axis
    let length: CGFloat
    let spacing: CGFloat
    let scroll: ScrollViewProxy
    let move: (UUID, Int) -> Void
    @ViewBuilder let row: (Int) -> Row
    @GestureState private var drag: DragGesture.Value?
    @State private var size = CGSize.zero
    @Environment(\.studioReduceMotion) private var reduced

    private var pitch: CGFloat { length + spacing }
    private func position(_ p: CGPoint) -> CGFloat { axis == .horizontal ? p.x : p.y }
    private func index(_ p: CGPoint) -> Int {
        Int(floor((position(p) + spacing / 2) / pitch))
    }
    private func destination(_ value: DragGesture.Value) -> Int? {
        let destination = index(value.location)
        guard ids.indices.contains(destination),
            CGRect(origin: .zero, size: size).padded(8).contains(value.location) else { return nil }
        return destination
    }

    var body: some View {
        Group {
            if axis == .horizontal {
                LazyHStack(spacing: spacing) { entries }
            } else {
                LazyVStack(spacing: spacing) { entries }
            }
        }
        .studioAnimation(StudioMotion.change, value: ids)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 5)
                .updating($drag) { value, state, _ in state = value }
                .onEnded { value in
                    let start = index(value.startLocation)
                    guard ids.indices.contains(start), let end = destination(value), start != end else { return }
                    move(ids[start], end)
                },
            including: ids.count > 1 ? .all : .subviews
        )
        .onChange(of: drag != nil) { _, active in
            if active && !reduced { StudioMotion.haptic(.generic) }
        }
        .onChange(of: drag.flatMap(destination)) { previous, target in
            guard let target, ids.indices.contains(target) else { return }
            if previous != nil && !reduced { StudioMotion.haptic(.alignment) }
            scroll.scrollTo(ids[target])
        }
    }

    private var entries: some View {
        let from = drag.map { index($0.startLocation) }
        let to = drag.flatMap(destination)
        return ForEach(Array(ids.enumerated()), id: \.element) { i, id in
            let active = i == from
            let displacement = displacement(of: i, from: from, to: to)
            let travel = active ? (drag.map { position($0.location) - position($0.startLocation) } ?? 0) : 0
            row(i)
                .frame(width: axis == .horizontal ? length : nil, height: axis == .vertical ? length : nil)
                .background {
                    if active { RoundedRectangle(cornerRadius: 8).fill(.regularMaterial) }
                }
                .overlay {
                    if active { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 1.5) }
                }
                .opacity(active && to == nil ? 0.55 : 1)
                .scaleEffect(active && !reduced ? 1.03 : 1)
                .shadow(color: .black.opacity(active ? 0.18 : 0), radius: 10, y: 4)
                .studioAnimation(StudioMotion.tactile, value: active)
                .offset(x: axis == .horizontal ? displacement : 0, y: axis == .vertical ? displacement : 0)
                .studioAnimation(StudioMotion.smooth, value: displacement)
                .offset(x: axis == .horizontal ? travel : 0, y: axis == .vertical ? travel : 0)
                .studioAnimation(StudioMotion.smooth, value: active)
                .zIndex(active ? 1 : 0)
                .id(id)
        }
    }

    private func displacement(of i: Int, from: Int?, to: Int?) -> CGFloat {
        guard let from, let to else { return 0 }
        if from < i && i <= to { return -pitch }
        if to <= i && i < from { return pitch }
        return 0
    }
}
