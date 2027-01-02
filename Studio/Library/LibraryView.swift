import AppKit
import SwiftUI
import UniformTypeIdentifiers

// A small value snapshot keeps the mounted project library independent of
// the editor's per-frame observable state. Arrays are shared until updated.
struct LibraryCatalog: Equatable {
    let projects: [Project]
    let folders: [Folder]
    let filter: ProjectFilter
    let order: ProjectOrder
    let search, status: String
    let legacyCount: Int
    let opening: String?

    @MainActor init(_ studio: Studio) {
        #if DEBUG
            _ = BodyProbe.hit("catalog")
        #endif
        projects = studio.projects
        folders = studio.folders
        filter = studio.filter
        order = studio.order
        search = studio.search
        status = studio.editing ? "" : studio.status
        legacyCount = studio.legacyCount
        if case .opening(let id) = studio.navigation { opening = id } else { opening = nil }
    }
}

/// Create the snapshot here so unrelated sheet and toolbar changes in StudioRoot
/// do not even enumerate the inputs of a hidden library.
struct LibraryHost: View {
    let studio: Studio
    var body: some View {
        LibraryView(studio: studio, catalog: LibraryCatalog(studio)).equatable()
    }
}

struct LibraryView: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.studio === rhs.studio && lhs.catalog == rhs.catalog
    }

    let studio: Studio
    let catalog: LibraryCatalog
    @Environment(\.guideStep) private var guide
    @State private var drop = false
    @AppStorage("dismiss-legacy") private var dismissLegacy = false
    @AppStorage("library-sidebar-visible") private var showSidebar = true
    @AppStorage("library-sidebar-width") private var sidebarWidth = 210.0
    @GestureState private var resize: CGFloat = 0
    @State private var projectDrag = ProjectDrag()
    private var width: CGFloat { (sidebarWidth + resize).bounded(188, 300) }

    var body: some View {
        #if DEBUG
            let _ = { if BodyProbe.hit("library") { Self._printChanges() } }()
        #endif
        HStack(spacing: 0) {
            if showSidebar || guide != nil {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 43, height: 43)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("漫格").font(.title2.bold())
                            Text("漫画气泡编辑器").foregroundStyle(.secondary).font(.caption)
                        }
                        Spacer()
                    }.padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 20)
                    FolderSidebar(studio: studio, catalog: catalog, drag: projectDrag)
                    HStack {
                        Label("本机存储", systemImage: "internaldrive").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            Button("打开工程文件…") { studio.pick(projectOnly: true) }
                            Button("导入旧版项目库…", action: studio.migrate)
                            Button("查看本地存储位置") { NSWorkspace.shared.open(studio.library.root) }
                            Divider()
                            Button("设置…") { studio.showSettings() }
                            AppearanceMenu()
                            Button("快捷键") { studio.sheet = .help }
                            Button("关于漫格") { studio.sheet = .about }
                        } label: {
                            Image(systemName: "gearshape")
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().studioHover()
                    }.padding(20)
                }
                .frame(width: width)
                .background(.bar)
                .guideTarget(.folders)
                .transition(.opacity.combined(with: .move(edge: .leading)))
                Divider()
                    .overlay {
                        Color.clear.frame(width: 8).contentShape(Rectangle())
                            .pointerStyle(.columnResize)
                            .gesture(
                                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .updating($resize) { value, delta, _ in delta = value.translation.width }
                                    .onEnded { sidebarWidth = (sidebarWidth + $0.translation.width).bounded(188, 300) }
                            )
                            .accessibilityElement()
                            .accessibilityLabel("边栏宽度").accessibilityValue(String(Int(width)))
                            .accessibilityAdjustableAction { direction in
                                sidebarWidth = (width + (direction == .increment ? 10 : -10)).bounded(188, 300)
                            }
                    }.zIndex(1)
            }
            let matches = studio.filtered
            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    if let interrupted = studio.interruptedProject {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.counterclockwise.circle").font(.title2).foregroundStyle(.tint)
                            Text("上次意外退出，是否继续编辑《\(interrupted.name)》？").lineLimit(2)
                            Spacer()
                            Button("继续编辑", action: studio.resumeInterruptedProject)
                            Button(action: studio.dismissSession) { Image(systemName: "xmark") }
                                .buttonStyle(.borderless).help("忽略本次恢复提示")
                                .accessibilityLabel("忽略本次恢复提示")
                        }
                        .padding(14).background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if catalog.search.isEmpty || guide != nil {
                        Text("开始创作").font(.title2.bold())
                        HStack(spacing: 16) {
                            StarterCard(
                                kind: 0, title: "图片与视频", detail: "可多选 · 每张图独立一页", icon: "photo.on.rectangle.angled"
                            ) {
                                studio.pick()
                            }
                            StarterCard(kind: 1, title: "竖屏漫画", detail: "1080 × 1920", icon: "rectangle.split.1x2") {
                                studio.newProject("manga")
                            }
                            StarterCard(kind: 2, title: "照片拼图", detail: "2 至 9 张照片", icon: "square.grid.2x2") {
                                studio.newProject("collage")
                            }
                        }
                        .guideTarget(.starters)
                        .padding(.bottom, 8)
                        if !dismissLegacy && catalog.legacyCount > 0 {
                            HStack(spacing: 12) {
                                Image(systemName: "shippingbox").font(.title2).foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("发现 \(catalog.legacyCount) 个旧版项目").font(.headline)
                                    Text("将素材和版本历史复制到漫格，原项目保持不变。").font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("导入旧项目") { studio.migrate(from: Library.legacyRoot) }
                                Button {
                                    dismissLegacy = true
                                } label: {
                                    Image(systemName: "xmark")
                                }
                                .studioButtons(.borderless).foregroundStyle(.secondary).help("稍后可从左下角设置导入")
                            }.padding(15).background(
                                Color.accentColor.opacity(0.085), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    HStack(spacing: 9) {
                        Text(catalog.search.isEmpty ? studio.title : "搜索结果").font(.title2.bold())
                            .lineLimit(1).truncationMode(.middle).help(studio.title)
                            .contentTransition(.opacity).studioAnimation(value: catalog.filter)
                        Text("\(matches.count)").foregroundStyle(.secondary).font(.body.monospacedDigit())
                            .contentTransition(.numericText()).studioAnimation(value: matches.count)
                        Spacer()
                        Menu {
                            Picker("排序", selection: Binding(get: { catalog.order }, set: { studio.order = $0 })) {
                                ForEach(ProjectOrder.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
                            }.pickerStyle(.inline)
                        } label: {
                            Label(catalog.order.rawValue, systemImage: "arrow.up.arrow.down")
                        }.fixedSize().menuStyle(.borderlessButton).foregroundStyle(.secondary).studioHover()
                    }
                    if matches.isEmpty {
                        VStack(spacing: 12) {
                            Image(
                                systemName: catalog.search.isEmpty
                                    ? "square.and.arrow.down.on.square" : "magnifyingglass"
                            )
                            .font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
                            Text(catalog.search.isEmpty ? "拖入图片、视频或 .sbe 工程" : "没有匹配的项目").font(.headline)
                            if catalog.search.isEmpty {
                                Text("多张图片会放进同一项目，按页独立编辑").foregroundStyle(.secondary)
                                Button("导入工程…") { studio.pick(projectOnly: true) }.padding(.top, 4)
                            } else {
                                Button("清除搜索") { studio.search = "" }
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 200)
                        .background(.quaternary.opacity(0.36), in: RoundedRectangle(cornerRadius: 16))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16).strokeBorder(
                                .secondary.opacity(0.26), style: StrokeStyle(lineWidth: 1, dash: [5, 5])))
                    } else {
                        ProjectGrid(studio: studio, items: matches, drag: projectDrag, opening: catalog.opening)
                        .studioAnimation(StudioMotion.slide, value: catalog.order)
                        .studioReveal(on: catalog.filter, y: 7)
                    }
                }.padding(.horizontal, 34).padding(.top, 27).padding(.bottom, 42)
                    .studioAnimation(StudioMotion.change, value: dismissLegacy)
                    .studioAnimation(StudioMotion.change, value: catalog.search.isEmpty)
                    .studioAnimation(value: matches.isEmpty)
                    .studioButtons(.automatic)
            }
            .id(guide != nil)
            .overlay(alignment: .bottom) {
                if !catalog.status.isEmpty {
                    Label(catalog.status, systemImage: "checkmark.circle.fill")
                        .font(.callout).lineLimit(2).truncationMode(.middle)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(18).allowsHitTesting(false)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .opacity.combined(with: .scale(scale: 0.96))))
                        .task(id: catalog.status) {
                            try? await Task.sleep(for: .seconds(3))
                            if !Task.isCancelled && !studio.editing { studio.status = "" }
                        }
                }
            }
            .studioAnimation(StudioMotion.tactile, value: catalog.status.isEmpty)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .studioAnimation(StudioMotion.change, value: showSidebar)
        .overlay(alignment: .topLeading) { ProjectDragLabel(drag: projectDrag) }
        .overlay {
            if drop {
                RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, lineWidth: 3).padding(8)
                    .allowsHitTesting(false)
            }
        }
        .studioAnimation(value: drop)
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            studio.load(urls)
            return true
        } isTargeted: {
            drop = $0
        }
    }
}

