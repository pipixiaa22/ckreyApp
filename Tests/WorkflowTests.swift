import AppKit

extension StoryFixture {
    static func info(_ n: Int) -> Element {
        let mirrored = [1, 4, 6, 9, 11].contains(n)
        let canvas = CGRect(origin: .zero, size: size)
        var b = Balloon.make(style: "info", canvas: canvas)
        b.setText("望潮岬   /   \(String(format: "%02d", n))")
        b.setFont("PingFang SC", size: 26, bold: true, italic: false)
        b.rect = CGRect(center: .zero, size: CGSize(width: 214, height: 60))
        b.fill = "#ff14233d"
        b.border = "#ffdfc697"
        b.border_width = 2
        b.text_color = "#fffbe5ad"
        b.text_alignment = 132
        b.ink_seed = 0
        return Element(.bubble(b), at: CGPoint(x: mirrored ? 723 : 177, y: 100), z: 100)
    }
    static func bubble(_ n: Int) -> Element {
        let mirrored = [1, 4, 6, 9, 11].contains(n)
        let twin = n == 5
        let canvas = CGRect(origin: .zero, size: size)
        var b = Balloon.make(style: twin ? "twin" : "oval", canvas: canvas)
        if twin {
            b.setText("是风吗？", lobe: 0)
            b.setText("听，船笛！", lobe: 1)
        } else {
            b.setText(lines[n - 1])
        }
        b.setFont("PingFang SC", size: twin ? 32 : 39, bold: false, italic: false)
        b.layoutOptions?.minimumSize = 25
        b.rect = CGRect(center: .zero, size: CGSize(width: twin ? 444 : 404, height: twin ? 394 : 402))
        b.text_color = "#ff172139"
        b.fill = "#fffffae9"
        b.border = "#ff15203a"
        b.border_width = 5
        b.tail_width = 44
        b.ink_seed = 0
        b.line_spacing = 7
        b.setTails(twin ? 3 : 1)
        b.tips =
            twin
            ? [CGPoint(x: -204, y: 266), CGPoint(x: 89, y: 280), CGPoint(x: 215, y: 191)]
            : [CGPoint(x: mirrored ? -92 : 92, y: 292)]
        b.setTailShape("bezier")
        if mirrored { b.tailCurves = [TailCurve().mirrored] }
        if n == 2 { b.tailCurves = [TailCurve(s1: 0.27, b1: 0.47, s2: 0.74, b2: 0.30)] }
        if twin { b.tailCurves?[2] = TailCurve().mirrored }
        return Element(.bubble(b), at: CGPoint(x: mirrored ? 275 : 625, y: 326), z: 110)
    }
}

