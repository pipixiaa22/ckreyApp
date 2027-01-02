import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum OutputFormat: String, CaseIterable, Identifiable {
    case png = "PNG"
    case jpeg = "JPEG"
    case webp = "WebP"
    case movie = "MP4"
    var id: String { rawValue }
    var ext: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .webp: "webp"
        case .movie: "mp4"
        }
    }
    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .webp: .webP
        case .movie: .mpeg4Movie
        }
    }
}

struct FrameDesign: Equatable {
    static let names = ["无", "细边", "粗边", "内线", "双线", "相纸"]
    var style = 0
    var color = "#ffffffff", accent = "#ff000000", twoTone = false
    var caption = "", top = false, face = "Inter", fontSize = 10, captionColor = "#ff111111", autoColor = true
    var keepSize = false
    var factor: CGFloat = 1
    var active: Bool { style != 0 || !caption.isEmpty }
    func geometry(_ source: CGSize) -> FrameGeometry {
        let short = source.short
        let border = (short * [0, 0.012, 0.045, 0.045, 0.055, 0.04][style]).rounded()
        let inset = (short * [0, 0, 0, 0.008, 0.016, 0][style]).rounded()
        let font = max(8, (short * CGFloat(fontSize) / 300).rounded())
        let band = caption.isEmpty ? 0 : (font * 2.1).rounded()
        let extra = style == 5 ? (short * 0.075).rounded() : 0
        var y = border + (top ? band : 0)
        let bottom = border + extra + (top ? 0 : band)
        var outer = CGSize(width: source.width + 2 * border, height: source.height + y + bottom)
        var size = source
        if keepSize {
            outer = source
            let available = CGSize(width: max(1, outer.width - 2 * border), height: max(1, outer.height - y - bottom))
            size = source.scaled(source.fit(available))
            y += (available.height - size.height) / 2
        }
        let content = CGRect(x: (outer.width - size.width) / 2, y: y, width: size.width, height: size.height)
        let text = CGRect(
            x: content.minX, y: top ? 0 : content.maxY, width: content.width,
            height: top ? y : outer.height - content.maxY)
        return .init(size: outer, content: content, caption: text, border: border, inset: inset, font: font)
    }
    func outputSize(_ size: CGSize) -> CGSize {
        let box = geometry(size).size.scaled(factor)
        return CGSize(width: max(1, box.width.rounded()), height: max(1, box.height.rounded()))
    }
    func render(_ renderer: Renderer, maxEdge: CGFloat? = nil) throws -> CGImage {
        let doc = renderer.doc
        var output = outputSize(doc.rect.size)
        if let maxEdge { output = output.scaled(min(1, maxEdge / output.long)) }
        return try Raster.make(output) { c in
            drawPage(renderer, in: c, size: CGSize(width: c.width, height: c.height), preview: maxEdge != nil)
        }
    }

    func drawPage(_ renderer: Renderer, in c: CGContext, size: CGSize, preview: Bool) {
        let doc = renderer.doc
        let geo = geometry(doc.rect.size)
        let scale = size.width / geo.size.width
        c.scaleBy(x: scale, y: size.height / geo.size.height)
        draw(geo, c) {
            var r = renderer
            r.scale = scale * geo.content.width / doc.rect.width
            if preview { r.previewEdge = 1200 }
            c.scaleBy(x: geo.content.width / doc.rect.width, y: geo.content.height / doc.rect.height)
            c.translateBy(x: -doc.rect.minX, y: -doc.rect.minY)
            r.draw(c)
        }
    }
    func writeImage(_ renderer: Renderer, format: OutputFormat, quality: CGFloat, to url: URL) throws {
        try renderer.sources.requireOriginals(for: renderer.doc)
        var working = renderer
        working.cacheEffects = false
        let image = try render(working)
        try image.writeImage(to: url, format: format, quality: quality)
    }

    func imageData(_ renderer: Renderer, format: OutputFormat, quality: CGFloat) throws -> Data {
        try renderer.sources.requireOriginals(for: renderer.doc)
        let image = try render(renderer)
        return try format == .webp ? WebP.encode(image) : image.encoded(format.type, quality: quality)
    }
    func draw(_ geo: FrameGeometry, _ c: CGContext, body: () -> Void) {
        if active {
            let bounds = CGRect(origin: .zero, size: geo.size)
            c.fill(bounds, color: color.ink)
            if geo.inset > 0 {
                c.fill(geo.content.padded(geo.inset), color: (twoTone ? accent : color).ink)
            } else if twoTone && geo.border > 0 {
                c.paint(CGPath(rect: bounds, transform: nil), stroke: accent.ink, width: geo.border)
            }
        }
        c.saved {
            c.clip(to: geo.content)
            c.translateBy(x: geo.content.minX, y: geo.content.minY)
            body()
        }
        if !caption.isEmpty {
            let bg = NSColor(argb: color)
            let luma = 0.299 * bg.redComponent + 0.587 * bg.greenComponent + 0.114 * bg.blueComponent
            let fg = autoColor ? (luma > 0.55 ? "#ff111111" : "#fff2f2f2") : captionColor
            Lettering.label(caption, in: geo.caption, size: geo.font, color: fg, family: face, context: c)
        }
    }
}
struct FrameGeometry {
    var size: CGSize, content: CGRect, caption: CGRect
    var border: CGFloat, inset: CGFloat, font: CGFloat
}

struct CreatorBrowserPicker: View {
    @AppStorage(CreatorBrowser.preference) private var preferred = CreatorBrowser.chrome.rawValue
    @State private var browsers = CreatorBrowser.installed