struct StarterCard: View {
    let kind: Int, title: String, detail: String, icon: String
    let action: () -> Void
    @State private var hover = false
    @Environment(\.studioReduceMotion) private var reduced
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                SampleArt(kind: kind, lift: hover && !reduced ? 1 : 0)
                    .frame(height: 126).clipped()
                    .studioAnimation(StudioMotion.smooth, value: hover)
                HStack(spacing: 10) {
                    Image(systemName: icon).font(.title3).foregroundStyle(.secondary).frame(width: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.headline)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: kind == 0 ? "arrow.up.forward" : "plus").foregroundStyle(.secondary)
                }.padding(.horizontal, 16).frame(height: 66)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .overlay(
                RoundedRectangle(cornerRadius: 15).strokeBorder(
                    hover ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: hover ? 2 : 1)
            )
            .shadow(color: .black.opacity(hover ? 0.12 : 0.05), radius: hover ? 9 : 4, y: 3)
        }.buttonStyle(PressStyle(scale: 0.975, hover: .none))
            .offset(y: hover && !reduced ? -2 : 0)
            .onHover { hover = $0 }
            .studioAnimation(value: hover)
    }
}

// Resolution-independent illustrations of the three starting points.
struct SampleArt: View, Animatable {
    let kind: Int
    nonisolated var lift: CGFloat
    nonisolated var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }
    var body: some View {
        Canvas { c, s in
            let w = s.width
            let h = s.height
            let palettes = [
                ["#cde5ff", "#ffe4a5", "#87b8ea", "#426dd2", "#142d72"],
                ["#ffd6b0", "#fff7cf", "#ff9960", "#ed5539", "#7a2942"],
                ["#c6ecdf", "#fff3bf", "#64c5ba", "#288882", "#104b54"],
            ]
            func color(_ i: Int) -> Color { Color(nsColor: NSColor(argb: palettes[kind][i])) }
            let bounds = CGRect(origin: .zero, size: s)
            c.fill(Path(bounds), with: .color(color(0)))
            func landscape(_ box: CGRect, _ phase: CGFloat, _ invert: Bool = false) {
                var g = c
                g.clip(to: Path(box))
                g.fill(Path(box), with: .color(invert ? color(2) : color(0)))
                let r = min(box.width, box.height) * 0.42
                let sun = CGRect(
                    center: CGPoint(x: box.minX + box.width * phase, y: box.minY + box.height * 0.4),
                    size: CGSize(width: r, height: r))
                g.fill(Path(ellipseIn: sun), with: .color(color(1)))
                for i in 0..<3 {
                    var path = Path()
                    path.move(to: CGPoint(x: box.minX, y: box.maxY))
                    for j in 0...80 {
                        let t = CGFloat(j) / 80
                        let v =
                            0.52 + CGFloat(i) * 0.18 + sin(t * 6 + phase * 8 + CGFloat(i) * 2.5) * 0.14 + cos(
                                t * 11 + CGFloat(i)) * 0.045
                        path.addLine(to: .init(x: box.minX + t * box.width, y: box.minY + v * box.height))
                    }
                    path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                    path.closeSubpath()
                    g.fill(path, with: .color(color(2 + i)))
                }
            }
            switch kind {
            case 0:
                landscape(bounds, 0.74)
                var b = Balloon()
                b.rect = CGRect(center: CGPoint(x: w * 0.32, y: h * 0.38), size: CGSize(width: 85, height: 49))
                b.tail_width = 17
                b.tips = [CGPoint(x: w * 0.32 + 31, y: h * 0.38 + 36)]
                c.translateBy(x: b.rect.midX, y: b.rect.midY - 2.5 * lift)
                c.scaleBy(x: 1 + 0.03 * lift, y: 1 + 0.03 * lift)
                c.translateBy(x: -b.rect.midX, y: -b.rect.midY)
                let p = Path(BalloonPaths.shared.outline(b))
                c.fill(p, with: .color(.white))
                c.stroke(p, with: .color(color(4)), lineWidth: 2)
                for dx: CGFloat in [-12, 0, 12] {
                    c.fill(
                        Path(
                            ellipseIn: CGRect(
                                center: CGPoint(x: b.rect.midX + dx, y: b.rect.midY), size: .init(width: 5, height: 5))),
                        with: .color(color(4)))
                }
            case 1:
                let x = w * 0.49
                landscape(CGRect(x: 0, y: 0, width: x + 30, height: h), 0.38)
                let clip = Path { p in
                    p.move(to: .init(x: x + 25, y: 0))
                    p.addLine(to: .init(x: w, y: 0))
                    p.addLine(to: .init(x: w, y: h))
                    p.addLine(to: .init(x: x - 23, y: h))
                    p.closeSubpath()
                }
                let before = c
                c.clip(to: clip)
                landscape(CGRect(x: x - 25, y: 0, width: w - x + 25, height: h), 0.62, true)
                c = before
                let line = Path { p in
                    p.move(to: .init(x: x + 25, y: 0))
                    p.addLine(to: .init(x: x - 23, y: h))
                }
                c.stroke(line, with: .color(color(4)), lineWidth: 8)
                c.stroke(line, with: .color(.white), lineWidth: 4)
                c.translateBy(x: x + 3, y: h / 2)
                c.rotate(by: .degrees(3 * lift))
                c.scaleBy(x: 1 + 0.05 * lift, y: 1 + 0.05 * lift)
                c.translateBy(x: -x - 3, y: -h / 2)
                let p = Path(
                    BalloonPaths.shared.body(
                        "explode", CGRect(center: .init(x: x + 3, y: h / 2), size: .init(width: 71, height: 68))))
                c.fill(p, with: .color(.white))
                c.stroke(p, with: .color(color(4)), lineWidth: 1.8)
                c.draw(
                    Text("!").font(.system(size: 25, weight: .black, design: .rounded)).italic().foregroundColor(
                        color(4)), at: CGPoint(x: x + 3, y: h / 2))
            default:
                for (index, r) in [
                    CGRect(x: -10, y: -8, width: w * 0.57 + 8, height: h + 16),
                    CGRect(x: w * 0.57 + 3, y: -10, width: w * 0.43 + 6, height: h * 0.51 + 8),
                    CGRect(x: w * 0.57 + 3, y: h * 0.51 + 3, width: w * 0.43 + 6, height: h * 0.49 + 6),
                ].enumerated() {
                    let before = c
                    c.translateBy(x: 0, y: (index == 0 ? -1.5 : 1.5) * lift)
                    c.clip(to: Path(roundedRect: r, cornerRadius: 10))
                    landscape(r, [0.5, 0.66, 0.34][index], index == 2)
                    c = before
                }
            }
        }
    }
}

