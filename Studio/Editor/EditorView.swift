import AppKit
import SwiftUI

struct EditorView: View {
    let studio: Studio
    @Environment(\.guideStep) private var guide
    @AppStorage("compact-tools") var compact = true
    @State private var overlays = CanvasOverlays()
    @State private var arrival: UUID?
    @State private var pageOffset: CGFloat = 0

    private struct PagePosition: Equatable {
        let project: String?
        let page: UUID
        let index: Int
    }

    var body: some View {
        let hasVideo = !studio.doc.videos.isEmpty
        let position = PagePosition(project: studio.project?.id, page: studio.currentPage.id, index: studio.pageIndex)
        VStack(spacing: 0) {
            EditorNotices(studio: studio)
            if let film = studio.filmSession { FilmJobBar(work: film, delivery: film.delivery) }
            HStack(spacing: 0) {
                ToolRail(studio: studio, compact: guide == nil ? $compact : .constant(false))
                    // Reserve the final width once. Only the rail animates,
                    // avoiding a new canvas fit and bitmap on every frame.
                    .frame(width: compact && guide == nil ? 56 : 112, alignment: .leading)
                    .guideTarget(.tools)
                    .studioEntrance(x: -10, delay: 0.03)
                    .zIndex(1)
                Divider()
                VStack(spacing: 0) {
                    ContextBar(studio: studio)
                        .studioReveal(on: studio.selection, y: -3, from: 0.65)
                    Divider()
                    ZStack {
                        CanvasHost(studio: studio, overlays: overlays)
                            .guideTarget(.canvas)
                            .overlay { SelectionPalette(studio: studio, overlays: overlays) }
                            .studioReveal(on: arrival, x: pageOffset, from: 0.65)
                            .clipped()
                            .onChange(of: position) { old, new in
                                guard old.page != new.page else { return }
                                pageOffset = old.project == new.project && old.index != new.index
                                    ? (new.index > old.index ? 14 : -14) : 0
                                arrival = new.page
                            }
                            .overlay(alignment: .bottom) {
                                if !studio.doc.isEmpty { ZoomBar(studio: studio, overlays: overlays) }
                            }
                        if studio.loadingPage && studio.loadingPreview == nil {
                            ProgressView("正在读取第 \(studio.pageIndex + 1) 页…")
                                .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        } else if let reason = studio.resourceProblem {
                            ContentUnavailableView {
                                Label("无法加载原图", systemImage: "photo.badge.exclamationmark")
                            } description: {
                                Text(reason)
                            } actions: {
                                Button("重试") { studio.retryPageResources() }
                            }.background(.regularMaterial)
                        } else if studio.doc.isEmpty {
                            EmptyEditor(studio: studio)
                        }
                    }.studioEntrance(scale: 0.975)
                    if studio.publication.multi {
                        Divider()
                        PageStrip(studio: studio).guideTarget(.pages)
                    }
                }
                // Keep the canvas at its final size during the transition. Resizing
                // it on every animation frame would rebuild the bitmap cache.
                ZStack {
                    if studio.showInspector {
                        HStack(spacing: 0) {
                            Divider()
                            if studio.showDialogue {
                                DialoguePanel(studio: studio).frame(width: 305)
                            } else {
                                // Keep the inspector shell and controls mounted. Editors
                                // and image-dependent children have their own identity.
                                Inspector(studio: studio)
                                    .frame(width: 305).studioReveal(on: studio.currentPage.id, x: 8)
                            }
                        }
                        .transition(.opacity.combined(with: .offset(x: 18)))
                    }
                }
                .studioAnimation(StudioMotion.change, value: studio.showInspector)
                .allowsHitTesting(studio.showInspector)
                .frame(width: studio.showInspector ? 306 : 0, alignment: .trailing)
                .guideTarget(.inspector)
                .studioEntrance(x: 10, delay: 0.06)
            }
            if hasVideo {
                Divider()
                TimelineViewBar(studio: studio, player: studio.player)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: hasVideo) { _, _ in
            if studio.canvas?.fitting == true { studio.fit() }
        }
        .onChange(of: studio.playingID) { _, _ in studio.player.reload(studio) }
        .onChange(of: studio.tool) { _, _ in
            if studio.samplingWhite { studio.samplingWhite = false }
            studio.canvas?.redrawGuides()
            studio.canvas?.focus()
        }
    }
}

struct EmptyEditor: View {
    let studio: Studio
    @State private var hover = false
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.badge.plus").font(.system(size: 46, weight: .light)).foregroundStyle(
                Color.accentColor)
            Text("导入图片，开始创作").font(.title2.bold())
            Text("可同时拖入多张图片，每张图都有独立的画布和图层").foregroundStyle(.secondary)
            Button("选择图片或视频…") { studio.pick() }.studioButtons(.borderedProminent).controlSize(.large)
            HStack {
                Button {
                    studio.pageMode(true)
                } label: {
                    Label("竖屏漫画", systemImage: "rectangle.split.1x2")
                }
                Button {
                    studio.pageMode(false)
                } label: {
                    Label("照片拼图", systemImage: "square.grid.2x2")
                }
            }.studioButtons(.borderless)
        }
        .padding(40)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
        .overlay {
            if hover { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 3).padding(10) }
        }
        .studioAnimation(value: hover)
        .dropDestination(for: URL.self) { urls, _ in
            studio.load(urls)
            return true
        } isTargeted: {
            hover = $0
        }
    }
}