    var body: some View {
        if let selected = CreatorBrowser.select(preferred, from: browsers) {
            Picker("浏览器", selection: Binding(get: { selected.rawValue }, set: { preferred = $0 })) {
                ForEach(browsers, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
            }.fixedSize().help("请在所选浏览器中加载漫格扩展并确认账号")
        } else {
            Text("未找到兼容浏览器，请保存后手动上传。").font(.caption).foregroundStyle(.orange)
        }
    }
}

struct ExportSheet: View {
    let studio: Studio
    @ObservedObject private var fonts = FontCatalog.shared
    @State private var design: FrameDesign
    @State private var format: OutputFormat
    @State private var preview: (image: CGImage, style: Int, id: UUID)?
    @State private var error = ""
    @State private var previewError = ""
    @State private var quality: CGFloat = 94
    @State private var plan: ExportPlan
    @State private var rangeText = ""
    @State private var rangeError = ""
    @State private var warnings = [ExportWarning]()
    @State private var reviewing = false
    @State private var checking = false
    @State private var preflight: Task<Void, Never>?
    @State private var previewNonce = 0
    @State private var singleName: String
    @State private var seriesName: String
    @State private var toPlatform = false
    @State private var english: EnglishEdition?
    @State private var wantsEnglish = false
    @State private var englishSites = Set<CreatorPlatform>()
    @State private var pendingSites = Set<CreatorPlatform>()
    @State private var originalPreview = false
    private var translatedSites: Set<CreatorPlatform> { englishSites.intersection(platforms) }
    private var mixed: Bool { toPlatform && useEnglish && translatedSites != platforms }
    private var previewEnglish: Bool { useEnglish && !(mixed && originalPreview) }
    @State private var languageReview: EnglishReviewModel?
    @State private var reviewPage: UUID?
    private var canTranslate: Bool {
        publicationFormat == nil && format != .movie && !(multiple && hasMovies)
    }
    private var useEnglish: Bool { canTranslate && (toPlatform ? !translatedSites.isEmpty : wantsEnglish) }
    private var translationScope: EnglishScope {
        EnglishScope(revision: plan.revision, ids: plan.orderedIDs, caption: design.caption)
    }
    private var needsReview: Bool { useEnglish && english?.scope != translationScope }
    private var outputDesign: FrameDesign { useEnglish ? english?.output(design) ?? design : design }
    private var outputPages: [PublicationPage] { useEnglish ? english?.book.pages ?? [] : selected }
    private var languageSuffix: String { useEnglish ? "-EN" : "" }
    @State private var platforms: Set<CreatorPlatform> = [.douyin]
    @State private var post = CreatorPost.newDraft
    @State private var cover: CreatorCover?
    @State private var loadingCover = false
    @State private var editingOrder = false
    @State private var transferPhase: String?
    @State private var usePageNames = false
    private enum Layout: Hashable {
        case images, strip, book(PublicationFormat)
    }
    private var layouts: [Layout] {
        canJoin ? [.images, .strip, .book(.pdf), .book(.cbz)] : [.images, .book(.pdf), .book(.cbz)]
    }
    @State private var layout = Layout.images
    @State private var metadata = true
    private var canPublish: Bool { !toPlatform && !hasMovies && plan.count > 0 }
    private var publicationFormat: PublicationFormat? {
        if canPublish, case .book(let value) = layout { return value }
        return nil
    }
    private var separateFiles: Bool { multiple && !joined && publicationFormat == nil }
    private var fileExtension: String { publicationFormat?.rawValue ?? format.ext }
    private var actionTitle: String {
        if checking { return "检查中…" }
        if mixed { return "导出中英两版" }
        if useEnglish { return joined ? "导出英文长图" : "导出英文版" }
        if let publicationFormat { return "导出 " + publicationFormat.rawValue.uppercased() }
        if joined { return "导出长图" }
        return studio.publication.multi ? "导出 \(plan.count) 页" : "导出"
    }
    @State private var strip = StripOptions()
    private var canJoin: Bool { canPublish && multiple }
    private var joined: Bool { layout == .strip && canJoin }
    @State private var directory = ExportDestination.defaultFolder.path
    private var selected: [PublicationPage] {
        (try? studio.publication.pagesForExport(ids: plan.orderedIDs)) ?? []
    }
    private var previewPage: PublicationPage? { selected.first { $0.id == plan.previewID } }
    private var movie: Bool { selected.first?.artwork.videos.isEmpty == false }
    private var hasMovies: Bool { selected.contains { !$0.artwork.videos.isEmpty } }
    private var hasPhotos: Bool { selected.contains { $0.artwork.videos.isEmpty } }
    private var multiple: Bool { plan.multiple }
    private var stale: Bool { plan.revision != studio.revision }
    private var invalid: Bool {
        checking || stale || needsReview || plan.count == 0 || !rangeError.isEmpty || !previewError.isEmpty || platformIssue != nil
            || !choices.contains(format)
    }

    init(studio: Studio, initialPlan: ExportPlan? = nil) {
        self.studio = studio
        let multi = studio.publication.multi && !studio.publication.pages.contains { !$0.artwork.videos.isEmpty }
        #if DEBUG
            let requested = initialPlan ?? DebugTour.testPlan
            if DebugTour.active { _directory = State(initialValue: studio.library.root.path) }
            if DebugTour.active && ProcessInfo.processInfo.environment["MANGA_STUDIO_EXPORT_CHECK"] == "1" {
                _toPlatform = State(initialValue: true)
                _platforms = State(initialValue: [.douyin, .kuaishou])
            }
        #else
            let requested = initialPlan
        #endif
        let initial =
            requested
            ?? ExportPlan(
                scope: multi ? .all : .current,
                orderedIDs: multi ? studio.publication.pages.map(\.id) : [studio.currentPage.id],
                revision: studio.revision)
        _plan = State(initialValue: initial)
        _rangeText = State(initialValue: initial.numbers(in: studio.publication))
        let pages = (try? studio.publication.pagesForExport(ids: initial.orderedIDs)) ?? [studio.currentPage]
        _format = State(initialValue: pages.allSatisfy { !$0.artwork.videos.isEmpty } ? .movie : .png)
        _design = State(initialValue: FrameDesign(keepSize: pages.first?.artwork.page?.split == true))
        let project = BatchExport.safeName(studio.project?.name ?? "漫格")
        let title =
            studio.publication.multi ? BatchExport.safeName(pages.first?.title ?? studio.currentPage.title) : project
        _singleName = State(initialValue: (try? ExportDestination.stem(title)) ?? title)
        _seriesName = State(initialValue: (try? ExportDestination.stem(project)) ?? project)
    }