struct Thumb: View {
    let library: Library, version: Int64, modified: Date
    @State private var loaded: (Int64, Date, CGImage?)?
    var body: some View {
        ZStack {
            Color.primary.opacity(0.045)
            if let loaded, loaded.0 == version, loaded.1 == modified, let image = loaded.2 {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .overlay { Rectangle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
                    .contentTransition(.opacity)
            } else {
                Image(systemName: "photo").font(.title).foregroundStyle(.tertiary)
            }
        }
        .task(id: "\(version)-\(modified.timeIntervalSince1970)") {
            if let hit = library.cachedThumbnail(version, modified: modified) {
                loaded = (version, modified, hit)
                return
            }
            let read = Task.detached(priority: .utility) { [library, version, modified] in
                library.decodedThumbnail(version, modified: modified)
            }
            let decoded = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            if !Task.isCancelled { loaded = (version, modified, decoded) }
        }
    }
}

// Keep the native menu and gesture lifetime independent of cover changes.
// A recycled slot resolves the current project when the user acts.
@MainActor @Observable private final class ProjectSlot {
    var item: Project
    var folder: Int64?
    init(_ item: Project) { self.item = item; folder = item.folder }
}

/// Retain just the visible rows and a small buffer. Reordering or deleting
/// keeps the native menu and gesture state for each surviving project.
private struct ProjectGrid: View {
    let studio: Studio
    let items: [Project]
    let drag: ProjectDrag
    let opening: String?
    private struct Window: Equatable {
        var width: CGFloat = 0
        var columns = 1
        var first = 0
        var rows = 0
        var stride: CGFloat { (width / 1.5).rounded() + 43 + 24 }
        func height(_ count: Int) -> CGFloat {
            max(1, CGFloat((count + columns - 1) / columns) * stride - 24)
        }
        init() {}
        init(_ proxy: GeometryProxy) {
            let w = proxy.size.width
            columns = max(1, Int((w + 20) / 236))
            width = min(345, max(1, (w + 20) / CGFloat(columns) - 20))
            let viewport = proxy.bounds(of: .scrollView) ?? CGRect(x: 0, y: 0, width: w, height: 850)
            // Recycle individual offscreen cards over the course of a row.
            // Keep one full row above the viewport for quick direction changes.
            first = Int(floor(max(0, viewport.minY / stride - 1) * CGFloat(columns)))
            rows = max(1, Int(ceil(viewport.height / stride)) + 3)
        }
    }
    private struct Cell: Identifiable {
        let id: Int
        let index: Int
        let slot: ProjectSlot
    }
    @State private var visible = Window()
    @State private var cells = [Cell]()