extension Checks {
    @MainActor static func workflow(_ root: URL) async throws {
        let output = root.appendingPathComponent("十二页验收")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let lib = try Library(root: root.appendingPathComponent("workflow"))
        let studio = Studio(library: lib)
        let provider = PageResourceProvider(store: lib.assets)
        let pages = try (1...12).map { n -> PublicationPage in
            try autoreleasepool {
                let img = try StoryFixture.landscape(n)
                let file = String(format: "%02d", n) + " " + StoryFixture.titles[n - 1]
                let input = try MediaImport.prepare(img, name: file + ".png", store: lib.assets)
                var page = PublicationPage(input)
                page.artwork.pageTitle = file
                if n != 2 && n != 8 { page.artwork.layers = [StoryFixture.info(n), StoryFixture.bubble(n)] }
                return page
            }
        }
        let original = Publication(pages: pages)
        let item = Project(name: "望潮岬 · 末班船")
        try lib.save(
            item, publication: original, thumbnail: try await original.thumbnail(store: lib.assets), kind: "manual")
        studio.open(try lib.list()[0])
        @MainActor func ready() async throws {
            for _ in 0..<500 where studio.loadingPage || studio.busy != nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try check(
                !studio.loadingPage && studio.busy == nil && studio.warning == nil && studio.resourceProblem == nil,
                studio.warning ?? studio.resourceProblem ?? "等待页面")
        }
        try await ready()
        try check(studio.pageCount == 12)
        studio.goToPage(1)
        try await ready()
        let info = StoryFixture.info(2), dialogue = StoryFixture.bubble(2)
        studio.add(info, name: "添加信息框")
        studio.add(dialogue, name: "添加对白")
        studio.selectLayers([info.id, dialogue.id])
        studio.groupSelection()
        let source = studio.doc
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try check(studio.copyLayers(to: board))
        studio.goToPage(7)
        try await ready()
        studio.pasteLayers(from: board)
        try await settled(studio)
        try check(studio.selectedIDs.count == 2 && studio.doc.groups.count == 1)
        let text = studio.doc.layers[1].id
        studio.enterGroup(at: studio.doc.layers[0].id)
        studio.editBubble { $0.setText("望潮岬   /   08") }
        studio.enterGroup(at: text)
        studio.editBubble("改为竖排") { b in
            b.setText(StoryFixture.lines[7])
            b.layoutOptions?.direction = .verticalRL
            b.setFont(size: 45)
        }
        let range = (studio.current!.bubble.text as NSString).range(of: "不要回头")
        studio.setTextSelection(studio.textTarget(0)!, range: range)
        studio.styleSelectedText {
            $0.bold = true; $0.color = "#ffbd2436"; $0.size = 49
        }
        let updated = studio.doc
        try check(updated.layers[1].bubble.runs.first?.range == range)
        try check(studio.publication.pages[1].artwork == source)
        studio.removePage(pages[3].id)
        studio.goToPage(0)
        studio.undo()
        try await ready()
        try check(studio.currentPage.id == pages[0].id && studio.pageCount == 12)
        let found = studio.dialogueResults("不要回头")
        try check(found.count == 1 && found[0].entry.pageNumber == 8 && studio.locate(found[0]))
        try await ready()
        try check(studio.doc == updated && studio.primaryID == text && studio.selectedTextRange == range)
        let expected = studio.publication
        let ids = try ExportPlan.parse("8, 2，5", in: expected)
        let plan = ExportPlan(scope: .specified, orderedIDs: ids, revision: studio.revision)
        let selected = try plan.resolve(in: studio.publication, revision: studio.revision)
        let issues = ExportWarning.scan(selected, numbers: expected.pageNumbers, fonts: .read())
        try check(issues.isEmpty, "成品警告 \(issues)")
        let files = try await BatchExport.write(
            selected, sources: .init(), style: .init(), format: .png, quality: 1,
            title: "成品", into: output, provider: provider, pageNumbers: expected.pageNumbers
        ) { _ in }
        let names = try FileManager.default.contentsOfDirectory(atPath: files.path).sorted()
        for (i, page) in selected.pages.enumerated() {
            let full = try await provider.renderer(
                page, number: expected.pageNumbers[page.id]!, playhead: nil, preview: false)
            let bytes = try Data(contentsOf: files.appendingPathComponent(names[i]))
            try check(try bytes == full.image().encoded(), "原尺寸像素与顺序")
        }
        try check(studio.publication == expected && studio.pageIndex == 7)
        guard await studio.save() else { throw StudioError("整书保存失败") }
        let archive = output.appendingPathComponent("望潮岬 · 十二页漫画.sbe")
        try Portable(name: item.name, publication: expected).write(archive, from: lib.assets)
        try Portable(name: "守塔人的话", document: updated).write(output.appendingPathComponent("第八页.sbe"), from: lib.assets)
        try studio.dialogueIndex.plainText().write(
            to: output.appendingPathComponent("对白.txt"), atomically: true, encoding: .utf8)
        await studio.home()
        studio.open(try lib.list()[0])
        try await ready()
        try check(studio.publication == expected && studio.pageIndex == 7 && !studio.canUndo && !studio.dirty)
        let fresh = try Library(root: root.appendingPathComponent("archive-reopen"))
        let imported = try Portable.read(archive, into: fresh.assets)
        try check(imported.publication == expected && imported.publication.refs.count == 12)
        try check(studio.dialogueResults("不要回头").count == 1)
        await studio.home()
        print(
            "✓ 12-page end-to-end · group 2 → 8, vertical emphasis, delete 4 and undo on 1, locate, export 8/2/5, reopen"
        )
    }
}
