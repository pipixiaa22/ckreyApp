import AppKit

extension Checks {
    @MainActor static func structuralHistory(_ root: URL) async throws {
        let studio = Studio(library: try Library(root: root.appendingPathComponent("history")))
        let pages = ["A", "B", "C"].map { name -> PublicationPage in
            var d = Artwork()
            d.pageTitle = name
            d.layers = [Element(.bubble(Balloon()), at: d.rect.center)]
            return PublicationPage(d)
        }
        let original = Publication(pages: pages)
        func resetBook() {
            studio.enter(Project(name: "测试"), original, ResourceSet())
        }
        resetBook()
        studio.removePage(pages[1].id)
        studio.goToPage(1)
        studio.undo()
        try check(studio.publication == original && studio.currentPage == pages[2], "H01 删 B 后翻到 C 再撤销")
        studio.undo(true)
        try check(studio.currentPage == pages[2] && studio.pageCount == 2)
        studio.select(.layer(studio.doc.layers[0].id))
        studio.editBubble("修改 C") { $0.setText("只改这一页") }
        try check(studio.undoName == "修改 C")
        studio.goToPage(0)
        try check(studio.undoName.contains("2"))
        studio.undo()
        try check(studio.pageCount == 3 && studio.publication.pages[2].artwork.layers[0].bubble.text == "只改这一页")
        studio.goToPage(2)
        studio.undo()
        try check(studio.publication == original && studio.redoName == "修改 C")
        studio.goToPage(0)
        studio.addBubble("oval")
        studio.goToPage(2)
        studio.undo(true)
        try check(studio.doc.layers[0].bubble.text == "只改这一页")
        studio.movePage(pages[2].id, to: 0)
        studio.renamePage(pages[2].id, to: "尾声")
        try await settled(studio)
        studio.goToPage(1)
        studio.undo()
        try check(studio.pageIndex == 1 && studio.publication.pages.first?.title == "C")
        studio.undo()
        try check(studio.pageIndex == 0 && studio.publication.pages[2].artwork.layers[0].bubble.text == "只改这一页")
        resetBook()
        studio.duplicatePage(pages[1].id)
        try await settled(studio)
        let copy = studio.currentPage.id
        studio.addBubble("oval")
        let edited = studio.currentPage
        studio.goToPage(0)
        studio.undo()
        try check(studio.publication == original)
        studio.undo(true)
        try check(studio.publication.pages[2] == edited)
        studio.goToPage(2)
        studio.undo()
        try check(studio.currentPage.id == copy && studio.doc.layers.count == 1)
        studio.undo()
        try check(studio.pageCount == 3 && studio.currentPage == pages[2])
        resetBook()
        studio.select(.layer(studio.doc.layers[0].id))
        for i in 1...105 { studio.editBubble("逐条改稿") { $0.setText("A-\(i)") } }
        for _ in 0..<100 { studio.undo() }
        try check(!studio.canUndo && studio.doc.layers[0].bubble.text == "A-5")
        for _ in 0..<100 { studio.undo(true) }
        try check(!studio.canRedo && studio.doc.layers[0].bubble.text == "A-105")
        studio.renamePage(pages[0].id, to: "A 最新页名")
        try await settled(studio)
        for i in 1...32 {
            studio.renamePage(pages[1].id, to: "B-\(i)")
            try await settled(studio)
        }
        for _ in 0..<32 { studio.undo() }
        studio.undo()
        try check(studio.currentPage.title == "A 最新页名" && studio.doc.layers[0].bubble.text == "A-104")
        resetBook()
        for i in 1...38 {
            studio.renamePage(pages[1].id, to: "B-\(i)")
            try await settled(studio)
        }
        for _ in 0..<32 { studio.undo() }
        try check(!studio.canUndo && studio.publication.pages[1].title == "B-6")
        resetBook()
        studio.removePage(pages[2].id)
        studio.removePage(pages[1].id)
        studio.removePage(pages[0].id)
        try check(studio.pageCount == 1)
        print("✓ H01 Independent page edits, inverse redo order, anchored page operations, focus and history limits")
    }
}