    private func update(_ window: Window, _ projects: [Project]) {
        let count = min(projects.count, window.rows * window.columns)
        let start = min(projects.count - count, window.first)
        let end = start + count
        let slots = Dictionary(uniqueKeysWithValues: cells.map { ($0.id, $0.slot) })
        var previous = Dictionary(uniqueKeysWithValues: cells.map { ($0.slot.item.id, $0.id) })
        let desired = Set(projects[start..<end].map(\.id))
        previous = previous.filter { desired.contains($0.key) }
        let reserved = Set(previous.values)
        var free = 0
        var next = [Cell]()
        for i in start..<end {
            let id: Int
            if let slot = previous[projects[i].id] { id = slot }
            else {
                while reserved.contains(free) { free += 1 }
                id = free
                free += 1
            }
            let slot = slots[id] ?? ProjectSlot(projects[i])
            if slot.item != projects[i] {
                slot.item = projects[i]
                slot.folder = projects[i].folder
            }
            next.append(Cell(id: id, index: i, slot: slot))
        }
        visible = window
        cells = next.sorted { $0.id < $1.id }
    }
    var body: some View {
        Color.clear.frame(height: visible.height(items.count))
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    Color.clear
                    ForEach(cells) { cell in
                        ProjectCard(studio: studio, slot: cell.slot, drag: drag, folders: studio.folders,
                                    opening: opening == cell.slot.item.id)
                            .equatable()
                            .frame(width: visible.width, height: visible.stride - 24)
                            .offset(x: CGFloat(cell.index % visible.columns) * (visible.width + 20),
                                    y: CGFloat(cell.index / visible.columns) * visible.stride)
                    }
                }
            }
            .onGeometryChange(for: Window.self) { Window($0) } action: { update($0, items) }
            .onChange(of: items) { _, next in update(visible, next) }
    }
}