struct ToolRail: View {
    let studio: Studio
    @Binding var compact: Bool
    @Namespace private var pointer
    @Namespace private var annotation

    private enum Annotation { case bubble, info, text }
    private var selectedAnnotation: Annotation? {
        guard case .bubble(let bubble) = studio.current?.content else { return nil }
        switch bubble.style {
        case "info": return .info
        case "text", "caption", "scrim": return .text
        default: return .bubble
        }
    }

    var body: some View {
        let selected = selectedAnnotation
        VStack(spacing: 2) {
            ScrollView(.vertical) {
                VStack(spacing: 3) {
                    tool(.select, "选择", "cursorarrow", studio.tool == .select, track: pointer)
                    tool(.move, "移动", "hand.raised", studio.tool == .move, track: pointer)
                    rule
                    tool(.bubble, "气泡", "bubble.left", selected == .bubble, track: annotation)
                        .guideTarget(.bubble)
                        .contextMenu {
                            if studio.bubbleShelf.hasDefault { Button("添加默认气泡") { studio.addBubble() } }
                            Button("添加对白气泡") { studio.addBubble("oval") }
                            Button("添加内心气泡") { studio.addBubble("thought") }
                            Divider()
                            Button("设置默认气泡…") { studio.showSettings(.bubbles) }
                        }
                    tool(.info, "信息框", "person.text.rectangle", selected == .info, track: annotation)
                    tool(.text, "文字", "character.textbox", selected == .text, track: annotation)
                    tool(.overlay, "添加图层", "plus.square.on.square")
                    rule
                    tool(.crop, "裁剪", "crop")
                    tool(.rotate, "旋转", "rotate.right")
                    tool(.adjust, "调色", "slider.horizontal.3", studio.inspector == .photo)
                    tool(.lines, "速度线", "rays")
                    tool(.blur, "局部模糊", "drop")
                    tool(.mosaic, "马赛克", "square.grid.3x3.fill")
                    rule
                    layoutMenu
                }
                .studioAnimation(StudioMotion.slide, value: studio.tool)
                .studioAnimation(StudioMotion.slide, value: selected)
                .padding(.vertical, 10)
            }.scrollIndicators(.hidden)
            Divider()
            ToolButton(title: compact ? "展开" : "收起", icon: compact ? "chevron.right.2" : "chevron.left.2",
                compact: compact, chosen: false, track: nil) { compact.toggle() }
                .help(compact ? "展开工具栏" : "收起工具栏").padding(.vertical, 4)
        }
        .frame(width: compact ? 56 : 112)
        .background(.bar)
        .clipped()
        .studioAnimation(StudioMotion.smooth, value: compact)
    }
    private var layoutMenu: some View {
        let modes: [(ShortcutAction, String, String)] = [
            (.manga, "漫画分格", "rectangle.split.1x2"), (.collage, "拼图", "rectangle.split.2x2"),
            (.dual, "双图", "rectangle.split.2x1"), (.meme, "表情包", "face.smiling"),
        ]
        let active: ShortcutAction? = studio.doc.page.map { $0.manga ? .manga : .collage }
            ?? (studio.doc.dual != nil ? .dual : studio.doc.meme != nil ? .meme : nil)
        return Menu {
            ForEach(modes.indices, id: \.self) { i in
                let mode = modes[i]
                Button { studio.performShortcut(mode.0) } label: {
                    Label(mode.1, systemImage: active == mode.0 ? "checkmark" : mode.2)
                }.disabled(!studio.supports(mode.0))
            }
        } label: {
            ToolLabel(title: "版式", icon: modes.first { $0.0 == active }?.2 ?? "rectangle.3.group", compact: compact)
                .foregroundStyle(active == nil ? Color.primary : Color.accentColor)
                .background(Color.accentColor.opacity(active == nil ? 0 : 0.14), in: RoundedRectangle(cornerRadius: 8))
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).studioHover(.tile(8)).help("切换页面版式")
            .accessibilityLabel("版式")
    }
    var rule: some View { Divider().padding(.vertical, 5).padding(.horizontal, 7) }
    func tool(
        _ action: ShortcutAction, _ label: String, _ systemName: String, _ selected: Bool = false,
        track: Namespace.ID? = nil
    ) -> some View {
        ToolButton(title: label, icon: systemName, compact: compact, chosen: selected, track: track) {
            studio.performShortcut(action)
        }
        // The root already intercepts input while saving. Preserve the
        // toolbar's appearance in the outgoing project frame.
        .disabled(!studio.supports(action))
        .help(studio.shortcuts.help(action, action == .select || action == .move ? "切换为" + label + "工具"
             : action == .bubble ? "插入气泡，右键可选内心气泡"
             : [.info, .text, .lines, .blur, .mosaic].contains(action) ? "插入" + label : label))
    }
}
private struct ToolLabel: View {
    let title: String
    let icon: String
    let compact: Bool
    var activations = 0

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium)).frame(width: 24)
                .symbolEffect(.bounce, options: .speed(1.8), value: activations)
            Text(title).font(.callout).lineLimit(1).fixedSize()
                .opacity(compact ? 0 : 1)
        }.padding(.leading, 7)
            .frame(width: compact ? 38 : 94, height: 32, alignment: .leading)
            .clipped()
            .contentShape(Rectangle())
    }
}

