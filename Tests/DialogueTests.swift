import AppKit

extension Checks {
    @MainActor static func dialogueFlow(_ root: URL) async throws {
        let library = try Library(root: root.appendingPathComponent("dialogue"))
        let studio = Studio(library: library)
        var art = Artwork()
        art.pageTitle = "第七话"
        var b = Balloon.make(style: "triple", canvas: art.rect)
        b.setText("同一句", lobe: 0)
        b.setText("同一句，同一句。", lobe: 1)
        b.setText("最后一联", lobe: 2)
        b.styleText(NSRange(location: 4, length: 3), lobe: 1) { $0.color = "#ffae423c" }
        var hidden = Element(.bubble(Balloon()))
        hidden.bubble.setText("隐藏内容")
        hidden.pose.visible = false
        hidden.editorLocked = true
        art.layers = [hidden, Element(.bubble(b), at: art.rect.center, z: 5)]
        let original = Publication(art)
        let id = original.pages[0].id
        studio.enter(Project(name: "台词"), original, .init())
        studio.duplicatePage(id)
        try await settled(studio)
        let copy = studio.currentPage.id
        let results = studio.dialogueResults("同一句")
        try check(results.count == 6 && Set(results.map(\.id)).count == 6)
        try check(results[0].entry.id.page == id && results[4].entry.id.page == copy && results[5].entry.id.lobe == 1)
        let target = results[5]
        try check(studio.locate(target) && studio.selectedLobe == 1 && studio.selectedTextRange == target.range)
        var draft = DialogueDraft(target, bubble: studio.current?.bubble)
        draft.replace("不要回头")
        try check(studio.submitDialogue(draft))
        try check(studio.current?.bubble.string(1) == "同一句，不要回头。" && studio.current?.bubble.runs[0].lengthUTF16 == 4)
        try check(studio.publication.cover == art && studio.current?.bubble.string(0) == "同一句")
        try check(studio.dialogueResults("同一句").count == 5)
        studio.movePage(copy, to: 0)
        try check(!studio.locate(target))
        let latest = studio.dialogueResults("不要回头")[0]
        try check(latest.entry.pageNumber == 1 && studio.locate(latest))
        let locked = studio.dialogueResults("隐藏内容")[0]
        try check(studio.locate(locked) && studio.current?.pose.visible == false && studio.selectionLocked)
        var forbidden = DialogueDraft(locked, bubble: studio.current?.bubble)
        forbidden.replace("不能改")
        try check(!studio.submitDialogue(forbidden))
        let exported = studio.dialogueIndex.plainText()
        try check(exported.contains("第 2 联") && exported.contains("副本") && !exported.contains("隐藏内容"))
        try check(studio.dialogueIndex.plainText(includeHidden: true).contains("隐藏内容"))
        let file = root.appendingPathComponent("对话.txt")
        try "文字一\r\n\n文字二👨‍👩‍👧‍👦\n".write(to: file, atomically: true, encoding: .utf8)
        let entries = try DialogueLine.read(file)
        try check(entries.map(\.number) == [1, 3] && entries[1].text == "文字二👨‍👩‍👧‍👦")
        try check(studio.insertDialogue(entries[0].text, new: true))
        try check(studio.current?.bubble.text == "文字一" && studio.publication.pages[1].artwork == art)
        studio.undo()
        try check(studio.dialogueResults("文字一").isEmpty)
        guard await studio.save(), let project = studio.project else { throw StudioError("对白保存失败") }
        await studio.home()
        studio.open(project)
        for _ in 0..<400 where studio.busy != nil { try await Task.sleep(for: .milliseconds(10)) }
        try check(studio.dialogueResults("不要回头").first?.entry.id.page == copy)
        let image = try Raster.make(CGSize(width: 128, height: 144)) { _ in }
        let base = try MediaImport.prepare(image, name: "表情", store: library.assets)
        studio.appendPages([base])
        try await settled(studio)
        studio.toggleMeme()
        let meme = studio.dialogueResults("").suffix(2)
        try check(meme.count == 2 && Set(meme.map(\.id)).count == 2 && meme.allSatisfy { $0.entry.id.layer == nil })
        try check(studio.locate(meme.last!))
        var bottom = DialogueDraft(meme.last!, bubble: nil)
        bottom.edit(TextMutation(previous: "下方文字", value: "底栏", range: nil, inserted: nil))
        try check(studio.submitDialogue(bottom) && studio.doc.meme == ["上方文字", "底栏"])
        print(
            "✓ D01 Per-occurrence search, duplicate page identity, partial replacement, hidden locks, TXT, meme and reload"
        )
    }
}