private struct ProjectCard: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.studio === rhs.studio && lhs.slot === rhs.slot && lhs.opening == rhs.opening
            && lhs.drag === rhs.drag && lhs.folders == rhs.folders
    }
    let studio: Studio
    let slot: ProjectSlot
    var item: Project { slot.item }
    let drag: ProjectDrag
    let folders: [Folder]
    let opening: Bool
    @Environment(\.studioReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusState private var focus: Target?
    private enum Target { case cover, menu }
    @State private var trackingMenu: NSMenu?
    @GestureState private var dragging = false
    @State private var hover = false
    var body: some View {
        let active = hover || focus != nil || trackingMenu != nil
        Button {
            studio.open(item)
        } label: {
            ProjectFace(studio: studio, slot: slot, highlighted: active || opening)
        }
        .buttonStyle(PressStyle(scale: 0.98, hover: .none))
        .focused($focus, equals: .cover)
        .opacity(dragging ? 0.6 : 1)
        .scaleEffect(opening && !reduced ? 0.98 : 1)
        .studioAnimation(StudioMotion.highlight, value: opening)
        .highPriorityGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { drag.update(drag.item ?? item, at: $0.location) }
                .onEnded { drag.finish(drag.item ?? item, at: $0.location, studio: studio) }
        )
        .onChange(of: dragging) { _, active in
            if !active && drag.item?.id == item.id { drag.cancel() }
        }
        .onDisappear {
            trackingMenu = nil
            hover = false
            if drag.item?.id == item.id { drag.cancel() }
        }
        .help("单击打开，拖到左侧文件夹或「未分类」可移动项目")
        .overlay(alignment: .bottomTrailing) {
            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .focused($focus, equals: .menu)
            .studioHover()
            .padding(.trailing, 3).padding(.bottom, 7)
            .opacity(active || voiceOver ? 1 : 0)
            .accessibilityHidden(false)
            .accessibilityLabel("项目操作")
        }
        // Track just the pointed/focused card. Keep it highlighted while
        // AppKit owns the pointer, including during submenu tracking.
        .background {
            if active {
                Color.clear
                    .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
                        if trackingMenu == nil && (hover || focus == .menu) { trackingMenu = note.object as? NSMenu }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { note in
                        if note.object as? NSMenu === trackingMenu { trackingMenu = nil }
                    }
                    .allowsHitTesting(false)
            }
        }
        .offset(y: hover && !reduced && !dragging ? -2 : 0)
        .onHover { hover = $0 }
        .studioAnimation(StudioMotion.micro, value: active)
        .studioAnimation(StudioMotion.micro, value: hover)
        .contextMenu { actions }
    }
    @ViewBuilder var actions: some View {
        Button("打开") { studio.open(item) }
        Button("重命名…") {
            let item = slot.item
            if let name = studio.prompt("重命名项目", initial: item.name) {
                studio.perform { [id = item.id] in try $0.rename(id, name) }
            }
        }
        Button("制作副本…") {
            let item = slot.item
            if let name = studio.prompt("复制项目", initial: item.name + " 副本") {
                studio.perform { [item] in _ = try $0.duplicate(item, name: name) }
            }
        }
        Menu("移动到") {
            Button("未分类") { studio.moveProject(item, to: nil) }.disabled(slot.folder == nil)
            ForEach(folders) { folder in
                Button(folder.path) { studio.moveProject(item, to: folder.id) }.disabled(slot.folder == folder.id)
            }
        }
        Divider()
        Button("版本历史…") { studio.sheet = .history(item) }
        Menu("项目存储") {
            Button("查看用量与优化…") { studio.showSettings(.projects, storageTarget: item) }
            Toggle("保持活跃，跳过优化", isOn: Binding(
                get: { studio.storage.options.pinned.contains(item.id) },
                set: { keep in
                    if keep != studio.storage.options.pinned.contains(item.id) { studio.storage.togglePin(item.id) }
                }))
        }
        Button("导出工程文件…") { studio.exportProject(item) }
        Divider()
        Button("删除项目…", role: .destructive) {
            let item = slot.item
            if studio.confirm("删除“\(item.name)”？", "这会同时删除全部历史版本，无法撤销。") {
                studio.perform { [id = item.id] in try $0.delete(id) }
            }
        }
    }
}