struct ToolButton: View {
    var title: String, icon: String, compact: Bool, chosen: Bool
    let track: Namespace.ID?
    let action: () -> Void
    @State private var hover = false
    @State private var activations = 0
    @Environment(\.studioReduceMotion) private var reduced
    @Environment(\.isEnabled) var enabled
    var body: some View {
        Button {
            if !reduced { activations &+= 1 }
            action()
        } label: {
            ToolLabel(title: title, icon: icon, compact: compact, activations: activations)
                .foregroundStyle(chosen ? Color.accentColor : .primary.opacity(0.82))
                .background {
                    let shape = RoundedRectangle(cornerRadius: 8)
                    if chosen, let track {
                        shape.fill(Color.accentColor.opacity(0.15)).matchedGeometryEffect(id: "selection", in: track)
                    } else {
                        shape.fill(chosen ? Color.accentColor.opacity(0.15) : Color.primary.opacity(hover && enabled ? 0.07 : 0))
                    }
                }
                .studioAnimation(value: hover)
                .studioAnimation(value: chosen && track == nil)
                .contentShape(Rectangle())
        }.buttonStyle(PressStyle(scale: compact ? 0.90 : 0.96, hover: .tile(8)))
            .onHover { hover = $0 }.accessibilityLabel(title)
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

struct ContextBar: View {
    let studio: Studio
    var body: some View {
        HStack(spacing: 10) {
            if studio.selectedIDs.count > 1 {
                LayerTools(studio: studio)
            } else if studio.selectionLocked {
                Label("图层已锁定", systemImage: "lock")
                Spacer()
                Button("查看图层") { studio.tab(.layers) }
                Button("复制图层") { studio.duplicate() }
            } else {
                if studio.editingGroup != nil {
                    Button("退出组") { studio.leaveGroup() }.help("退出组内编辑  Esc")
                }
                if let page = studio.doc.page {
                    Button {
                        studio.tab(.page)
                    } label: {
                        Label(page.split ? "双格" : (page.manga ? "漫画" : "拼图"), systemImage: "rectangle.3.group")
                    }
                    if page.split {
                        Button("导入两张图…") { studio.pick(.pair) }
                        Button {
                            studio.editPage("交换上下", rebuild: false) { $0.swap(0, 1) }
                        } label: {
                            Label("交换上下", systemImage: "arrow.up.arrow.down")
                        }.help("交换上下图片")
                    } else {
                        Button("重新排版") { studio.editPage("重新排版", shuffle: true) { _ in } }
                    }
                    if let panel = studio.currentPanel, case .panel(let i) = studio.selection {
                        Spacer()
                        if panel.image != nil {
                            Button("适应") { studio.fitPanel(i) }
                            Button("填满") { studio.editPage("填满分格", rebuild: false) { $0.panels[i].crop = [1, 0, 0] } }
                            Text("\(Int((panel.crop[0]*100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                        }
                        Button {
                            studio.pick(.panels(i))
                        } label: {
                            Image(systemName: "photo.badge.plus")
                        }.help("替换分格图片")
                    }
                } else if studio.doc.dual != nil {
                    Button("双图设置") { studio.tab(.page) }
                    Button("打开右侧素材…") { studio.pick(.right) }
                } else if let e = studio.current {
                    Label(e.title, systemImage: e.symbol).lineLimit(1).truncationMode(.middle).frame(
                        maxWidth: 190, alignment: .leading)
                } else {
                    Text(studio.doc.isEmpty ? "画布" : "双击画布添加气泡").foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                if case .layer = studio.selection, let e = studio.current {
                    if e.kind == .bubble || e.kind == .media {
                        Menu {
                            ForEach(0..<6, id: \.self) { i in Button(alignmentNames[i]) { studio.align(i) } }
                        } label: {
                            Image(systemName: "align.horizontal.center")
                        }.help("对齐").fixedSize().studioHover()
                        Button {
                            studio.flip(true)
                        } label: {
                            Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        }.help("水平翻转")
                        Button {
                            studio.flip(false)
                        } label: {
                            Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                        }.help("垂直翻转")
                    }
                    Menu("图层") {
                        Button("上移一层") { studio.raise(1) }
                        Button("下移一层") { studio.raise(-1) }
                        Button("复制图层") { studio.duplicate() }
                        Divider()
                        Button("删除图层", role: .destructive, action: studio.deleteSelection)
                    }.fixedSize().studioHover()
                } else if let e = studio.current, e.kind == .media {
                    Button {
                        studio.flip(true)
                    } label: {
                        Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }.help("水平翻转")
                    Button {
                        studio.flip(false)
                    } label: {
                        Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                    }.help("垂直翻转")
                }
            }
        }
        .studioButtons(.borderless).font(.callout)
        .lineLimit(1).padding(.horizontal, 15).frame(height: 41)
    }
}
let alignmentNames = ["左对齐", "水平居中", "右对齐", "上对齐", "垂直居中", "下对齐"]
extension Studio {
    func fitPanel(_ i: Int) {
        if let size = sources[currentPanel?.image]?.size {
            editPage("适应分格", rebuild: false) { $0.panels[i].fit(size) }
        }
    }
}
private struct ZoomPercentage: View {
    @ObservedObject var zoom: CanvasZoom
    var body: some View {
        Text("\(Int((zoom.scale * 100).rounded()))%").monospacedDigit()
    }
}

struct ZoomBar: View {
    let studio: Studio
    let overlays: CanvasOverlays
    @Environment(\.studioReduceMotion) private var reduced

    var body: some View {
        let size = studio.doc.rect.size
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Text(verbatim: "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))").monospacedDigit()
                    .fixedSize()
                Circle().fill(.secondary).frame(width: 3, height: 3)
                Image(systemName: studio.dirty ? "circle.dotted" : "checkmark.circle")
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace.offUp))
                    .studioAnimation(value: studio.dirty)
                Text(studio.status).lineLimit(1).truncationMode(.middle)
                    .contentTransition(.opacity).studioAnimation(value: studio.status)
            }
            .canvasCapsule().allowsHitTesting(false)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button {
                    studio.canvas?.zoom(by: 0.8)
                } label: {
                    Image(systemName: "minus")
                }.help(studio.shortcuts.help(.zoomOut))
                Menu {
                    Button("适应窗口", action: studio.fit)
                    Button("适应宽度") { studio.canvas?.fit(widthOnly: true) }
                    Divider()
                    ForEach([25, 50, 75, 100, 125, 150, 200, 400], id: \.self) { n in
                        Button("\(n)%") { studio.canvas?.setZoom(CGFloat(n) / 100) }
                    }
                } label: {
                    ZoomPercentage(zoom: studio.zoomReadout)
                }.menuStyle(.borderlessButton).fixedSize().studioHover()
                Button {
                    studio.canvas?.zoom(by: 1.25)
                } label: {
                    Image(systemName: "plus")
                }.help(studio.shortcuts.help(.zoomIn))
                Button(action: studio.fit) { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }.help(studio.shortcuts.help(.fit))
            }.fixedSize().canvasCapsule()
        }
        .font(.caption).studioButtons(.borderless)
        .padding(.horizontal, 14).padding(.bottom, CanvasOverlays.bottom)
        .opacity(overlays.hideZoom ? 0 : 1).allowsHitTesting(!overlays.hideZoom)
        .accessibilityHidden(overlays.hideZoom)
    }
}

struct AppearanceMenu: View {
    @AppStorage("studio-appearance") var mode = "system"
    var body: some View {
        Menu("外观") {
            Picker("外观", selection: $mode) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }.pickerStyle(.inline)
        }
    }
}
