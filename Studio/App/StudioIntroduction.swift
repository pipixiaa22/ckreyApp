import SwiftUI

enum GuideStep: Int, CaseIterable {
    case starters, folders, tools, bubble, canvas, inspector, pages, export

    var inEditor: Bool { rawValue >= Self.tools.rawValue }

    var title: String {
        switch self {
        case .starters: "从项目库开始"
        case .folders: "在左侧整理作品"
        case .tools: "认识左侧工具栏"
        case .bubble: "添加第一个气泡"
        case .canvas: "在画布上调整对白"
        case .inspector: "在右侧调整样式"
        case .pages: "在底部管理页面"
        case .export: "保存和导出作品"
        }
    }

    var detail: String {
        switch self {
        case .starters: "点「图片与视频」或把素材拖进这里。多选图片时，每张会单独成页。也可以从竖屏漫画或照片拼图开始。"
        case .folders: "用「最近编辑」找回作品，或把项目拖进文件夹。左下角的齿轮可以打开设置，随时重看新手引导。"
        case .tools: "现在打开的是临时练习稿。左侧可以选择和移动图层、添加气泡和文字，还能裁剪、调色。退出引导后练习稿会自动清除。"
        case .bubble: "点左侧高亮的「气泡」按钮，给当前页添加对白。也可以点「下一步」自动添加。"
        case .canvas: "试着拖动气泡调整位置，双击气泡改字。拖动选框上的手柄可以改变大小。"
        case .inspector: "右侧面板会跟着选中的内容变化。试着给气泡换个形状，或点「文字」调字号。切到「图层」还可以调整遮挡顺序。"
        case .pages: "试着点击缩略图翻页，或拖动调整顺序。在自己的项目里，右键可以管理页面，点「加页」可以继续导入图片。"
        case .export: "正式项目会自动保存，点左上角「项目库」即可返回。右上角「导出」可保存图片、PDF 或分享图文。「做视频」可以制作配音成片。"
        }
    }
}

extension EnvironmentValues {
    @Entry var guideStep: GuideStep? = nil
}

/// Practice in the real editor, with separate assets, preferences and undo history.
@MainActor @Observable final class StudioIntroduction {
    var step = GuideStep.starters
    private(set) var practice: Studio?
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("MangaGuide-" + UUID().uuidString)

    // SwiftUI may retain an outgoing view until after window termination.
    // Clear this run's files immediately when the guide is dismissed.
    func cleanUp() {
        practice?.canvas?.finishText()
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removePersistentDomain(forName: root.lastPathComponent)
    }

    func move(to destination: GuideStep) throws {
        if destination.inEditor && practice == nil {
            let library = try Library(root: root)
            let editor = Studio(library: library, preferences: UserDefaults(suiteName: root.lastPathComponent)!,
                                isGuidePractice: true)
            var pages = [PublicationPage]()
            var sources = ResourceSet()
            for (i, kind) in [2, 0, 1].enumerated() {
                let renderer = ImageRenderer(content: SampleArt(kind: kind, lift: 0).frame(width: 360, height: 450))
                renderer.scale = 2
                guard let image = renderer.cgImage else { throw StudioError("无法绘制引导练习稿。") }
                let item = try MediaImport.prepare(image, name: "练习第 \(i + 1) 页", store: library.assets)
                pages.append(PublicationPage(item))
                if let ref = item.media.ref { sources.values[ref] = item.source }
            }
            editor.enter(Project(name: "新手引导 · 临时练习稿"), Publication(pages: pages), sources)
            practice = editor
        }
        practice?.canvas?.finishText()
        if destination == .canvas || destination == .inspector, let practice {
            if let bubble = practice.doc.layers.first(where: { $0.kind == .bubble }) {
                practice.select(.layer(bubble.id))
            } else {
                practice.addBubble("oval")
            }
        }
        step = destination
    }
}