private struct ProjectFace: View {
    let studio: Studio
    let slot: ProjectSlot
    let highlighted: Bool
    var body: some View {
        let item = slot.item
        #if DEBUG
            let _ = DebugTour.observeCard(item.id)
        #endif
        VStack(alignment: .leading, spacing: 10) {
            Thumb(library: studio.library, version: item.version, modified: item.modified)
                .aspectRatio(1.5, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12).strokeBorder(
                        highlighted ? Color.accentColor : .primary.opacity(0.08), lineWidth: highlighted ? 2 : 1)
                )
                .shadow(color: .black.opacity(highlighted ? 0.14 : 0.035), radius: highlighted ? 7 : 2, y: 3)
                .overlay(alignment: .topTrailing) {
                    if item.pageCount > 1 {
                        Label("\(item.pageCount) 页", systemImage: "square.stack")
                            .font(.caption.weight(.medium)).foregroundStyle(.white)
                            .padding(.horizontal, 9).padding(.vertical, 5).background(
                                .black.opacity(0.62), in: Capsule()
                            ).padding(8)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.headline).lineLimit(1)
                Text(item.modified, format: .dateTime.year().month().day().hour().minute()).font(.caption)
                    .foregroundStyle(.secondary)
            }.padding(.leading, 3).padding(.trailing, 32)
        }
        .contentShape(Rectangle())
        .accessibilityLabel(item.name)
    }
}

