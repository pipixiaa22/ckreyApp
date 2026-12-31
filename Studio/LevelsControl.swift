import SwiftUI

struct LevelsControl: View {
    @ObservedObject var studio: Studio
    @ObservedObject var changes: AdjustmentReadout
    let image: CGImage?
    let ref: AssetRef
    let committed: Adjustments
    private var recipe: Adjustments { changes.displayed ?? committed }
    @State private var source: PhotoHistogram?
    @State private var preview: PhotoHistogram?
    @State private var tracking: Tracking?
    @GestureState private var dragging = false
    @State private var hovering: InputLevels.Handle?
    private struct HistogramKey: Equatable {
        let image: ObjectIdentifier?
        let recipe: Adjustments
    }
    private struct Tracking {
        let handle: InputLevels.Handle
        let initial: InputLevels
        let offset: CGFloat
        let page: UUID
        let selection: Selection
    }

    private var active: InputLevels.Handle? { tracking?.handle ?? hovering }

    var body: some View {
        let automatic = source?.automatic
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width - 16)
                let chartHeight = geometry.size.height - 24
                let levels = recipe.levels
                ZStack(alignment: .topLeading) {
                    HistogramView(values: (preview ?? source)?.rgb ?? [])
                        .frame(width: width, height: chartHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.2)))
                        .offset(x: 8)
                        .accessibilityLabel("红绿蓝通道直方图")
                    if let active {
                        let x = width * CGFloat(levels[active]) / 255
                        Rectangle().fill(Color.accentColor).frame(width: 1, height: chartHeight).offset(x: 8 + x)
                        Text("\(active.rawValue) \(levels[active])").font(.caption.monospacedDigit().bold()).foregroundStyle(.white)
                            .frame(width: 76, height: 19)
                            .background(.black.opacity(0.75), in: Capsule())
                            .offset(x: (x - 30).bounded(12, width - 72), y: 5)
                    }
                    ForEach(InputLevels.Handle.allCases, id: \.self) { handle in
                        let x = width * CGFloat(levels[handle]) / 255
                        LevelThumb(handle: handle, active: handle == active)
                            .frame(width: 16, height: 20).offset(x: x, y: chartHeight)
                            .accessibilityElement()
                            .accessibilityLabel(handle.rawValue)
                            .accessibilityValue(String(levels[handle]))
                            .accessibilityAdjustableAction { direction in
                                let delta = direction == .increment ? 1 : -1
                                apply(levels.moving(handle, to: levels[handle] + delta))
                            }
                    }
                    Rectangle().fill(.clear)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                        .pointerStyle(.columnResize)
                        .onContinuousHover { phase in
                            if case .active(let point) = phase {
                                let next = nearest(point.x - 8, width)
                                if next != hovering { hovering = next }
                            } else { hovering = nil }
                        }
                        .gesture(drag(width))
                        .help("从左到右拖动黑场、中间调和白场，调整明暗范围")
                        .offset(y: chartHeight)
                }
            }
            .frame(height: 122)
            .onChange(of: dragging) { _, value in if !value { finish() } }
            .onDisappear { finish() }

            HStack(spacing: 6) {
                Button("自动色阶") {
                    if let automatic { apply(automatic) }
                }
                .disabled(automatic == nil)
                .help(source != nil && automatic == nil ? "图片的明暗范围过窄，可手动调整" : "根据原图的明暗分布设置色阶")
                Button {
                    apply(.init())
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }.help("还原色阶").disabled(recipe.levels == InputLevels())
                Spacer(minLength: 1)
                Button {
                    if studio.samplingWhite { studio.samplingWhite = false } else { studio.beginWhiteBalance() }
                } label: {
                    Label(studio.samplingWhite ? "取消取样" : "白平衡", systemImage: "eyedropper")
                        .foregroundStyle(studio.samplingWhite ? Color.accentColor : .primary)
                }
                .help("在当前图片上选取应为中性灰或白色的位置，校正色温与色调")
                .accessibilityLabel(studio.samplingWhite ? "取消取样" : "白平衡吸管")
                .accessibilityAddTraits(studio.samplingWhite ? .isSelected : [])
            }.studioButtons(.automatic).controlSize(.regular)
            if studio.samplingWhite {
                Text("点选图中应为灰色或白色的位置，Esc 取消。")
                    .font(.caption).foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: image.map(ObjectIdentifier.init)) {
            guard let image else { source = nil; return }
            let data = await Task.detached(priority: .utility) {
                PhotoHistogram(Filters.shared.image(image, key: ref.asset, recipe: .init(), maxEdge: 320))
            }.value
            guard !Task.isCancelled else { return }
            source = data
        }
        .task(id: HistogramKey(image: image.map(ObjectIdentifier.init), recipe: recipe)) {
            guard let image, recipe != Adjustments() else { preview = nil; return }
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            let value = recipe
            let data = await Task.detached(priority: .utility) {
                PhotoHistogram(Filters.shared.image(image, key: nil, recipe: value, maxEdge: 320))
            }.value
            if !Task.isCancelled { preview = data }
        }
    }

    private func nearest(_ x: CGFloat, _ width: CGFloat) -> InputLevels.Handle {
        let point = x / width * 255
        return InputLevels.Handle.allCases.min {
            abs(CGFloat(recipe.levels[$0]) - point) < abs(CGFloat(recipe.levels[$1]) - point)
        } ?? .mid
    }

    private func drag(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, down, _ in down = true }
            .onChanged { event in
                if tracking == nil {
                    let start = event.startLocation.x - 8
                    let handle = nearest(start, width)
                    let difference = start - CGFloat(recipe.levels[handle]) * width / 255
                    tracking = Tracking(handle: handle, initial: recipe.levels, offset: abs(difference) < 9 ? difference : 0,
                        page: studio.currentPage.id, selection: studio.selection)
                    studio.beginGroup("调整色阶")
                }
                guard let tracking, tracking.page == studio.currentPage.id, tracking.selection == studio.selection else { return }
                let value = Int(((event.location.x - 8 - tracking.offset) * 255 / width).rounded())
                apply(tracking.initial.moving(tracking.handle, to: value))
            }
            .onEnded { _ in finish() }
    }

    private func finish() {
        guard let state = tracking else { return }
        tracking = nil
        if state.page == studio.currentPage.id && state.selection == studio.selection { studio.endGroup() }
    }

    private func apply(_ levels: InputLevels) {
        guard var settings = studio.adjusted, studio.currentPanel?.image ?? studio.current?.ref == ref else { return }
        settings.levels = levels
        studio.adjust(settings)
    }
}