struct GuideBounds: PreferenceKey {
    static let defaultValue = [GuideStep: Anchor<CGRect>]()
    static func reduce(value: inout [GuideStep: Anchor<CGRect>], nextValue: () -> [GuideStep: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    func guideTarget(_ step: GuideStep) -> some View {
        transformAnchorPreference(key: GuideBounds.self, value: .bounds) { $0[step] = $1 }
    }
}

struct GuideOverlay: View {
    let studio: Studio
    let guide: StudioIntroduction
    let bounds: [GuideStep: Anchor<CGRect>]
    private var step: GuideStep { guide.step }

    var body: some View {
        GeometryReader { proxy in
            let area = CGRect(origin: .zero, size: proxy.size)
            let frame = bounds[step].map { proxy[$0].insetBy(dx: -5, dy: -5).intersection(area.insetBy(dx: 3, dy: 3)) }
            let target = frame.flatMap { $0.isEmpty ? nil : $0 }
            let mask = Path { path in
                path.addRect(area)
                if let target { path.addRoundedRect(in: target, cornerSize: CGSize(width: 11, height: 11)) }
            }
            mask.fill(Color.black.opacity(0.62), style: FillStyle(eoFill: true))
                .contentShape(mask, eoFill: true)
                .onTapGesture {}
                .accessibilityHidden(true)
            if let target {
                RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.92), lineWidth: 2)
                    .shadow(color: .accentColor.opacity(0.8), radius: 5)
                    .frame(width: target.width, height: target.height)
                    .position(x: target.midX, y: target.midY)
                    .allowsHitTesting(false)
            }
            card
                #if DEBUG
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("guide")) } action: { box in
                    DebugTour.guideCard = box
                }
                .onChange(of: target, initial: true) { _, box in DebugTour.guideFocus = box ?? .zero }
                #endif
                .position(cardCenter(area, target))
                .studioReveal(on: step, y: 5)
        }
        .coordinateSpace(name: "guide")
        .onAppear { studio.markIntroductionShown() }
        .onChange(of: step == .bubble ? guide.practice?.doc.layers.count : nil) { old, count in
            if let old, let count, count > old { advance() }
        }
    }

    private func cardCenter(_ area: CGRect, _ target: CGRect?) -> CGPoint {
        guard let target else { return CGPoint(x: area.maxX - 168, y: 122) }
        let y = min(max(125, target.midY), area.height - 125)
        switch step {
        case .starters: return CGPoint(x: target.midX, y: target.maxY + 119)
        case .folders, .tools, .bubble: return CGPoint(x: target.maxX + 168, y: y)
        case .canvas: return CGPoint(x: area.maxX - 153, y: y)
        case .inspector: return CGPoint(x: target.minX - 168, y: y)
        case .pages: return CGPoint(x: target.midX, y: target.minY - 119)
        case .export: return CGPoint(x: area.maxX - 168, y: 122)
        }
    }

    private var pointerEdge: Alignment {
        switch step {
        case .starters, .export: .top
        case .folders, .tools, .bubble, .canvas: .leading
        case .inspector: .trailing
        case .pages: .bottom
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("新手引导  \(step.rawValue + 1) / \(GuideStep.allCases.count)")
                    .font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button(step == .export ? "结束" : "跳过") { studio.introduction = nil }
                    .studioButtons(.borderless).keyboardShortcut(.cancelAction)
            }
            Text(step.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(step.detail).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if let previous = GuideStep(rawValue: step.rawValue - 1) {
                    Button("上一步") { move(to: previous) }
                }
                Spacer()
                Button(step == .export ? "完成引导" : step == .folders ? "进入练习稿" : "下一步", action: advance)
                    .studioButtons(.borderedProminent).keyboardShortcut(.defaultAction)
            }.padding(.top, 4)
        }
        .padding(18).frame(width: 282)
        .background {
            let surface = Color(nsColor: .windowBackgroundColor)
            RoundedRectangle(cornerRadius: 16).fill(surface)
                .overlay(alignment: pointerEdge) {
                    Rectangle().fill(surface).frame(width: 15, height: 15).rotationEffect(.degrees(45))
                        .offset(x: pointerEdge == .leading ? -6 : pointerEdge == .trailing ? 6 : step == .export ? 98 : 0,
                                y: pointerEdge == .top ? -6 : pointerEdge == .bottom ? 6 : 0)
                }
        }
        .shadow(color: .black.opacity(0.26), radius: 14, y: 5)
    }

    private func advance() {
        guard let next = GuideStep(rawValue: step.rawValue + 1) else { studio.introduction = nil; return }
        move(to: next)
    }

    private func move(to next: GuideStep) {
        do { try guide.move(to: next) }
        catch { studio.introduction = nil; studio.warning = error.localizedDescription }
    }
}
