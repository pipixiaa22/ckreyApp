import AppKit

extension Checks {
    @MainActor static func fontRepairs(_ root: URL) async throws {
        let real = FontInventory.read()
        try check(real.contains("PingFang SC") && real.contains("PingFangSC-Regular") && real.contains("苹方-简"))
        try check(real.contains("Comic Neue"), "内置字体已注册")
        let lib = try Library(root: root.appendingPathComponent("字体事务"))
        let studio = Studio(library: lib)
        var pages = [PublicationPage]()
        for i in 0..<3 {
            var art = Artwork()
            var b = Balloon.make(style: "oval", canvas: art.rect)
            b.setFont(i == 2 ? "PingFang SC" : "缺失-A", size: 30)
            b.setText("不要回头")
            b.styleText(NSRange(location: 0, length: 2), lobe: 0) {
                $0.bold = true
                $0.color = "#ffbb3322"
            }
            art.layers.append(Element(.bubble(b), at: art.rect.center))
            if i < 2 {
                b.setFont("缺失-B")
                var hidden = Element(.bubble(b), at: art.rect.center, z: 1)
                hidden.pose.visible = false
                hidden.editorLocked = i == 1
                art.layers.append(hidden)
            }
            pages.append(PublicationPage(art))
        }
        let original = Publication(pages: pages)
        let item = Project(name: "字体")
        studio.enter(item, original, .init())
        let installed = FontInventory(families: ["PingFang SC", "Songti SC"])
        let missing = original.missingFonts(in: installed)
        try check(missing.count == 4 && missing.filter(\.hidden).count == 2 && missing.filter(\.locked).count == 1)
        try check(original.missingFonts(in: installed, includeHidden: false).count == 2)
        try check(original.missingFonts(in: installed, pageID: pages[1].id).count == 2)
        let all = ["缺失-A": "PingFang SC", "缺失-B": "Songti SC"]
        let plan = FontRepair(project: item.id, revision: studio.revision, scope: nil, choices: all, expected: missing)
        let reinstalled = FontInventory(families: ["PingFang SC", "Songti SC", "缺失-A"])
        try check((try? studio.repairFonts(plan, inventory: reinstalled)) == nil)
        try check(studio.publication == original && !studio.canUndo && !studio.dirty)
        try check(try studio.repairFonts(plan, inventory: installed) == 3)
        try await settled(studio)
        let fixed = studio.publication
        try check(fixed.missingFonts(in: installed).count == 1)
        for (i, page) in fixed.pages.enumerated() {
            for (j, e) in page.artwork.layers.enumerated() {
                let before = pages[i].artwork.layers[j]
                var expected = before
                if let new = all[before.bubble.family], !before.editorLocked { expected.bubble.setFont(new) }
                try check(e == expected)
            }
        }
        studio.goToPage(2)
        studio.addBubble("rect")
        let unrelated = studio.currentPage
        studio.goToPage(1)
        studio.select(.layer(studio.doc.layers[0].id))
        studio.editBubble("后续台词") { $0.setText("后续") }
        let later = studio.publication
        studio.goToPage(0)
        try check(studio.undoName.contains("第 2 页"))
        studio.undo()
        try check(studio.blockedHistoryPage == pages[1].id && studio.publication == later)
        studio.goToPage(1)
        studio.undo()
        studio.goToPage(0)
        studio.undo()
        try check(studio.publication.pages[0] == pages[0] && studio.publication.pages[1] == pages[1])
        try check(studio.publication.pages[2] == unrelated)
        studio.undo(true)
        try check(studio.publication.pages[1] == fixed.pages[1])
        studio.goToPage(1)
        studio.undo(true)
        try check(studio.publication == later)
        try check((try? studio.repairFonts(plan, inventory: installed)) == nil && studio.publication == later)
        studio.enter(item, original, .init())
        studio.goToPage(0)
        let one = FontRepair(
            project: item.id, revision: studio.revision, scope: pages[0].id, choices: ["缺失-A": "Songti SC"],
            expected: original.missingFonts(in: installed, pageID: pages[0].id))
        try check(try studio.repairFonts(one, inventory: installed) == 1)
        try await settled(studio)
        try check(studio.publication.pages[1] == pages[1] && studio.doc.layers[1] == pages[0].artwork.layers[1])
        studio.undo()
        try check(studio.publication == original)
        // Redo cannot cross an older edit undone on an affected page.
        studio.enter(item, original, .init())
        studio.goToPage(1)
        studio.select(.layer(studio.doc.layers[0].id))
        studio.editBubble("修复前的输入") { $0.setText("修复前") }
        let older = studio.publication
        let transaction = FontRepair(
            project: item.id, revision: studio.revision, scope: nil, choices: all,
            expected: older.missingFonts(in: installed))
        try check(try studio.repairFonts(transaction, inventory: installed) == 3)
        try await settled(studio)
        let repaired = studio.publication
        studio.undo()
        studio.undo()
        studio.goToPage(0)
        try check(studio.publication == original && studio.redoName.contains("第 2 页"))
        studio.undo(true)
        try check(studio.blockedHistoryPage == pages[1].id && studio.publication == original)
        studio.goToPage(1)
        studio.undo(true)
        try check(studio.publication == older)
        studio.undo(true)
        try check(studio.publication == repaired)
        print(
            "✓ T07 Font aliases, simulated reinstall, scope, hidden/locked objects, atomic history and dependency jump")
    }
}