private struct LevelThumb: View {
    let handle: InputLevels.Handle
    let active: Bool

    var body: some View {
        let fill: Color = handle == .black ? .black : (handle == .white ? .white : .gray)
        let thumb = Path { path in
            path.move(to: CGPoint(x: 8, y: 1))
            path.addLine(to: CGPoint(x: 14, y: 8))
            path.addLine(to: CGPoint(x: 14, y: 15))
            path.addLine(to: CGPoint(x: 2, y: 15))
            path.addLine(to: CGPoint(x: 2, y: 8))
            path.closeSubpath()
        }
        thumb.fill(fill)
            .overlay(thumb.stroke(active ? Color.accentColor : .primary.opacity(0.78),
                style: .init(lineWidth: active ? 2 : 1.2, lineJoin: .round)))
            .shadow(color: .black.opacity(0.2), radius: 0.6, y: 1)
            .studioAnimation(value: active)
    }
}

private struct HistogramView: View {
    let values: [[Int]]
    var body: some View {
        Canvas { ctx, size in
            let plot = Path(CGRect(origin: .zero, size: size))
            ctx.fill(plot, with: .linearGradient(
                Gradient(colors: [.white, Color(white: 0.88), Color(white: 0.97)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            guard let peak = values.compactMap({ $0.max() }).max(), peak > 0 else { return }
            for (channel, bins) in values.enumerated() {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (i, count) in bins.enumerated() {
                    let h = CGFloat(sqrt(Double(count) / Double(peak))) * (size.height - 2)
                    path.addLine(to: CGPoint(x: CGFloat(i) * size.width / 255, y: size.height - h))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                let color: Color = [Color.red, Color(red: 0.13, green: 0.7, blue: 0.27),
                    Color(red: 0.1, green: 0.24, blue: 0.82)][channel]
                ctx.fill(path, with: .color(color.opacity(0.62)))
                ctx.stroke(path, with: .color(color.opacity(0.82)), lineWidth: 0.7)
            }
        }
    }
}

enum PhotoScale {
    case exposure, contrast, highlights, shadows, saturation, temperature, tint, sepia, sharpness

    func icon(high: Bool) -> some View {
        let glyph: (String, Color)
        switch self {
        case .exposure: glyph = (high ? "sun.max.fill" : "sun.min", .secondary)
        case .contrast: glyph = (high ? "circle.lefthalf.filled" : "circle.fill", .primary)
        case .highlights: glyph = (high ? "sun.max.fill" : "sun.min.fill", high ? .yellow : .secondary)
        case .shadows: glyph = (high ? "circle" : "circle.inset.filled", .secondary)
        case .saturation: glyph = ("paintpalette.fill", high ? .purple : .gray)
        case .temperature: glyph = ("sun.max.fill", high ? .orange : .cyan)
        case .tint: glyph = ("circle.fill", high ? .pink : .green)
        case .sepia: glyph = ("square.fill", high ? .brown : .gray)
        case .sharpness: glyph = (high ? "square.split.2x1.fill" : "square.dotted", .secondary)
        }
        return Image(systemName: glyph.0).font(.system(size: 11)).foregroundStyle(glyph.1)
            .frame(width: 12).accessibilityHidden(true)
    }
}
