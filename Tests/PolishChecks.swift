import AppKit

extension Checks {
    @MainActor private static func checkCanvasFeedback() throws {
        func indices(_ width: CGFloat, _ height: CGFloat) -> Set<Int> {
            let points = [CGPoint.zero, CGPoint(x: width / 2, y: 0), CGPoint(x: width, y: 0),
                CGPoint(x: width, y: height / 2), CGPoint(x: width, y: height),
                CGPoint(x: width / 2, y: height), CGPoint(x: 0, y: height), CGPoint(x: 0, y: height / 2)]
            return Set(ResizeHandles(points.map { CGPoint(x: -$0.y, y: $0.x) }).visible)
        }
        try check(indices(56, 56) == Set(0..<8))
        try check(indices(55, 80) == [0, 2, 3, 4, 6, 7])
        try check(indices(80, 28) == [0, 1, 2, 4, 5, 6])
        try check(indices(27, 90) == [4] && indices(120, 12) == [4])

        let area = CGRect(x: 0, y: 0, width: 500, height: 400)
        let box = CGRect(x: 16, y: 84, width: 60, height: 60)
        let bubble = Element(.bubble(Balloon.make(style: "oval", canvas: area)))
        let width = CanvasOverlays.paletteWidth(for: bubble)
        let above = CanvasOverlays.frame(for: box, width: width, in: area, avoiding: [])
        try check(above?.minX == 8 && above?.maxY == 70)
        let below = CanvasOverlays.frame(for: box, width: width, in: area, avoiding: [CGPoint(x: 80, y: 55)])
        try check(below?.minY == 158, "浮动工具条应避开尾尖")
        try check(CanvasOverlays.frame(for: area, width: width, in: area, avoiding: []) == nil)
        let narrow = CGRect(x: 0, y: 0, width: 190, height: 220)
        try check(CanvasOverlays.frame(for: box, width: width, in: narrow, avoiding: []) == nil)
        for style in ["info", "text", "caption", "scrim"] {
            let item = Element(.bubble(Balloon.make(style: style, canvas: area)))
            let short = CanvasOverlays.paletteWidth(for: item)
            try check(width - short == CanvasOverlays.buttonWidth + CanvasOverlays.spacing)
            try check(CanvasOverlays.frame(for: box, width: short, in: narrow, avoiding: []) != nil)
        }

        var haptics = SnapFeedback()
        let a = SnapGuide(vertical: true, coordinate: 10, adjustment: 1)
        let b = SnapGuide(vertical: true, coordinate: 10, adjustment: 2)
        let c = SnapGuide(vertical: false, coordinate: 10, adjustment: 1)
        try check(haptics.entered([a], from: [], at: 0))
        try check(!haptics.entered([a, c], from: [a], at: 0.040))
        try check(!haptics.entered([b], from: [a], at: 0.100))
        try check(haptics.entered([b, c], from: [b], at: 0.110))
    }

    private static func checkScrub() throws {
        var scrub = ValueScrub(1)
        func drag(_ x: CGFloat, _ flags: NSEvent.ModifierFlags = []) -> CGFloat {
            scrub.move(to: x, flags: flags, step: 0.5, range: 0...5)
            return scrub.value
        }
        try check(drag(4) == 1.5 && drag(8, .shift) == 4, "切换速度不能回算之前的距离")
        try check(drag(18, .option) == 4 && drag(28, .option) == 4.5, "精调累积到完整步长")
        try check(drag(96) == 5 && drag(92) == 4.5, "到达上限后反向拖动应立即生效")
        try check(drag(-100) == 0 && drag(-96) == 0.5, "到达下限后反向拖动应立即生效")
    }

