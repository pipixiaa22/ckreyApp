import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CollagePreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var style: PageStyle
    var layout: Layout
}
enum Preferences {
    static func read<T: Decodable>(_ key: String) -> T? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    static func write<T: Encodable>(_ key: String, _ value: T) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
    static var bubble: Balloon? {
        get {
            guard let stored: Balloon = read("bubble-default"), stored.valid else { return nil }
            return stored
        }
        set { write("bubble-default", newValue) }
    }
    static var presets: [CollagePreset] {
        get { read("collage-presets") ?? [] }
        set { write("collage-presets", newValue) }
    }
    static var defaultID: String {
        get { UserDefaults.standard.string(forKey: "collage-default") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "collage-default") }
    }
}

extension Studio {
    func pick(_ target: Destination = .primary, projectOnly: Bool = false) {
        let panel = NSOpenPanel()
        let projects = [UTType(filenameExtension: "sbe") ?? .data]
        let movies = movieExtensions.compactMap { UTType(filenameExtension: $0) }
        let images = imageExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = images + [.image]
        switch target {
        case .primary, .right, .overlay: panel.allowedContentTypes += movies + [.movie]
        default: break
        }
        if target == .primary { panel.allowedContentTypes += projects }
        if projectOnly { panel.allowedContentTypes = projects }
        switch target {
        case .primary, .appendPages:
            panel.allowsMultipleSelection = !projectOnly
            if !projectOnly {
                panel.message = editing && !acceptsInitialPages ? "可多选，每张图片会在当前项目末尾新增一页。" : "可多选，每张图片将在同一项目中独立编辑。"
                panel.prompt = editing && !acceptsInitialPages ? "添加页面" : "导入"
            }
        case .pair:
            panel.message = "按顺序选择两张图片"
            panel.allowsMultipleSelection = true
        case .panels:
            panel.message = "按分格顺序填充图片"
            panel.allowsMultipleSelection = true
        case .overlay: panel.allowsMultipleSelection = true
        default: break
        }
        guard panel.runModal() == .OK else { return }
        load(panel.urls, into: target)
    }
    func load(_ urls: [URL], into target: Destination = .primary) {
        guard let first = urls.first else { return }
        if urls.contains(where: { $0.pathExtension.lowercased() == "sbe" }) {
            guard urls.count == 1 else {
                warning = "请单独打开 .sbe 工程，多张图片可以一起导入。"
                return
            }
            openFile(first)
            return
        }
        if target == .pair && urls.count != 2 {
            warning = "请选择两张图片。"
            return
        }
        if case .panels(let index) = target, urls.count + index > (doc.page?.panels.count ?? 0) {
            warning = "图片数量超过剩余分格，请从第一个分格开始或增加格数。"
            return
        }
        if target == .primary || target == .appendPages {
            canvas?.focus()
            canvas?.finishText()
            endGroup()
        } else if urls.count > 1 {
            switch target {
            case .right, .inset:
                warning = "此处只接收一个素材。请通过“添加图片”批量加页。"
                return
            default: break
            }
        }
        let store = library.assets
        let ordered =
            (target == .primary || target == .appendPages)
            ? urls.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            } : urls
        let stills = ![Destination.primary, .overlay, .right].contains(target)
        player.stop()
        if ordered.count > 1 && (target == .primary || target == .appendPages) {
            let previous = acceptsInitialPages ? [] : publication.pages
            let version = revision
            run(
                "正在导入 \(ordered.count) 个素材…",
                work: {
                    let staged = try StagedPages(in: store)
                    try await staged.prepare(ordered, imagesOnly: stills, existing: previous)
                    return staged
                }
            ) { staged in
                guard self.revision == version, self.library.assets === store else {
                    self.warning = "导入期间项目已改变，请重试。"
                    return
                }
                do {
                    try store.accept(staged)
                    var first = staged.first
                    if let ref = staged.pages.first?.artwork.base?.ref, var source = first {
                        let key = try ResourceKey(store.url(ref), .editing)
                        source.version = key.cacheID
                        store.decoded.remember(source, key: key)
                        first = source
                    }
                    self.appendPages(staged.pages, first: first)
                } catch { self.report(error) }
            }
            return
        }
        run(
            "正在导入 \(urls.count) 个素材…",
            work: {
                var results = [Prepared]()
                for url in ordered {
                    try Task.checkCancellation()
                    results.append(try await MediaImport.load(url, into: store, imagesOnly: stills))
                }
                return results
            }
        ) { self.install($0, into: target) }
    }
    func install(_ items: [Prepared], into target: Destination) {
        guard let first = items.first else { return }
        if target == .primary || target == .appendPages {
            appendPages(items)
            return
        }
        for item in items {
            if let ref = item.media.ref { sources.values[ref] = item.source }
        }
        switch target {
        case .primary, .appendPages: return
        case .right:
            guard doc.base != nil else { return }
            change("替换右侧素材") {
                if $0.dual == nil { $0.dual = Dual() }
                var right = first.media
                right.size = right.size.scaled(
                    ($0.base?.media.size.height ?? right.size.height) / max(1, right.size.height))
                $0.dual?.right = Element(.media(right), z: -1)
                $0.fitMedia()
            }
            select(.right)
            fit()
        case .overlay:
            var last: UUID?
            change("添加图层") { d in
                for item in items {
                    var media = item.media
                    media.size = media.size.scaled(min(1, media.size.fit(d.rect.size) * 0.56))
                    let pos = CGRect(center: d.rect.center, size: media.size).origin
                    let e = Element(.media(media), at: pos)
                    last = e.id
                    d.layers.append(e)
                }
                d.reorder()
            }
            if let id = last { select(.layer(id), openTab: inspector != .layers) }
        case .inset(let id):
            guard let ref = first.media.image else { return }
            change("嵌入图片") { d in
                if let i = d.layers.firstIndex(where: { $0.id == id && $0.kind == .bubble }) {
                    d.layers[i].bubble.inset = ref
                }
            }
            tab(.effects)
        case .pair, .panels:
            let i: Int
            if case .panels(let start) = target { i = start } else { i = 0 }
            editPage("导入分格图片", rebuild: false) { page in
                for (n, item) in items.enumerated() where page.panels.indices.contains(i + n) {
                    page.panels[i + n].replace(item.media.image)
                }
            }
            select(.panel(i), openTab: false)
            tab(.page)
        }
        player.reload(self)
    }
    func applyCrop(_ box: CGRect?, turns: Int) {
        guard let base = doc.base, let image = sources[base.media.image] else { return }
        let store = library.assets
        let area = doc.rect
        run(
            "正在处理图片…",
            work: {
                let rotated = try image.turned(turns)
                let crop = box ?? CGRect(origin: .zero, size: rotated.size)
                guard let result = rotated.cropping(to: crop.integral) else { throw StudioError("裁剪区域无效") }
                return try MediaImport.prepare(result, name: base.media.name, store: store)
            }
        ) { item in
            if let ref = item.media.image { self.sources.values[ref] = item.source }
            self.change("裁剪与旋转") { d in
                var e = base
                e.media.image = item.media.image
                e.media.size = item.media.size
                e.pose.pos = .zero
                d.base = e
                d.fitMedia()
                let shift = box?.origin ?? .zero
                for index in d.layers.indices {
                    var p = d.layers[index].pose.pos - base.pose.pos
                    var size = base.media.size
                    for _ in 0..<((turns % 4 + 4) % 4) {
                        p = CGPoint(x: size.height - p.y, y: p.x)
                        size = CGSize(width: size.height, height: size.width)
                    }
                    d.layers[index].pose.pos = p - shift
                    if d.layers[index].kind == .lines {
                        var fx = d.layers[index].lines
                        fx.frame = d.rect
                        fx.focus = d.rect.relative(
                            .init(x: (fx.focus.x - area.minX) / area.width, y: (fx.focus.y - area.minY) / area.height))
                        d.layers[index].pose.pos = .zero
                        d.layers[index].lines = fx
                    }
                }
            }
            self.select(.base)
            self.fit()
        }
    }
    var canCrop: Bool {
        doc.base?.media.image != nil && doc.page == nil && doc.lockedIDs.isEmpty
            && !loadingPage && resourceProblem == nil
    }
    func pageMode(_ manga: Bool) {
        if doc.page?.manga == manga {
            if doc.base == nil, doc.page?.panels.contains(where: { $0.image != nil }) == true,
                !confirm("退出当前版式？", "画布将移除分格及其中的图片。你可以撤销此操作。", action: "退出版式")
            {
                return
            }
            change("退出页面") {
                let hidden = $0.page?.hiddenSourceIDs
                $0.page = nil
                if $0.base != nil { $0.base?.pose.visible = true }
                for i in $0.layers.indices where $0.layers[i].kind == .media {
                    if hidden?.contains($0.layers[i].id) ?? true { $0.layers[i].pose.visible = true }
                }
                $0.layers.removeAll {
                    ($0.kind == .lines && $0.lines.panel != nil) || ($0.kind == .redaction && $0.mask.panel != nil)
                }
                $0.fitMedia()
            }
            activePanel = nil
            select(.none)
            fit()
            player.reload(self)
            return
        }
        var p = Page(manga: manga)
        if !manga, let preset = Preferences.presets.first(where: { $0.id.uuidString == Preferences.defaultID }) {
            p.style = preset.style
            p.layout = preset.layout
            p.rebuild()
        }
        if let old = doc.page {
            let loaded = old.panels.filter { $0.image != nil }
            guard !manga || loaded.count <= 8 else {
                warning = "漫画最多容纳八张图片，请先移除一张图片。"
                return
            }
            p.panels = old.panels
            p.hiddenSourceIDs = old.hiddenSourceIDs
            p.rebuild()
        } else {
            let media = doc.elements.filter { $0.kind == .media && $0.pose.visible }
            let capacity = manga ? 8 : 9
            guard media.count <= capacity else {
                warning = "此版式最多可放入 \(capacity) 张图片。请先隐藏多余图层。"
                return
            }
            if media.count > p.panels.count {
                if manga {
                    p.layout.panel_count = Layout.counts.first { $0 >= media.count } ?? 8
                } else {
                    p.layout.photo_count = media.count
                }
                p.rebuild()
            }
            for (i, e) in media.enumerated() {
                var ref = e.media.image
                if e.media.video != nil, let still = player.frames[e.id] ?? sources[e.ref] {
                    do {
                        let item = try MediaImport.prepare(still, name: "视频画面", store: library.assets)
                        ref = item.media.image
                        if let ref { sources.values[ref] = item.source }
                    } catch {
                        report(error)
                        return
                    }
                }
                p.panels[i].replace(ref)
                p.panels[i].adjustments = e.media.adjustments
            }
            p.hiddenSourceIDs = media.map(\.id)
        }
        player.stop()
        let entering = doc.page == nil
        change(manga ? "创建漫画" : "创建拼图") { d in
            if entering {
                d.base?.pose.visible = false
                for i in d.layers.indices where d.layers[i].kind == .media { d.layers[i].pose.visible = false }
            }
            d.dual = nil
            d.meme = nil
            d.updatePage(p)
        }
        select(.panel(0), openTab: false)
        tab(.page)
        fit()
        player.reload(self)
    }
    func toggleDual() {
        guard doc.base != nil && doc.page == nil else { return }
        change("双图模式") { d in
            d.dual = d.dual == nil ? Dual() : nil
            d.fitMedia()
        }
        select(.none)
        if doc.dual != nil { tab(.page) }
        fit()
        player.reload(self)
    }
    func toggleMeme() {
        guard doc.base != nil && doc.page == nil else { return }
        change("表情包模式") { d in
            d.meme = d.meme == nil ? ["上方文字", "下方文字"] : nil
            d.fitMedia()
        }
        select(doc.meme == nil ? .none : .meme(0))
        fit()
    }
    func addBubble(_ style: String? = nil, at location: CGPoint? = nil, type: Bool = false) {
        var b = bubbleShelf.makeBubble(style, in: doc.rect)
        Lettering.reflow(&b, canvas: doc.rect)
        var pos = location ?? doc.rect.center
        if b.style == "scrim" {
            pos.x = doc.rect.midX
            pos.y = doc.rect.maxY - b.rect.height / 2
        }
        if location == nil && b.style != "scrim" {
            let n = doc.layers.filter { $0.kind == .bubble }.count % 5
            pos = pos + CGPoint(x: CGFloat(n) * 14, y: CGFloat(n) * 14)
        }
        var e = Element(.bubble(b), at: pos)
        e.clamp(to: doc.rect)
        add(e, name: "添加" + b.label)
        // Only this creation path animates. Restored, duplicated and pasted
        // layers can have identical document deltas.
        if let inserted = current, inserted.id == e.id { canvas?.presentBubble(inserted) }
        if type || b.style == "info" || b.style == "text" {
            DispatchQueue.main.async { [weak self, id = e.id, page = currentPage.id, owner = project?.id] in
                guard let self, self.currentPage.id == page, self.project?.id == owner, self.selection == .layer(id)
                else { return }
                self.canvas?.startText(0)
            }
        }
    }
    func add(_ e: Element, name: String, openTab: Bool = true) {
        canvas?.finishText()
        if tool != .select { tool = .select }
        guard
            change(
                name,
                {
            $0.layers.append(e)
            $0.reorder()
                })
        else { return }
        select(.layer(e.id), openTab: openTab)
        if !showInspector { showInspector = true }
        canvas?.focus()
    }
    func addEffect(_ kind: String) {
        let index = activePanel
        let box: CGRect
        if let page = doc.page {
            guard let index, page.panels.indices.contains(index) else {
                warning = "请先选择一个分格。"
                return
            }
            box = page.panels[index].rect
        } else {
            box = doc.rect
        }
        if kind == "lines" {
            if let e = doc.layers.first(where: { $0.kind == .lines && $0.lines.panel == index }) {
                select(.layer(e.id))
                tab(.effects)
                return
            }
            var fx = SpeedLines()
            fx.frame = box
            fx.panel = index
            fx.focus = box.center
            fx.thickness = max(2, box.width / 90)
            add(Element(.lines(fx)), name: "添加速度线")
        } else {
            var m = MaskEffect()
            m.panel = index
            m.frame = box
            m.mode = kind
            m.rect = CGRect(center: .zero, size: CGSize(width: box.width * 0.3, height: box.height * 0.21))
            add(Element(.redaction(m), at: box.center), name: "添加遮挡")
        }
    }
    func deleteSelection() {
        if case .panel(let i) = selection, currentPanel != nil {
            editPage("清空分格", rebuild: false) { $0.panels[i].replace(nil) }
            tab(.page)
        } else if case .layer = selection, !selectionLocked {
            canvas?.finishText()
            let ids = Set(selectedIDs)
            if change(
                ids.count > 1 ? "删除多个图层" : "删除图层",
                { art in
                    art.layers.removeAll { ids.contains($0.id) }
                    art.reorder()
                })
            {
                select(.none, openTab: inspector != .layers)
                player.reload(self)
            }
        }
    }
    func duplicate(_ item: Element? = nil) {
        if item == nil && !selectedIDs.isEmpty {
            duplicateLayers(selectedIDs)
            return
        }
        guard var e = item ?? current else { return }
        e.id = UUID()
        if e.kind != .lines { e.pose.pos = e.pose.pos + CGPoint(x: 24, y: 24) }
        e.clamp(to: doc.rect)
        add(e, name: "复制图层", openTab: inspector != .layers)
        player.reload(self)
    }
    func flip(_ x: Bool) {
        edit("翻转") { e in
            if e.kind == .media {
                if x { e.media.flip_h.toggle() } else { e.media.flip_v.toggle() }
            } else if e.kind == .bubble || e.kind == .redaction {
                let center = e.bounds.center
                for i in (x ? [0, 1] : [2, 3]) { e.pose.matrix[i] *= -1 }
                e.pose.pos = e.pose.pos + (center - e.bounds.center)
            }
        }
    }
    var adjusted: Adjustments? {
        if let panel = currentPanel, panel.image != nil { return panel.settings }
        if let e = current, e.kind == .media, e.media.image != nil { return e.media.settings }
        return nil
    }
    func adjust(_ value: Adjustments, merge: String? = nil) {
        guard canEditOne, value.valid, let adjusted, value != adjusted else { return }
        if samplingWhite { samplingWhite = false }
        let target = selection
        func apply(_ d: inout Artwork) {
            if case .panel(let i) = target, let p = d.page, p.panels.indices.contains(i) {
                d.page?.panels[i].settings = value
            } else if var e = d.element(target), e.kind == .media, e.media.image != nil {
                e.media.settings = value
                d.replace(e)
            }
        }
        if inGesture && !scrollingPanel {
            var next = doc
            apply(&next)
            guard doc.permits(next) else { return }
            adjustedPreview.recipe = value
            previewInteraction(next)
        } else {
            change("调色与模糊", merge: merge, apply)
        }
    }
    func showAdjust() {
        if adjusted == nil {
            if let page = doc.page {
                if let i = activePanel, page.panels.indices.contains(i), page.panels[i].image != nil {
                    select(.panel(i))
                } else if let i = page.panels.firstIndex(where: { $0.image != nil }) {
                    select(.panel(i))
                }
            } else if doc.base?.media.image != nil {
                select(.base)
            } else if doc.dual?.right?.media.image != nil {
                select(.right)
            }
        }
        tab(.photo)
    }
    func syncAdjustments() {
        guard let a = adjusted else { return }
        let target = selection
        change("同步调色") { d in
            if var p = d.page {
                for i in p.panels.indices where p.panels[i].image != nil { p.panels[i].settings = a }
                d.page = p
            } else if target == .base, d.dual?.right?.media.image != nil {
                d.dual?.right?.media.settings = a
            } else if target == .right, d.base?.media.image != nil {
                d.base?.media.settings = a
            }
        }
    }
    func setStyle(_ style: String) {
        if current?.kind != .bubble {
            // The starred tile is also a shortcut to add the configured
            // default, including its tail. Existing balloons only change shape.
            addBubble(style == bubbleShelf.defaultChoice ? nil : style)
            return
        }
        let box = doc.rect
        edit("更改气泡样式") {
            $0.bubble.changeStyle(style, canvas: box)
            if style == "scrim" { $0.pose.pos.x = box.midX }
            $0.clamp(to: box)
        }
    }
    func showExport() {
        guard !doc.isEmpty else { return }
        canvas?.finishText()
        player.stop()
        sheet = .export
    }
}

extension Element {
    mutating func clamp(to r: CGRect) {
        guard kind == .bubble else { return }
        let b = bounds
        pose.pos.x += b.width > r.width ? r.midX - b.midX : b.minX.bounded(r.minX, r.maxX - b.width) - b.minX
        pose.pos.y += b.height > r.height ? r.midY - b.midY : b.minY.bounded(r.minY, r.maxY - b.height) - b.minY
    }
}
