import Foundation

extension Checks {
    /// Render the same four pages used in the platform smoke test. The
    /// portable starter leaves voices unassigned so it works without a key.
    static func filmExample(_ root: URL) async throws {
        let store = try AssetStore(root.appendingPathComponent("demo-assets"))
        let original = try Portable.read(URL(fileURLWithPath: "Examples/望潮岬 · 十二页漫画.sbe"), into: store).publication
        let ids = try ExportPlan.parse("1,2,5,8", in: original)
        var book = Publication(pages: try original.pagesForExport(ids: ids))
        var draft = FilmDraft(pages: book.pages)
        draft.ratio = .original
        draft.roles = [FilmRole(name: "旅人"), FilmRole(name: "守塔人")]
        for i in draft.scenes.indices {
            draft.scenes[i].ordered = true
            for j in draft.scenes[i].cues.indices {
                let who = i == 3 || (i == 2 && j == 1) ? 1 : 0
                draft.scenes[i].cues[j].role = draft.roles[who].id
            }
        }
        book.film = draft
        let plan = try FilmPlan(book: book, draft: draft, store: store)
        try check(plan.blockers.isEmpty && plan.frames == 411 && plan.sounds.isEmpty)
        let file = root.appendingPathComponent("望潮岬 · 视频工作台.sbe")
        try Portable(name: "望潮岬 · 视频工作台", publication: book).write(file, from: store)
        let offline = try AssetStore(root.appendingPathComponent("demo-offline"))
        let read = try Portable.read(file, into: offline)
        try check(read.publication == book && read.publication.film?.roles.count == 2)
        let demo = root.appendingPathComponent("望潮岬 · 视频预览.mp4")
        let stats = try await FilmExport.write(plan, store: offline, to: demo)
        print("✓ 望潮岬 · 4 pages, 5 cues, \(stats.frames) frames, silent starter for voice binding")
    }
}