    @MainActor static func polish(_ root: URL) async throws {
        try checkScrub()
        try checkCanvasFeedback()
        try bubblePreferences(root)
        let lib = try Library(root: root.appendingPathComponent("polish"))
        let suite = "local.mangastudio.polish.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var doc = Artwork()
        doc.rect = CGRect(x: 0, y: 0, width: 1000, height: 800)
        var plain = Balloon.make(style: "oval", canvas: doc.rect)
        plain.setText("灯塔亮了")
        plain.styleText(NSRange(location: 0, length: 2), lobe: 0) { $0.color = "#ffff0000" }
        var thought = Balloon.make(style: "thought", canvas: doc.rect)
        try check(thought.style == "oval" && thought.tail_shape == "dots" && thought.tail_count == 1)
        thought.tips = [.init(x: 0, y: thought.rect.maxY + 180)]
        let outline = BalloonPaths.shared.outline(thought)
        for n in [0.12, 0.38, 0.60, 0.75, 0.87] {
            try check(outline.contains(CGPoint(x: 0, y: thought.rect.maxY + 180 * n)))
        }
        try check(!outline.contains(CGPoint(x: 0, y: thought.rect.maxY + 48)), "圆泡之间需留空")
        var twin = Balloon.make(style: "twin", canvas: doc.rect)
        twin.setText("风", lobe: 0)
        twin.setText("浪", lobe: 1)
        doc.layers = [Element(.bubble(plain), at: CGPoint(x: 200, y: 200)),
                      Element(.bubble(twin), at: CGPoint(x: 650, y: 200)),
                      Element(.bubble(plain), at: CGPoint(x: 400, y: 600)),
                      Element(.lines(SpeedLines(frame: doc.rect)))]
        doc.reorder()
        let ids = doc.layers.map(\.id)
        let (d, guides) = SnapTargets(doc, excluding: [ids[0]]).snapped(CGPoint(x: 449, y: 98), panel: nil, tolerance: 4)
        try check(d.x == 450 && guides.contains { $0.vertical && $0.coordinate == 650 })
        let group = Set(ids.prefix(2))
        let result = SnapTargets(doc, excluding: group).snapped(CGPoint(x: 74, y: 200), panel: nil, tolerance: 4)
        try check(result.0.y == 200 && result.1.contains { !$0.vertical && $0.coordinate == 400 })
        let studio = Studio(library: lib, preferences: defaults)
        let panel = CGRect(x: 120, y: 65, width: 400, height: 320)
        let panelSnap = SnapTargets(doc, excluding: [ids[0]]).snapped(CGPoint(x: 119, y: 25), panel: panel, tolerance: 4)
        try check(panelSnap.0 == CGPoint(x: 120, y: 25))
        let original = Publication(pages: [PublicationPage(doc)])
        studio.enter(Project(name: "交互"), original, .init())
        studio.selectLayers([ids[0], ids[1]])
        studio.groupSelection()
        studio.enterGroup(at: ids[0])
        studio.selectAllVisibleLayers()
        try check(Set(studio.selectedIDs) == Set(ids.prefix(2)))
        studio.leaveGroup()
        studio.undo()
        studio.setLock(true, ids: [ids[2]])
        studio.change("隐藏图层") { $0.layers[3].pose.visible = false }
        studio.selectAllVisibleLayers()
        try check(studio.selectedIDs == Array(ids.prefix(2)) && studio.primaryID == ids[1])
        studio.undo()
        studio.undo()
        studio.selectLayers(ids)
        thought.fill = "#ff9d2448"
        studio.styleClipboard = BalloonStyle(thought)
        studio.pasteBalloonStyle()
        try check(studio.doc.layers.last == doc.layers.last && studio.status.contains("跳过 1"))
        for i in 0..<3 {
            let after = studio.doc.layers[i], before = doc.layers[i]
            try check(after.pose == before.pose && after.bubble.text == before.bubble.text)
            try check(after.bubble.fill == thought.fill && after.bubble.tips == before.bubble.tips)
            try check(after.bubble.runs == before.bubble.runs && after.bubble.lobes == before.bubble.lobes)
        }
        try check(studio.doc.layers[0].bubble.choice == "thought" && studio.doc.layers[1].bubble.style == "twin")
        try check(try Publication.decode(studio.publication.encoded()) == studio.publication)
        studio.undo()
        try check(studio.doc == doc)
        studio.editBalloons("批量排版") { $0.setFont(size: 24); $0.enableLayout(); $0.layoutOptions?.direction = .verticalRL }
        try check(studio.selectedBalloons.allSatisfy { $0.font_pt == 24 && $0.layoutOptions?.direction == .verticalRL })
        studio.undo()
        try check(studio.doc == doc)
        studio.setLock(true, ids: [ids[1]])
        let locked = studio.doc
        studio.pasteBalloonStyle()
        studio.editSelection("透明度") { $0.pose.opacity = 0.1 }
        try check(studio.doc == locked && !studio.canPasteStyle)
        studio.undo()
        for (name, source) in [("内心", thought), ("对白", plain), ("双联", twin)] {
            studio.bubbleShelf.save(source, name: name)
        }
        studio.bubbleShelf.defaultID = studio.bubbleShelf.slots.first?.id
        let reopened = Studio(library: lib, preferences: defaults)
        try check(reopened.bubbleShelf.slots.map(\.name) == ["内心", "对白", "双联"])
        try check(reopened.bubbleShelf.defaultLook?.choice == "thought" && reopened.bubbleShelf.slots[1].look.runs.isEmpty)
        try check(studio.publication.wireFormat == original.wireFormat)
        for count in [4, 6, 7, 8] {
            var page = Page(manga: true)
            page.seed = 27
            page.layout.panel_count = count
            page.rebuild()
            let joints = page.panels.flatMap { p in
                [CGPoint(x: p.rect.midX, y: p.rect.maxY + CGFloat(page.layout.row_gutter) / 2),
                 CGPoint(x: p.rect.maxX + CGFloat(page.layout.column_gutter) / 2, y: p.rect.midY)]
            }.compactMap { page.seam(at: $0, tolerance: 3) }
            try check(!joints.isEmpty)
            for joint in joints {
                var updated = page
                joint.apply(CGPoint(x: 3000, y: 3000), to: &updated)
                try check(updated.valid && updated != page)
                for (i, panel) in updated.panels.enumerated() {
                    try check(panel.rect.size.short >= 59.99)
                    try check(updated.panels.dropFirst(i+1).allSatisfy { !$0.rect.intersects(panel.rect) })
                }
                var art = Artwork()
                art.updatePage(updated)
                try check(try Artwork.decode(art.encoded()).page == updated)
            }
        }
        print("✓ Thought circles, snap, mixed selection styles, lock, undo, local presets, panel seams and round trips")
        try await stripChecks(root, lib)
    }