struct HistoryView: View {
    let studio: Studio
    let project: Project
    @State private var versions = [Revision]()
    @State private var selected: Int64?
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("版本历史").font(.title2.bold())
            Text(project.name).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                List(versions, selection: $selected) { v in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(
                            v.title + (v.id == project.version ? " · 当前" : "")
                                + (v.pageCount > 1 ? " · \(v.pageCount) 页" : "")
                        ).fontWeight(.medium)
                        Text(v.saved, format: .dateTime.month().day().hour().minute().second()).font(.caption)
                            .foregroundStyle(.secondary)
                    }.padding(.vertical, 4).tag(v.id)
                }.frame(width: 190).clipShape(RoundedRectangle(cornerRadius: 10))
                if let v = versions.first(where: { $0.id == selected }) {
                    Thumb(library: studio.library, version: v.id, modified: v.saved).clipShape(
                        RoundedRectangle(cornerRadius: 10))
                }
            }
            HStack {
                Text("将恢复整个项目的所有页面，并保留当前版本。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("恢复此版本") {
                    studio.sheet = nil
                    studio.open(project, version: selected)
                }.keyboardShortcut(.defaultAction).disabled(selected == nil || selected == project.version)
            }
        }.padding(24).frame(width: 680, height: 480)
            .task(id: project.id) {
                let lib = studio.library, id = project.id
                do {
                    let result = try await Task.detached(priority: .userInitiated) { try lib.history(id) }.value
                    guard !Task.isCancelled, studio.library === lib else { return }
                    versions = result
                    selected = result.first?.id
                } catch {
                    if !Task.isCancelled { studio.report(error) }
                }
            }
    }
}
