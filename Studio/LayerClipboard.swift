import AppKit

/// Only a random handle goes to NSPasteboard. The payload stays in the
/// editor for the lifetime of this project, even if its source is deleted.
struct LayerPayload {
    static let type = NSPasteboard.PasteboardType("local.mangastudio.editor.layers")
    let token = UUID().uuidString
    let project: String
    let canvas: CGRect
    let layers: [Element]
    let groups: [LayerGroup]
    var references: Set<AssetRef> { Set(layers.compactMap(\.ref)) }

    init(project: String, doc: Artwork, ids: [UUID]) throws {
        let wanted = Set(ids)
        guard !wanted.isEmpty, wanted.count == ids.count, doc.rect.safe else { throw StudioError("请先选择普通图层。") }
        self.project = project
        canvas = doc.rect
        layers = doc.layers.filter { wanted.contains($0.id) }
        groups = doc.groups.filter { Set($0.members).isSubset(of: wanted) }
        guard layers.count == wanted.count else { throw StudioError("底图和固定栏不能作为普通图层复制。") }
    }

    func inserting(into doc: Artwork, panel: Int?, offset: CGFloat, samePageDuplicate: Bool = false) throws -> (
        art: Artwork, ids: [UUID]
    ) {
        guard doc.layers.count + layers.count <= 2000, doc.rect.safe else { throw StudioError("粘贴后将超过 2000 个图层。") }
        let bound = Set(
            layers.compactMap { layer -> Int? in
                switch layer.content {
                case .lines(let effect): effect.panel
                case .redaction(let effect): effect.panel
                default: nil
                }
            })
        if !samePageDuplicate && !bound.isEmpty {
            guard bound.count == 1, let panel, doc.page?.panels.indices.contains(panel) == true else {
                throw StudioError("请在目标页选择一个对应分格。来自不同分格的效果请分开复制。")
            }
        }
        let ratio = canvas.size.fit(doc.rect.size)
        let delta = CGPoint(x: offset, y: offset)
        var map = [UUID: UUID]()
        var items = layers.map { original -> Element in
            var copy = original
            copy.id = UUID()
            map[original.id] = copy.id
            // Scale the complete local-to-canvas transform, including the
            // translation in an imported affine matrix and rotation origin.
            copy.pose.matrix = original.pose.matrix.map { $0 * ratio }
            copy.pose.pos = doc.rect.center + (original.pose.pos - canvas.center) * ratio + delta
            if !samePageDuplicate, copy.kind == .lines, copy.lines.panel != nil { copy.lines.panel = panel }
            if !samePageDuplicate, copy.kind == .redaction, copy.mask.panel != nil { copy.mask.panel = panel }
            return copy
        }
        let box = items.reduce(CGRect.null) { result, item in
            var bounds = item.bounds
            if case .bubble(let b) = item.content, b.tailVisible {
                bounds = bounds.union(BalloonPaths.shared.outline(b).boundingBoxOfPath.applying(item.pose.transform))
            }
            return result.union(bounds)
        }
        func correction(_ low: CGFloat, _ high: CGFloat, _ min: CGFloat, _ max: CGFloat) -> CGFloat {
            if high - low > max - min { return (min + max - low - high) / 2 }
            if low < min { return min - low }
            if high > max { return max - high }
            return 0
        }
        let clamp = CGPoint(
            x: correction(box.minX, box.maxX, doc.rect.minX, doc.rect.maxX),
            y: correction(box.minY, box.maxY, doc.rect.minY, doc.rect.maxY))
        for i in items.indices { items[i].pose.pos = items[i].pose.pos + clamp }
        var result = doc
        result.layers.append(contentsOf: items)
        for group in groups {
            result.groups.append(
                LayerGroup(name: group.name, members: group.members.compactMap { map[$0] }, locked: group.locked))
        }
        result.reorder()
        try result.validate()
        return (result, items.map(\.id))
    }
}

extension Studio {
    @discardableResult
    func copyLayers(to board: NSPasteboard = .general) -> Bool {
        guard let project, !selectedIDs.isEmpty, sheet == nil, busy == nil else { return false }
        do {
            let payload = try LayerPayload(project: project.id, doc: doc, ids: selectedIDs)
            board.clearContents()
            guard board.setString(payload.token, forType: LayerPayload.type) else { throw StudioError("无法写入剪贴板。") }
            layerClipboard = payload
            pasteCounts.removeAll()
            pastePanels.removeAll()
            status = "已复制 \(payload.layers.count) 个图层"
            return true
        } catch { report(error); return false }
    }
    func pasteLayers(from board: NSPasteboard = .general) {
        guard busy == nil, sheet == nil, let payload = layerClipboard, project?.id == payload.project,
            board.string(forType: LayerPayload.type) == payload.token
        else {
            status = "请先在当前项目中复制图层。"
            return
        }
        canvas?.finishText()
        let count = pasteCounts[currentPage.id] ?? 0
        let page = currentPage.id
        let panel: Int? = if case .panel(let i) = selection { i } else { pastePanels[page] }
        let version = revision
        do {
            let result = try payload.inserting(into: doc, panel: panel, offset: 12 * CGFloat(count))
            var proposed = publication
            proposed.pages[pageIndex].artwork = result.art
            _ = try proposed.encoded()
            let target = proposed.pages[pageIndex], number = pageIndex + 1
            let resources = provider
            func apply(_ bank: ResourceSet?) {
                guard self.revision == version, self.project?.id == payload.project,
                    self.currentPage.id == page, self.layerClipboard?.token == payload.token,
                    board.string(forType: LayerPayload.type) == payload.token
                else {
                    self.status = "目标页已改变，未粘贴图层。"
                    return
                }
                if let bank { self.sources = bank }
                if self.change("粘贴图层", { $0 = result.art }) {
                    self.pasteCounts[page] = count + 1
                    self.pastePanels[page] = panel
                    self.editingGroup = nil
                    self.selectLayers(result.ids)
                    self.player.reload(self)
                    self.canvas?.focus()
                }
            }
            if payload.references.isEmpty {
                apply(nil)
            } else {
                run(
                    "正在检查粘贴素材…",
                    work: {
                        try await resources.resources(for: target, number: number, purpose: .editing)
                    }
                ) { apply($0) }
            }
        } catch { report(error) }
    }
    func duplicateLayers(_ ids: [UUID]) {
        guard let project, !ids.isEmpty else { return }
        do {
            let payload = try LayerPayload(project: project.id, doc: doc, ids: ids)
            let result = try payload.inserting(into: doc, panel: nil, offset: 24, samePageDuplicate: true)
            if change("复制图层", { $0 = result.art }) {
                editingGroup = nil
                selectLayers(result.ids, openTab: inspector != .layers)
                player.reload(self)
            }
        } catch { report(error) }
    }
}

extension StudioCanvas {
    // These selectors participate in AppKit's normal first-responder chain.
    // Text fields, IME composition and search own their own pasteboards.
    @objc func copy(_ sender: Any?) { studio.copyLayers(to: sender as? NSPasteboard ?? .general) }
    @objc func paste(_ sender: Any?) { studio.pasteLayers(from: sender as? NSPasteboard ?? .general) }
}
