import AppKit

extension Checks {
    @MainActor static func clipboardAssets(_ root: URL) async throws {
        let library = try Library(root: root.appendingPathComponent("mixed-clipboard"))
        let model = Studio(library: library)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let picture = try Raster.make(CGSize(width: 220, height: 180)) {
            $0.fill(CGRect(x: 0, y: 0, width: 220, height: 180), color: "#dcc130".ink)
        }
        let photo = try MediaImport.prepare(picture, name: "测试照片", store: library.assets)
        var source = Artwork(), blank = Artwork()
        source.rect = CGRect(x: 0, y: 0, width: 1280, height: 720)
        blank.rect = CGRect(x: 0, y: 0, width: 720, height: 1280)
        var page = Artwork()
        page.updatePage(Page(manga: true))
        let panel = page.page!.panels[0]
        var fx = SpeedLines()
        fx.frame = panel.rect
        fx.focus = panel.rect.center
        fx.panel = 0
        page.layers = [Element(.lines(fx))]
        var media = photo.media
        media.settings = .init(darken: 15, contrast: 17, exposure: 6)
        var e = Element(.media(media), at: .init(x: 220, y: 300))
        e.pose.visible = false
        e.pose.rotation = 17
        e.pose.scale = 0.9
        e.pose.origin = CGPoint(x: 10, y: 15)
        e.pose.matrix = [1, 0.12, -0.1, 1, 6, 11]
        source.layers = [e]
        let file = root.appendingPathComponent("test.mp4")
        if FileManager.default.fileExists(atPath: file.path) {
            var video = try await MediaImport.load(file, into: library.assets).media
            video.trim = [1, 30]
            video.cuts = [[11, 14]]
            video.reverse = true
            source.layers.append(Element(.media(video), at: .init(x: 615, y: 140)))
        }
        var text = Balloon.make(style: "text", canvas: source.rect)
        text.setText("局部颜色")
        text.styleText(NSRange(location: 0, length: 2), lobe: 0) {
            $0.bold = true; $0.color = "#ffcc0044"
        }
        text.inset = photo.media.image
        source.layers.append(Element(.bubble(text), at: source.rect.center))
        for kind in ["blur", "pixelate"] {
            var effect = MaskEffect()
            effect.frame = source.rect
            effect.mode = kind
            effect.rect = CGRect(x: -40, y: -30, width: 80, height: 60)
            source.layers.append(Element(.redaction(effect), at: source.rect.center))
        }
        source.reorder()
        let ids = source.layers.map(\.id)
        source.groups = [LayerGroup(members: ids)]
        let book = Publication(pages: [source, blank, page].map(PublicationPage.init))
        let item = Project(name: "多媒体剪贴板")
        model.enter(item, book, try await MediaImport.open(book, store: library.assets))
        model.select(.layer(ids[0]))
        try check(model.copyLayers(to: board))
        model.deleteSelection()
        try check(model.doc.layers.isEmpty && model.sources.values.isEmpty)
        model.goToPage(1)
        guard let ref = photo.media.ref else { throw StudioError("照片引用缺失") }
        let path = try library.assets.url(ref)
        let offline = root.appendingPathComponent("临时离线")
        try FileManager.default.moveItem(at: path, to: offline)
        @MainActor func ready() async throws {
            for _ in 0..<500 where model.busy != nil { try await Task.sleep(for: .milliseconds(10)) }
            try check(model.busy == nil)
        }
        model.pasteLayers(from: board)
        try await settled(model)
        try await ready()
        try check(model.warning != nil && model.doc == blank && model.selectedIDs.isEmpty)
        model.warning = nil
        try FileManager.default.moveItem(at: offline, to: path)
        model.pasteLayers(from: board)
        try await settled(model)
        try await ready()
        let inserted = model.doc
        try check(inserted.layers.map(\.content) == source.layers.map(\.content) && !inserted.layers[0].pose.visible)
        try check(inserted.refs == source.refs && Set(model.sources.values.keys) == source.refs)
        try check(
            inserted.groups.first?.members == inserted.layers.map(\.id) && Set(ids).isDisjoint(with: model.selectedIDs))
        for (new, old) in zip(inserted.layers, source.layers) {
            let pt = CGPoint(x: 10, y: 20)
            let expected = blank.rect.center + (pt.applying(old.pose.transform) - source.rect.center) * 0.5625
            try check((pt.applying(new.pose.transform) - expected).length < 0.001)
        }
        model.undo()
        try check(model.doc == blank)
        model.goToPage(2)
        model.select(.layer(page.layers[0].id))
        try check(model.copyLayers(to: board))
        model.goToPage(1)
        model.pasteLayers(from: board)
        try await settled(model)
        try check(model.warning != nil && model.doc == blank)
        model.warning = nil
        model.goToPage(2)
        model.select(.panel(1))
        model.pasteLayers(from: board)
        try await settled(model)
        try check(model.doc.layers.count == 2 && model.current?.lines.panel == 1)
        model.undo()
        try check(model.doc == page)
        var crowded = Artwork()
        crowded.layers = (0..<2000).map { _ in Element(.bubble(Balloon())) }
        let payload = try LayerPayload(project: item.id, doc: source, ids: ids)
        try check((try? payload.inserting(into: crowded, panel: nil, offset: 0)) == nil)
        print("✓ C01 Mixed media geometry, linked effects, locked and hidden values, offline atomicity and layer limit")
    }
}
