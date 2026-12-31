import AppKit

extension Checks {
    @MainActor static func layerFlow(_ root: URL) async throws {
        let lib = try Library(root: root.appendingPathComponent("layer-flow"))
        let studio = Studio(library: lib)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var a = Artwork(), b = Artwork()
        a.rect = CGRect(x: 0, y: 0, width: 1600, height: 900)
        b.rect = CGRect(x: 0, y: 0, width: 800, height: 1600)
        for (i, x) in [300, 590, 1250, 950].enumerated() {
            var cloud = Balloon.make(style: i == 1 ? "info" : "oval", canvas: a.rect)
            cloud.setText("第\(i)层")
            cloud.rect = CGRect(center: .zero, size: CGSize(width: 160, height: 88))
            cloud.setTails(1)
            cloud.tips = [CGPoint(x: 15, y: 106)]
            a.layers.append(Element(.bubble(cloud), at: CGPoint(x: x, y: 270 + i * 70)))
        }
        a.layers[3].pose.visible = false
        a.reorder()
        let ids = a.layers.map(\.id)
        let book = Publication(pages: [PublicationPage(a), PublicationPage(b)])
        studio.enter(Project(name: "混合图层"), book, .init())
        try check(studio.doc.intersectingLayers(a.rect, editing: nil) == Array(ids.prefix(3)))
        studio.setLock(true, ids: [ids[1]])
        let protectedItem = studio.doc.layers[1]
        studio.reorder(ids[0], to: 3)
        guard case .reorder(let crossing) = studio.sheet else { throw StudioError("跨越锁定层未预览") }
        try check(crossing.crossingLock && studio.doc.layers[1] == protectedItem)
        studio.sheet = nil
        try check(studio.doc.layers.map(\.id) == ids)
        studio.reorder(ids[0], to: 3)
        guard case .reorder(let accepted) = studio.sheet else { throw StudioError("缺少确认预览") }
        studio.commitReorder(accepted)
        try check(studio.doc.layers[0] == protectedItem)
        studio.undo()
        studio.undo()
        try check(studio.doc == a)
        studio.select(.layer(ids[0]))
        studio.selectRange(to: ids[2])
        try check(studio.selectedIDs == Array(ids.prefix(3)) && studio.primaryID == ids[0])
        studio.distribute(horizontal: true)
        try check(studio.doc.layers[1].bounds.midX == 775)
        try check(studio.doc.layers[0] == a.layers[0] && studio.doc.layers[2] == a.layers[2])
        studio.undo()
        try check(studio.doc == a && studio.selectedIDs.count == 3)
        studio.align(3)
        try check(studio.doc.layers[1].bounds.minY == a.layers[0].bounds.minY)
        studio.undo()
        studio.toggleSelection(ids[1])
        studio.groupSelection()
        try check(studio.doc.groups[0].members == [ids[0], ids[2]] && studio.doc.layers == a.layers)
        let grouped = studio.doc
        studio.setLock(true, ids: [ids[0]], individual: true)
        let protected = studio.doc
        try check(studio.selectionLocked && !protected.intersectingLayers(a.rect, editing: nil).contains(ids[0]))
        studio.moveSelection(.init(x: 10, y: 5))
        studio.editBubble { $0.setText("不能写入") }
        studio.deleteSelection()
        studio.field(\.pose.opacity, 1).wrappedValue = 0.25
        studio.change("测试旁路") { $0.layers[0].pose.visible.toggle() }
        try check(studio.doc == protected)
        studio.setLock(true, ids: studio.selectedIDs)
        studio.ungroupSelection()
        try check(studio.doc.groups.first?.locked == true)
        studio.setLock(false, ids: studio.selectedIDs)
        studio.ungroupSelection()
        try check(studio.doc.groups.isEmpty && studio.doc.layers[0].editorLocked)
        studio.undo()
        studio.setLock(false, ids: [ids[0]], individual: true)
        try check(studio.doc == grouped)
        studio.reorder(ids[0], to: 3)
        guard case .reorder(let preview) = studio.sheet else { throw StudioError("没有提供调序预览") }
        try check(studio.doc == grouped)
        studio.commitReorder(preview)
        try check(studio.doc.layers.suffix(2).map(\.id) == [ids[0], ids[2]])
        studio.undo()
        studio.enterGroup(at: ids[0])
        studio.editBubble { $0.setText("单独修改") }
        try check(studio.doc.layers[0] != grouped.layers[0] && studio.doc.layers[2] == grouped.layers[2])
        studio.leaveGroup()
        try check(studio.selectedIDs.count == 2)
        let copied = studio.doc
        try check(studio.copyLayers(to: board) && board.string(forType: .string) == nil)
        studio.deleteSelection()
        try check(studio.doc.groups.isEmpty && studio.doc.layers.count == 2)
        studio.goToPage(1)
        studio.pasteLayers(from: board)
        try await settled(studio)
        try check(studio.doc.layers.count == 2 && studio.selectedIDs.count == 2 && studio.doc.groups.count == 1)
        let pasted = studio.doc
        try check(pasted.groups[0].members == pasted.layers.map(\.id) && pasted.groups[0].id != grouped.groups[0].id)
        for (item, original) in zip(pasted.layers, [copied.layers[0], copied.layers[2]]) {
            try check(item.id != original.id && item.bubble.text == original.bubble.text)
            let tip = item.bubble.tips[0].applying(item.pose.transform)
            let expected =
                b.rect.center + (original.bubble.tips[0].applying(original.pose.transform) - a.rect.center) * 0.5
            try check((tip - expected).length < 0.001)
        }
        studio.pasteLayers(from: board)
        try await settled(studio)
        try check(studio.doc.layers[2].pose.pos == pasted.layers[0].pose.pos + CGPoint(x: 12, y: 12))
        studio.undo()
        try check(studio.doc == pasted)
        guard await studio.save(), let item = studio.project else { throw StudioError("保存图层失败") }
        try check(try lib.load(item.id).pages[1].artwork == pasted)
        await studio.home()
        studio.newProject()
        studio.pasteLayers(from: board)
        try await settled(studio)
        try check(studio.doc.layers.isEmpty && studio.layerClipboard == nil)
        let img = try Raster.make(CGSize(width: 100, height: 200)) { c in
            c.fill(CGRect(x: 0, y: 0, width: 100, height: 200), color: "#336688".ink)
        }
        let media = try MediaImport.prepare(img, name: "内嵌图片", store: lib.assets)
        var triple = Balloon.make(style: "triple", canvas: b.rect)
        for i in 0..<3 { triple.setText("台词\(i)", lobe: i) }
        triple.styleText(NSRange(location: 0, length: 2), lobe: 2) { $0.color = "#ffc52331" }
        triple.setTails(3)
        triple.setTailShape("bezier")
        triple.tailCurves?[2] = TailCurve().mirrored
        triple.inset = media.media.image
        var from = Balloon.make(style: "rect", canvas: b.rect)
        from.setTailShape("bezier")
        from.tailCurves?[0].b2 = -0.55
        from.fill = "#ffd77635"
        from.layoutOptions?.direction = .verticalRL
        studio.add(Element(.bubble(from)), name: "样式来源")
        studio.copyBalloonStyle()
        studio.add(Element(.bubble(triple)), name: "样式目标")
        let oldTarget = studio.current!
        studio.pasteBalloonStyle()
        let after = studio.current!.bubble
        try check(after.style == "triple" && after.lobes == triple.lobes && after.runs == triple.runs)
        try check(after.fill == from.fill && after.layoutOptions == from.layoutOptions && after.rect == triple.rect)
        try check(after.tips == triple.tips && after.curve(0) == from.curve(0) && after.curve(2) == triple.curve(2))
        try check(after.inset == triple.inset && studio.current?.pose == oldTarget.pose)
        studio.undo()
        try check(studio.current == oldTarget)
        studio.addBubble("oval")
        studio.pasteBalloonStyle()
        try check(studio.current?.bubble.style == "rect")
        print(
            "✓ L01 C01 S01 Selection, locks, group order, paste identity and mapping, style compatibility and history")
    }
}