    var choices: [OutputFormat] {
        if multiple { return hasPhotos ? [.png, .jpeg, .webp] : [.movie] }
        return OutputFormat.allCases.filter { movie || $0 != .movie }
    }
    @State private var progress: Double?
    @State private var task: Task<Void, Never>?
    private var visibleOptions: [Bool] {
        [multiple, format == .jpeg, design.style != 0, design.twoTone, design.caption.isEmpty, design.autoColor]
    }
    private var selectedSites: [CreatorPlatform] { CreatorPlatform.allCases.filter(platforms.contains) }
    private var platformIssue: String? {
        guard toPlatform else { return nil }
        if platforms.isEmpty { return "请至少选择一个平台。" }
        if loadingCover { return "正在读取封面…" }
        if let problem = post.issue(for: platforms) { return problem }
        guard !selected.isEmpty else { return nil }
        let pages = selected
        for site in selectedSites {
            if let problem = site.issue(count: pages.count, format: format, includesMovies: multiple && hasMovies) {
                let first = pages.firstIndex { !$0.artwork.videos.isEmpty } ?? min(site.maxCount, pages.count - 1)
                let number = studio.publication.pageNumbers[pages[first].id] ?? first + 1
                return "输出第 \(first + 1) 张（原第 \(number) 页） · " + problem
            }
        }
        return nil
    }