    private static func stripChecks(_ root: URL, _ lib: Library) async throws {
        let provider = PageResourceProvider(store: lib.assets)
        let url = URL(fileURLWithPath: "Examples/望潮岬 · 十二页漫画.sbe")
        let book = try Portable.read(url, into: lib.assets).publication
        var pages = [7, 1, 4, 6, 9].map { book.pages[$0] }
        pages[1].artwork.rect.size.width = 1200
        let style = FrameDesign()
        var strip = StripOptions(gap: 10, background: "#ff000000")
        try check(try strip.layout(pages, style: style, format: .png).size.width == 900)
        strip.mode = .widest
        try check(try strip.layout(pages, style: style, format: .png).size.width == 1200)
        strip.mode = .custom
        strip.width = 360
        let layout = try strip.layout(pages, style: style, format: .png)
        try check(layout.size == CGSize(width: 360, height: 2320))
        for format in [OutputFormat.png, .jpeg, .webp] {
            let destination = try ExportDestination(name: "长图", directory: root.path)
            let file = try await strip.write(pages, numbers: book.pageNumbers, provider: provider, style: style,
                                             format: format, quality: 0.94, destination: destination, replace: false) { _ in }
            let image = try Raster.load(file)
            try check(image.size == layout.size)
            if format == .png {
                for (index, page) in pages.enumerated() {
                    let renderer = try await provider.renderer(page, number: index + 1, playhead: nil, preview: false)
                    var reference = style
                    reference.factor = layout.size.width / page.artwork.rect.width
                    let expected = try reference.render(renderer)
                    guard let cropped = image.cropping(to: layout.frames[index]) else { throw StudioError("长图裁切失败") }
                    let sample = CGRect(x: 20, y: 48, width: 60, height: 60)
                    try check(try cropped.cropping(to: sample)!.encoded() == expected.cropping(to: sample)!.encoded(),
                              "长图页序 \(index)")
                }
            }
        }
        strip.width = 4000
        try check((try? strip.layout(pages, style: style, format: .webp)) == nil)
        strip.width = 30000
        try check((try? strip.layout(pages, style: style, format: .png)) == nil)
        print("✓ Ordered five-page strip, width strategies, gaps, PNG / JPEG / WebP, size limits")
    }
}