    private var platformPicker: some View {
        VStack(spacing: 7) {
            HStack {
                Text("选择平台").font(.headline)
                Text("可多选").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task {
                        do { try await CreatorExtension.reveal() }
                        catch { self.error = error.localizedDescription }
                    }
                } label: {
                    Label("浏览器扩展", systemImage: "puzzlepiece.extension")
                }
                .buttonStyle(.link).font(.caption)
                .help("在浏览器中加载此文件夹一次。以后升级漫格时会自动更新扩展。")
            }
            CreatorBrowserPicker().frame(maxWidth: .infinity, alignment: .leading)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(CreatorPlatform.allCases, id: \.self) { site in
                    let chosen = platforms.contains(site)
                    Button {
                        if chosen { platforms.remove(site) } else { platforms.insert(site) }
                        error = ""
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: site == .douyin ? "music.note" : "video.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(site == .douyin ? Color.black : Color.orange, in: RoundedRectangle(cornerRadius: 7))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(site.title).font(.headline)
                                Text("最多 \(site.maxCount) 张").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16)).foregroundStyle(chosen ? Color.accentColor : .secondary)
                        }
                        .padding(9).frame(maxWidth: .infinity)
                        .background(chosen ? Color.primary.opacity(0.07) : .secondary.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(
                            chosen ? Color.primary.opacity(0.32) : .secondary.opacity(0.22), lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle(hover: .tile(9)))
                    .studioAnimation(value: chosen)
                    .accessibilityLabel(site.title + "图文")
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .help("最多 \(site.maxCount) 张，每张不超过 \(site.maxMB) MB")
                }
            }
        }.padding(.horizontal, 5)
    }
    var output: CGSize {
        if joined { return (try? strip.layout(selected, style: design, format: format).size) ?? .zero }
        return design.outputSize(previewPage?.artwork.rect.size ?? studio.doc.rect.size)
    }
    private struct PreviewKey: Equatable {
        let page: UUID?
        let style: FrameDesign
        let catalog: Int
        let nonce: Int
        let strip: StripOptions?
        let pages: [UUID]
        let format: OutputFormat
        let english: Bool
        let needsReview: Bool
    }

    private func translationReview(page: UUID? = nil, targets: Set<CreatorPlatform>? = nil) {
        guard canTranslate, !stale, let project = studio.project,
              let pages = try? plan.resolve(in: studio.publication, revision: studio.revision) else {
            error = "请先确认导出页码与范围。"
            return
        }
        error = ""
        pendingSites = targets ?? (translatedSites.isEmpty ? platforms : translatedSites)
        let source = EnglishSource(book: studio.publication, selected: pages, revision: studio.revision,
                                   caption: design.caption)
        var base = URL.applicationSupportDirectory
        #if DEBUG
            if DebugTour.active { base = studio.library.root }
        #endif
        let store = EnglishStore(project: project.id, library: studio.library.root, base: base)
        var frames = [UUID: RecordedFrame]()
        for selected in pages.pages { frames[selected.id] = studio.recordedFrame(for: selected.id) }
        languageReview = EnglishReviewModel(source: source, store: store, provider: studio.provider,
            active: studio.sources, design: design, playheads: frames, page: page ?? plan.previewID)
    }

    private var platformLanguages: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("图片语言").font(.headline)
                if mixed {
                    Button {
                        originalPreview.toggle()
                        preview = nil
                    } label: {
                        Label(originalPreview ? "原文预览" : "英文预览", systemImage: "arrow.left.arrow.right")
                    }
                    .buttonStyle(.link).font(.caption).help("切换左侧预览，不改变平台语言")
                }
                Spacer()
                Button(useEnglish ? "校对译文…" : (platforms.count > 1 ? "两站翻译…" : "翻译…")) { translationReview() }
                    .controlSize(.small).help("翻译选中平台的图片文字，标题和作品描述保持不变")
            }
            ForEach(selectedSites, id: \.self) { site in
                StudioTabs(title: site.title, options: [false, true], selection: Binding(
                    get: { englishSites.contains(site) },
                    set: { enabled in
                        if enabled && english?.scope != translationScope {
                            translationReview(targets: [site])
                            return
                        }
                        if enabled { englishSites.insert(site) } else { englishSites.remove(site) }
                        originalPreview = !enabled
                        error = ""
                    }
                ), showsTitle: true) { $0 ? "English" : "原文" }
            }
        }
        .disabled(stale || !rangeError.isEmpty || plan.count == 0)
    }

    private var languageControls: some View {
        HStack(spacing: 8) {
            StudioTabs(title: "语言", options: [false, true], selection: Binding(
                get: { useEnglish },
                set: { value in
                    if value && english?.scope != translationScope { translationReview(); return }
                    wantsEnglish = value
                    preview = nil
                    previewError = ""
                    error = ""
                }
            ), showsTitle: true) { $0 ? "English" : "原文" }
            Button(useEnglish ? "校对译文…" : "翻译…") { translationReview() }
                .controlSize(.small).help("使用 Apple 本地翻译、Google 翻译或手填英文，中文原稿不变")
        }
        .disabled(stale || !rangeError.isEmpty || plan.count == 0)
    }

    private func outputSnapshot(in book: Publication, revision: UInt64) throws -> Publication {
        let original = try plan.resolve(in: book, revision: revision)
        guard useEnglish else { return original }
        guard let english, english.scope == translationScope else { throw StudioError("请重新核对选页和英文译文。") }
        return english.book
    }

    var body: some View {
        VStack(spacing: 15) {
            HStack {
                Text("导出成品").font(.title2.bold())
                Button {
                    let selection = plan.orderedIDs
                    preflight?.cancel()
                    studio.sheet = nil
                    studio.startFilm(ids: studio.publication.film == nil ? selection : nil)
                } label: {
                    Label(studio.publication.film == nil ? "合成一个视频" : "继续视频草稿", systemImage: "film")
                }.disabled(stale || !rangeError.isEmpty || plan.count == 0)
                Spacer()
                if let page = previewPage {
                    if joined {
                        Text("\(plan.count) 页 → 1 张长图").foregroundStyle(.secondary)
                    } else if studio.publication.multi {
                        Button {
                            plan.preview(plan.previewIndex - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .disabled(plan.previewIndex == 0).help("上一张预览")
                        Text(
                            "输出第 \(plan.previewIndex + 1) / \(plan.count) 张 · 原第 \(studio.publication.pageNumbers[page.id] ?? 0) 页"
                        )
                        .monospacedDigit().foregroundStyle(.secondary)
                        Button {
                            plan.preview(plan.previewIndex + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .disabled(plan.previewIndex + 1 >= plan.count).help("下一张预览")
                    }
                    Text(verbatim: "\(Int(output.width)) × \(Int(output.height)) px").monospacedDigit().foregroundStyle(
                        .secondary)
                }
            }.disabled(progress != nil || checking)
            HStack(spacing: 17) {
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                    if stale {
                        Button("工程已更改 · 刷新选页") { refreshPlan() }
                    } else if !rangeError.isEmpty || previewPage == nil {
                        ContentUnavailableView("请选择有效页码", systemImage: "doc.on.doc")
                    } else if needsReview {
                        Button("选页或题注已变化 · 重新校对英文") { translationReview() }
                    } else if !previewError.isEmpty {
                        Button("重试预览") { previewNonce += 1 }
                    } else if let preview, preview.id == plan.previewID {
                        let picture = Image(decorative: preview.image, scale: 1).resizable().scaledToFit().padding(20)
                            .shadow(color: .black.opacity(0.13), radius: 5, y: 2)
                        if joined { ScrollView { picture }.id(plan.orderedIDs) } else { picture }
                    } else {
                        ProgressView()
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 12))
                    .studioReveal(on: design.style, from: 0.92)
                VStack(spacing: 7) {
                    StudioTabs(title: "导出到", options: [false, true], selection: $toPlatform) {
                        $0 ? "其他平台" : "本地"
                    }.padding(.horizontal, 5)
                    if toPlatform { platformPicker }
                    Divider().padding(.horizontal, 5)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 11) {
                            if toPlatform {
                                if canTranslate && !platforms.isEmpty {
                                    platformLanguages
                                    Divider()
                                }
                                CreatorPostFields(post: $post, sites: platforms)
                                coverPicker
                                Divider()
                            }
                            if studio.publication.multi { scopeControls }
                            if canPublish {
                                StudioTabs(title: "输出方式", options: layouts, selection: $layout) { option in
                                    switch option {
                                    case .images: multiple ? "分页输出" : "单张图片"
                                    case .strip: "拼成长图"
                                    case .book(.pdf): "多页 PDF"
                                    case .book(.cbz): "打包为 CBZ"
                                    }
                                }
                                if joined { StripControls(options: $strip) }
                                if publicationFormat == .cbz {
                                    Toggle("包含 ComicInfo.xml", isOn: $metadata)
                                        .help("记录作品标题和总页数，图片按输出顺序编号")
                                }
                                if publicationFormat == .pdf {
                                    Text("每页按输出尺寸合成图片，保留相框和遮挡，文字不可单独选取。")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if !toPlatform && canTranslate { languageControls }
                            if publicationFormat != .pdf {
                                StudioTabs(
                                    title: multiple && hasMovies && hasPhotos ? "图片" : "格式", options: choices,
                                    selection: $format, showsTitle: true
                                ) { $0.rawValue }
                                if format == .jpeg { ValueRow("质量", $quality, 10...100, unit: "%") }
                            }
                            if !joined || strip.mode != .custom { sizeAndOrder }
                            Divider()
                            Text("相框").font(.headline)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                                ForEach(0..<FrameDesign.names.count, id: \.self) { i in
                                    Button {
                                        design.style = i
                                        if i == 4 { design.twoTone = true }
                                    } label: {
                                        Text(FrameDesign.names[i]).frame(maxWidth: .infinity).padding(.vertical, 7)
                                            .background(
                                                i == design.style
                                                    ? Color.primary.opacity(0.15) : .secondary.opacity(0.09),
                                                in: RoundedRectangle(cornerRadius: 6))
                                    }.buttonStyle(PressStyle(hover: .tile(6)))
                                        .studioAnimation(value: i == design.style)
                                        .accessibilityAddTraits(i == design.style ? .isSelected : [])
                                }
                            }
                            if design.active {
                                TintRow("相框颜色", $design.color)
                                if design.style != 0 {
                                    Toggle("双色边框", isOn: $design.twoTone).studioHover()
                                    if design.twoTone { TintRow("第二种颜色", $design.accent) }
                                }
                                Toggle("保持画布尺寸", isOn: $design.keepSize).studioHover()
                            }
                            Divider()
                            Text("题注").font(.headline)
                            TextField("添加可选题注", text: $design.caption, axis: .vertical).lineLimit(1...3).textFieldStyle(
                                .roundedBorder)
                            if !design.caption.isEmpty {
                                StudioTabs(title: "位置", options: [true, false], selection: $design.top, showsTitle: true) {
                                    $0 ? "上方" : "下方"
                                }
                                Picker("字体", selection: $design.face) {
                                    if !fonts.families.contains(design.face) { Text(design.face).tag(design.face) }
                                    ForEach(fonts.families, id: \.self) { f in Text(f).tag(f) }
                                }.studioHover()
                                ValueRow("大小", $design.fontSize, 4...30)
                                Toggle("自动选择文字颜色", isOn: $design.autoColor).studioHover()
                                if !design.autoColor { TintRow("文字颜色", $design.captionColor) }
                            }
                            if !toPlatform {
                                Divider()
                                destinationFields
                            }
                        }.padding(5).studioAnimation(StudioMotion.change, value: visibleOptions)
                    }.studioScrollFade()
                }.frame(width: 324)
            }.disabled(progress != nil || checking)
            if !error.isEmpty || !previewError.isEmpty {
                Text(error.isEmpty ? previewError : error).foregroundStyle(.red).lineLimit(3)
            }
            HStack {
                if let transferPhase {
                    ProgressView().controlSize(.small)
                    Text(transferPhase)
                    Spacer()
                    Button("停止等待") { task?.cancel() }
                        .help("如果图片已交给平台，停止等待不会撤销上传。")
                } else if let progress {
                    ProgressView(value: progress)
                    Text("\(Int(progress*100))%").monospacedDigit()
                    Button("取消导出") { task?.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    if let platformIssue {
                        Text(platformIssue).foregroundStyle(.orange)
                    } else if toPlatform {
                        Label("将导入\(selectedSites.map(\.title).joined(separator: "、"))，请在网页核对并点击发布。", systemImage: "arrow.up.forward.app")
                            .foregroundStyle(.secondary)
                    } else if useEnglish {
                        Label(needsReview ? "请更新英文副本后再导出" : "英文副本 · 中文原稿不变",
                              systemImage: "globe").foregroundStyle(.secondary)
                    } else if movie && format != .movie && !multiple {
                        Text("将导出当前视频帧").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("取消") {
                        preflight?.cancel()
                        studio.sheet = nil
                    }.keyboardShortcut(.cancelAction)
                    Button(
                        actionTitle,
                        action: checkAndSave
                    )
                    .studioButtons(.borderedProminent)
                    .disabled(invalid).keyboardShortcut(.defaultAction)
                }
            }.studioAnimation(value: progress == nil)
        }
        .padding(23).frame(width: 860, height: 590).background(Color(nsColor: .windowBackgroundColor))
        .interactiveDismissDisabled(progress != nil)
        .onDisappear { preflight?.cancel() }
        .sheet(isPresented: $editingOrder) {
            ExportOrderSheet(studio: studio, plan: plan) { next in
                plan = next
                rangeText = next.numbers(in: studio.publication)
                rangeError = ""
            }
        }
        .sheet(item: $languageReview) { model in
            EnglishReview(model: model) { result in
                english = result
                if toPlatform {
                    if result != nil { englishSites.formUnion(pendingSites); originalPreview = false }
                } else { wantsEnglish = result != nil }
                preview = nil
                previewNonce += 1
                previewError = ""
                error = ""
                if let i = plan.orderedIDs.firstIndex(of: model.page.id) { plan.preview(i) }
            }
        }
        .sheet(isPresented: $reviewing, onDismiss: {
            if let page = reviewPage { reviewPage = nil; translationReview(page: page) }
        }) {
            ExportWarningsSheet(issues: warnings, locate: locate, proceed: save)
        }
        .onChange(of: toPlatform) { _, enabled in
            error = ""
            if enabled { layout = .images }
            if enabled && !multiple && format == .movie { format = .png }
        }
        .onChange(of: format) { error = "" }
        .onChange(of: layout) { error = "" }
        .onChange(of: plan.orderedIDs) { _, _ in
            error = ""
            previewError = ""
            if !canPublish || (layout == .strip && !canJoin) { layout = .images }
            if !choices.contains(format) { format = choices.first ?? .png }
            if !multiple, let page = selected.first {
                if movie && !toPlatform { format = .movie }
                singleName = BatchExport.safeName(page.title)
                design.keepSize = page.artwork.page?.split == true
            }
        }
        .task(id: PreviewKey(page: plan.previewID, style: design, catalog: fonts.version, nonce: previewNonce,
                             strip: joined ? strip : nil, pages: (joined || useEnglish) ? plan.orderedIDs : [],
                             format: format, english: previewEnglish, needsReview: needsReview)) {
            await updatePreview()
        }
    }

    private func updatePreview() async {
        guard !needsReview, let page = (previewEnglish ? outputPages : selected).first(where: { $0.id == plan.previewID }) else {
            preview = nil
            previewError = ""
            return
        }
        let style = previewEnglish ? outputDesign : design
        if joined {
            let request = strip, pages = outputPages, provider = studio.provider, active = studio.sources
            let numbers = studio.publication.pageNumbers, chosen = format
            do {
                try await Task.sleep(for: .milliseconds(120))
                let task = Task.detached(priority: .userInitiated) {
                    try await request.render(pages, numbers: numbers, provider: provider, style: style,
                                             format: chosen, preview: true, active: active)
                }
                let image = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
                try Task.checkCancellation()
                preview = (image, style.style, page.id)
                previewError = ""
            } catch {
                if !Task.isCancelled { preview = nil; previewError = error.localizedDescription }
            }
            return
        }
        let number = studio.publication.pageNumbers[page.id] ?? 1
        let playhead = studio.recordedFrame(for: page.id)
        if preview != nil { try? await Task.sleep(for: .milliseconds(55)) }
        guard !Task.isCancelled else { return }
        do {
            let render = try await studio.provider.renderer(page, number: number, playhead: playhead, preview: true, active: studio.sources)
            try Task.checkCancellation()
            let img = try await Task.detached { try style.render(render, maxEdge: 940) }.value
            guard !Task.isCancelled, plan.previewID == page.id else { return }
            preview = (img, style.style, page.id)
            previewError = ""
        } catch {
            if !Task.isCancelled { preview = nil; previewError = error.localizedDescription }
        }
    }

    private func refreshPlan() {
        let existing = Set(studio.publication.pages.map(\.id))
        let retained = plan.orderedIDs.filter(existing.contains)
        let ids = plan.scope == .all ? studio.publication.pages.map(\.id) : retained
        plan = ExportPlan(scope: plan.scope, orderedIDs: ids, revision: studio.revision)
        rangeText = plan.numbers(in: studio.publication)
        rangeError = ""
        previewNonce += 1
    }
    private func parseRange(_ value: String) {
        rangeText = value
        do {
            plan.replace(try ExportPlan.parse(value, in: studio.publication))
            rangeError = ""
        } catch {
            plan.replace([])
            rangeError = error.localizedDescription
        }
    }
    private var scopeControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            StudioTabs(
                title: "范围", options: ExportScope.allCases,
                selection: Binding(
                    get: { plan.scope },
                    set: { scope in
                        plan.scope = scope
                        rangeError = ""
                        switch scope {
                        case .current: plan.replace([studio.currentPage.id])
                        case .all: plan.replace(studio.publication.pages.map(\.id))
                        case .specified: parseRange(rangeText)
                }
                    }), showsTitle: true
            ) { $0 == .all ? "全部 \(studio.pageCount) 页" : $0.rawValue }
            if plan.scope == .specified {
                HStack {
                    Text("页码").frame(width: 44, alignment: .leading)
                    TextField("2,5-7,10", text: Binding(get: { rangeText }, set: { parseRange($0) }))
                        .textFieldStyle(.roundedBorder).accessibilityLabel("指定页码")
                    Text("已选 \(plan.count) 页").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                if !rangeError.isEmpty {
                    Text(rangeError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            if plan.scope != .current {
                HStack {
                    let order = plan.numbers(in: studio.publication, separator: " → ")
                    Text(order.isEmpty ? "尚未选择" : order).font(.callout.monospacedDigit())
                        .lineLimit(1).truncationMode(.middle).help(order)
                    Spacer(minLength: 4)
                    Button("勾选与排序…") { editingOrder = true }.controlSize(.small)
                }
                if plan.count > 1 {
                    Button("恢复工程顺序") {
                        plan.restoreOrder(in: studio.publication)
                        rangeText = plan.numbers(in: studio.publication)
                    }.buttonStyle(.link).font(.caption)
                }
            }
        }
    }

    private var sizeAndOrder: some View {
        HStack(spacing: 8) {
            Text("尺寸").frame(width: 44, alignment: .leading)
            Picker("尺寸", selection: $design.factor) {
                Text("小 · 35%").tag(CGFloat(0.35))
                Text("中 · 60%").tag(CGFloat(0.6))
                Text("大 · 80%").tag(CGFloat(0.8))
                Text("原尺寸").tag(CGFloat(1))
            }.labelsHidden().fixedSize().studioHover()
            if multiple && hasMovies && hasPhotos {
                Text("视频页为 MP4").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var destinationFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            if separateFiles {
                StudioTabs(title: "命名", options: [false, true], selection: $usePageNames, showsTitle: true) {
                    $0 ? "保留页名" : "名称 + 序号"
                }
            }
            HStack(spacing: 8) {
                let label = separateFiles && usePageNames ? "文件夹" : "文件名"
                Text(label).frame(width: 44, alignment: .leading)
                TextField(label, text: multiple ? $seriesName : $singleName)
                    .textFieldStyle(.roundedBorder).accessibilityLabel(label)
                if useEnglish { Text(languageSuffix).foregroundStyle(.secondary).monospaced() }
                if !separateFiles { Text("." + fileExtension).foregroundStyle(.secondary).monospaced() }
            }
            HStack(spacing: 8) {
                Text("保存到").frame(width: 44, alignment: .leading)
                TextField("导出文件夹", text: $directory)
                    .textFieldStyle(.roundedBorder).truncationMode(.middle).help(directory)
                    .accessibilityLabel("保存到")
                Button("选择…", action: chooseDirectory).help("选择导出文件夹")
            }
            if separateFiles, let first = selected.first, let name = try? ExportDestination.stem(seriesName) {
                let stem = name + languageSuffix
                let file = BatchExport.filename(
                    first, number: 1, count: plan.count,
                    prefix: usePageNames ? nil : stem, format: format)
                Label(stem + "/" + file, systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle).help(stem + "/" + file)
                    .font(.caption).foregroundStyle(.secondary)
                if hasMovies { Text("视频页导出为 MP4。").foregroundStyle(.secondary).font(.caption) }
            }
        }
    }

    private var coverPicker: some View {
        HStack(spacing: 8) {
            Text("作品封面").font(.headline)
            if let cover {
                Image(decorative: cover.preview, scale: 1).resizable().scaledToFit()
                    .frame(width: 36, height: 44).help(cover.name)
                Text(verbatim: cover.name).lineLimit(1).truncationMode(.middle).font(.caption)
            } else {
                Text("默认使用导出首图").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(cover == nil ? "选择图片…" : "更换…", action: chooseCover)
            if cover != nil {
                Button("恢复默认") { cover = nil }
            }
        }
        .controlSize(.small)
        .disabled(loadingCover)
    }

    private func chooseCover() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .webP, .heic]
        panel.prompt = "选择封面"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadingCover = true
        error = ""
        Task {
            defer { loadingCover = false }
            do {
                cover = try await Task.detached(priority: .userInitiated) { try CreatorCover(url) }.value
            } catch let failure {
                error = "无法读取封面，已保留原选择。请更换图片。\n" + failure.localizedDescription
            }
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "选择文件夹"
        panel.directoryURL = URL(fileURLWithPath: (directory as NSString).expandingTildeInPath, isDirectory: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        directory = folder.path
        error = ""
    }

    private func checkAndSave() {
        guard !invalid, progress == nil else { return }
        checking = true
        let snapshot = studio.publication, revision = studio.revision, request = plan
        let inventory = fonts.inventory
        preflight?.cancel()
        preflight = Task {
            do {
                let selected = try outputSnapshot(in: snapshot, revision: revision)
                let original = mixed ? try request.resolve(in: snapshot, revision: revision) : nil
                let current = inventory.ready ? inventory : await Task.detached { FontInventory.read() }.value
                guard !Task.isCancelled else { return }
                if !fonts.inventory.ready { fonts.install(current) }
                let found = await Task.detached(priority: .userInitiated) {
                    let primary = ExportWarning.scan(selected, numbers: snapshot.pageNumbers, fonts: current)
                    guard let original else { return primary }
                    let other = ExportWarning.scan(original, numbers: snapshot.pageNumbers, fonts: current)
                    return primary.map { $0.labeled("英文", original: false) }
                        + other.map { $0.labeled("原文", original: true) }
                }.value
                checking = false
                guard !Task.isCancelled, case .export = studio.sheet, request == plan, revision == studio.revision
                else { return }
                if fonts.inventory != current { error = "字体目录已变化，请重新检查。"; return }
                if found.isEmpty { save() } else { warnings = found; reviewing = true }
            } catch {
                checking = false
                self.error = error.localizedDescription
            }
        }
    }

    private func locate(_ issue: ExportWarning) {
        if useEnglish && !issue.isOriginal { reviewPage = issue.page; return }
        guard let index = studio.publication.pages.firstIndex(where: { $0.id == issue.page }) else { return }
        studio.sheet = nil
        studio.goToPage(index)
        guard studio.currentPage.id == issue.page, let item = studio.doc.element(.layer(issue.layer)) else { return }
        studio.editingGroup = studio.doc.group(containing: item.id)?.id
        studio.select(.layer(item.id))
        if let target = studio.textTarget(issue.lobe) {
            studio.setTextSelection(target, range: NSRange(location: 0, length: 0))
        }
        studio.tab(studio.selectionLocked ? .layers : .type)
        studio.canvas?.reveal(item.bounds)
    }

    private func save() {
        guard case .export = studio.sheet, progress == nil, !invalid else { return }
        let pages: Publication
        do { pages = try outputSnapshot(in: studio.publication, revision: studio.revision) } catch {
            self.error = error.localizedDescription; return
        }
        let combined = joined ? strip : nil
        let publication = publicationFormat.map {
            PublicationExport(format: $0, images: format, quality: quality / 100, includeMetadata: metadata)
        }
        let batch = pages.multi && combined == nil && publication == nil
        let numbers = studio.publication.pageNumbers
        let provider = studio.provider
        let active = studio.sources
        let first = pages.pages[0]
        let number = numbers[first.id] ?? 1
        let playhead = studio.recordedFrame(for: first.id)
        let style = outputDesign
        let chosen = format
        let q = quality / 100
        if toPlatform {
            guard platformIssue == nil else { return }
            #if DEBUG
            if DebugTour.active {
                error = "界面测试不向平台上传图片。"
                return
            }
            #endif
            let alternate: CreatorExport.Original?
            if mixed {
                guard let site = platforms.subtracting(translatedSites).first,
                      let source = try? plan.resolve(in: studio.publication, revision: studio.revision) else {
                    error = "请重新确认平台和选页。"
                    return
                }
                alternate = .init(site: site, pages: source, style: design)
            } else { alternate = nil }
            let job = CreatorExport(platforms: platforms, count: batch ? pages.pages.count : 1, format: chosen, post: post, cover: cover)
            runExport {
                defer { job.remove() }
                let worker = Task.detached(priority: .userInitiated) {
                    let render =
                        batch
                        ? Renderer(doc: first.artwork, sources: active)
                        : try await provider.renderer(first, number: number, playhead: playhead, preview: false, active: active)
                    try await job.prepare(
                        current: render, batch: batch ? pages : nil, style: style, quality: q,
                        provider: batch ? provider : nil, pageNumbers: numbers, singlePage: first, alternate: alternate
                    ) { value in
                        await MainActor.run { progress = value }
                    }
                }
                try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                var completed = Set<CreatorPlatform>()
                do {
                    try await job.send(phase: { transferPhase = $0 }, confirmed: { completed.insert($0) })
                } catch {
                    platforms.subtract(completed)
                    throw error
                }
                studio.status = "已将 \(job.count) 张图片导入\(job.names)，请在网页核对后发布"
            }
            return
        }
        let destination: ExportDestination
        do {
            var name = pages.multi ? seriesName : singleName
            if useEnglish { name = try ExportDestination.stem(name) + languageSuffix }
            destination = try ExportDestination(name: name, directory: directory)
        } catch {
            self.error = error.localizedDescription
            return
        }
        let prefix = usePageNames ? nil : destination.stem
        let target = publication.map { destination.bookURL($0.format) } ?? destination.file(format)
        let replace = !batch && FileManager.default.fileExists(atPath: target.path)
        if replace {
            guard (try? target.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
                error = "已有同名文件夹或链接，请更换文件名。"
                return
            }
            guard studio.confirm("替换“\(target.lastPathComponent)”？", "该位置已有同名文件。替换后将无法恢复原内容。", action: "替换")
            else { return }
        }
        runExport {
            let worker = Task.detached(priority: .userInitiated) {
                if let publication {
                    return try await publication.write(pages.pages, numbers: numbers, provider: provider,
                        style: style, destination: destination, replace: replace, active: active) { value in
                        await MainActor.run { progress = value }
                    }
                }
                if let combined {
                    return try await combined.write(pages.pages, numbers: numbers, provider: provider, style: style,
                        format: chosen, quality: q, destination: destination, replace: replace, active: active) { value in
                        await MainActor.run { progress = value }
                    }
                }
                if batch {
                    return try await BatchExport.write(
                        pages, sources: active, style: style, format: chosen, quality: q,
                        title: destination.stem,
                        into: destination.folder, filenamePrefix: prefix, provider: provider, pageNumbers: numbers
                    ) { value in
                        await MainActor.run { progress = value }
                    }
                }
                let render = try await provider.renderer(first, number: number, playhead: playhead, preview: false, active: active)
                return try await destination.write(
                    renderer: render, style: style, format: chosen, quality: q, replace: replace
                ) { value in await MainActor.run { progress = value } }
            }
            let result = try await withTaskCancellationHandler(
                operation: { try await worker.value }, onCancel: { worker.cancel() })
            studio.status = batch ? "已导出 \(pages.pages.count) 页" : "已导出 " + result.lastPathComponent
            #if DEBUG
                if DebugTour.active { return }
            #endif
            UserDefaults.standard.set(destination.folder.path, forKey: ExportDestination.folderKey)
            NSWorkspace.shared.activateFileViewerSelecting([result])
        }
    }

    private func runExport(_ operation: @escaping @MainActor () async throws -> Void) {
        progress = 0
        error = ""
        studio.busy = "正在导出…"
        task = Task {
            do {
                try await operation()
                studio.sheet = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
                else if transferPhase != nil { self.error = "已停止等待。请在 浏览器中确认是否已上传，再决定是否重试。" }
            }
            studio.busy = nil
            transferPhase = nil
            progress = nil
            task = nil
        }
    }
}

/// Ephemeral fields shared by the selected image destinations only.
private struct CreatorPostFields: View {
    @Binding var post: CreatorPost
    @State private var editingDescription = false
    let sites: Set<CreatorPlatform>
    @Environment(\.studioReduceMotion) private var reduced
    private var countedSite: CreatorPlatform { sites.contains(.kuaishou) ? .kuaishou : .douyin }
    private var layoutHint: String {
        if sites.count > 1 { return "抖音分栏 · 快手合并计数" }
        return sites.contains(.kuaishou) ? "标题放在首行，合并计数" : ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("作品标题").font(.headline)
                TextField("选填", text: $post.title)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("作品标题")
                if sites.contains(.douyin) { counter(post.title.utf16.count, 20) }
            }
            HStack {
                Text("作品描述").font(.headline)
                if !layoutHint.isEmpty { Text(layoutHint).foregroundStyle(.secondary).font(.caption) }
                Spacer(minLength: 2)
                counter(post.descriptionCount(for: countedSite), countedSite.descriptionLimit)
            }
            TopicEditor(text: $post.text, focused: $editingDescription)
                .frame(height: 74)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(
                    editingDescription ? Color.accentColor : Color.primary.opacity(0.14),
                    lineWidth: editingDescription ? 1.5 : 1).allowsHitTesting(false))
            VStack(spacing: 0) {
                Toggle(isOn: Binding(
                    get: { post.scheduledAt != nil },
                    set: { enabled in
                        withAnimation(reduced ? nil : .easeInOut(duration: 0.24)) {
                            post.scheduledAt = enabled ? CreatorPost.minute(Date().addingTimeInterval(10800)) : nil
                        }
                    }
                )) { Text("定时发布").font(.headline).frame(maxWidth: .infinity, alignment: .leading) }
                    .toggleStyle(.switch).controlSize(.small)
                VStack(spacing: 0) {
                    if let instant = post.scheduledAt {
                        VStack(alignment: .leading, spacing: 8) {
                            CreatorSchedulePicker(instant: instant, douyin: sites.contains(.douyin)) { post.scheduledAt = $0 }
                            Text(sites.contains(.douyin) ? "本地时间 · 抖音支持 2 小时后至 14 天内" : "按 Mac 本地时间预填")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.top, 8)
                        .transition(reduced ? .identity : .offset(y: -12).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .clipped()
            }
        }
    }

    private func counter(_ count: Int, _ limit: Int) -> some View {
        Text("\(count)/\(limit)").monospacedDigit().font(.caption)
            .foregroundStyle(count > limit ? Color.red : Color.secondary)
    }
}
