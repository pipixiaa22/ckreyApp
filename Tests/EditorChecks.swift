import AppKit
import Foundation
import Observation
import os

extension Checks {
    @MainActor private static func observationBoundaries(_ model: Studio) throws {
        func observe(_ read: () -> Void) -> () -> Bool {
            let flag = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking { read() } onChange: { flag.withLock { $0 = true } }
            return { flag.withLock { $0 } }
        }
        let catalog = observe { _ = LibraryCatalog(model) }
        let selection = observe { _ = model.selection }
        let page = observe { _ = model.doc }
        let status = observe { _ = model.status }
        model.status = "测试提示"
        model.zoomReadout.scale = 1.5
        try check(status() && !catalog() && !selection() && !page(), "提示和缩放不得使目录或页面失效")
        model.selection = .base
        try check(selection() && !page() && !catalog(), "选区不应改变文档")
        let version = model.revision
        let command = observe { _ = model.canUndo; _ = model.undoName }
        let canvas = observe { _ = model.inGesture }
        model.beginGroup("测试手势")
        try check(command() && model.canUndo && model.undoName == "测试手势", "撤销菜单应订阅操作名")
        try check(!canvas() && model.inGesture, "开始分组不应提前重绘画布")
        var draft = model.doc
        draft.pageTitle = "仅供交互"
        model.previewInteraction(draft)
        try check(!page() && model.doc == draft && model.revision == version)
        let duringGesture = observe { _ = model.doc }
        model.previewInteraction(draft)
        try check(!duringGesture(), "手势中的每步不应重新构建检查器")
        model.endGroup(cancel: true)
        try check(duringGesture(), "手势取消必须刷新中途挂载的视图")
        try check(!model.inGesture && !model.canUndo && model.undoName.isEmpty, "取消后应清除临时撤销项")
        try check(!page() && model.doc != draft && model.revision == version)
        model.doc = draft
        try check(page() && model.revision == version + 1 && !catalog(), "文档提交应只产生一次修订")
        model.doc = Artwork()
        model.search = "测试检索"
        try check(catalog(), "目录必须响应搜索变化")
        model.search = ""
        model.status = ""
        model.zoomReadout.scale = 1
        model.selection = .none
    }

    @MainActor static func editing(_ root: URL) async throws {
        let library = try Library(root: root.appendingPathComponent("edit-session"))
        let model = Studio(library: library)
        model.newProject()
        try observationBoundaries(model)
        await model.home()
        try check(try library.list().isEmpty, "empty document should not save")
        let colors = ["#4488dd", "#e08031", "#56ab84"]
        let items = try colors.map { color -> Prepared in
            let image = try Raster.make(CGSize(width: 480, height: 320)) { c in
                c.fill(CGRect(x: 0, y: 0, width: 480, height: 320), color: color.ink)
            }
            return try MediaImport.prepare(image, name: "\(color).png", store: library.assets)
        }
        model.newProject()
        model.install([items[0]], into: .primary)
        model.install(Array(items.dropFirst()), into: .overlay)
        try check(model.doc.layers.count == 2)
        let original = model.doc
        let opacity = model.field(\.pose.opacity, 1)
        let darken = model.adjustField(\.darken)
        model.tab(.layers)
        model.select(.base, openTab: false)
        try check(model.selection == .base && model.inspector == .layers)
        opacity.wrappedValue = 0.25
        darken.wrappedValue = 45
        try check(model.doc == original, "Old inspector callbacks must not edit a newly selected layer")
        model.reorder(original.layers[1].id, to: 0)
        try check(model.doc.layers.first?.id == original.layers[1].id && model.selection == .base)
        model.undo()
        try check(model.doc == original && model.inspector == .layers && model.selection == .base)
        model.undo(true)
        try check(model.doc.layers.first?.id == original.layers[1].id && model.inspector == .layers)
        model.undo()
        model.select(.base)
        try check(model.inspector == .photo, "Double-clicking a selected image opens its properties")
        model.select(.layer(original.layers[1].id))
        model.pageMode(true)
        try check(model.doc.page?.panels.count == 4 && model.doc.layers.allSatisfy { !$0.pose.visible })
        try check(model.doc.page?.panels.compactMap(\.image).count == 3)
        model.editPage { $0.layout.panel_count = 2 }
        try check(model.doc.page?.panels.count == 4, "Don't drop photos when shrinking")
        model.pageMode(true)
        try check(model.doc.base?.pose.visible == true && model.doc.layers.allSatisfy { $0.pose.visible })
        model.undo()
        try check(model.doc.page?.panels.count == 4)
        model.undo(true)
        try check(model.doc.page == nil)
        model.toggleDual()
        model.install([items[2]], into: .right)
        model.toggleMeme()
        try check(model.doc.meme?.count == 2 && model.doc.rect.width == 964)
        guard await model.save() else { throw StudioError(model.warning ?? "测试保存失败") }
        try Portable(name: "双图", document: model.doc).write(
            root.appendingPathComponent("roundtrip/native-dual.sbe"), from: library.assets)

        model.newProject("manga")
        model.install(Array(items.prefix(2)), into: .pair)
        model.addBubble("twin")
        guard let firstBubble = model.current else { throw StudioError("测试气泡缺失") }
        let base = model.doc
        model.adjustBubble(.size, steps: -2, merge: "wheel-test")
        guard let smaller = model.current else { throw StudioError("缩小后选区丢失") }
        try check(smaller.bubble.rect.width < firstBubble.bubble.rect.width && smaller.bubble.font == firstBubble.bubble.font)
        try check(smaller.bubble.lobes == firstBubble.bubble.lobes && smaller.bubble.tips == firstBubble.bubble.tips)
        model.undo()
        try check(model.doc == base)
        model.setLock(true, ids: [firstBubble.id])
        let locked = model.doc
        model.adjustBubble(.font, steps: 1, merge: "locked-font")
        model.adjustBubble(.size, steps: 1, merge: "locked-size")
        try check(model.doc == locked)
        model.undo()
        model.addBubble("oval")
        model.selectLayers(model.doc.layers.map(\.id))
        let multiple = model.doc
        model.adjustBubble(.size, steps: 1, merge: "multi")
        try check(model.doc == multiple)
        model.undo()
        model.undo()
        model.select(.panel(1))
        model.beginGroup("调色")
        for n in 0...15 { model.adjust(.init(darken: n * 3, blur: n)) }
        model.endGroup()
        try check(model.doc.page?.panels[1].settings.darken == 45)
        model.undo()
        try check(model.doc.page?.panels[1].settings == .init())
        model.undo(true)
        try check(model.doc.page?.panels[1].settings.blur == 15)
        model.syncAdjustments()
        model.adjust(.init())
        try check(model.doc.page?.panels[0].settings.blur == 15 && model.doc.page?.panels[1].settings.blur == 0)
        model.editPage(rebuild: false) { $0.swap(0, 1) }
        try check(model.doc.page?.panels[1].settings.blur == 15)
        model.addEffect("lines")
        model.addEffect("pixelate")
        model.editPage {
            $0.layout.split_angle = 27
            $0.layout.split_ratio = 0.55
        }
        let frame = model.doc.page?.panels[1].rect
        try check(model.doc.layers[0].lines.frame == frame && model.doc.layers[1].mask.frame == frame)
        let old = model.doc
        model.beginGroup("分隔线")
        model.editPage { $0.layout.split_angle = -35 }
        model.endGroup(cancel: true)
        try check(model.doc == old)
        model.addBubble("oval", at: CGPoint(x: 100, y: 200))
        model.editBubble { b in
            b.setText("周一见")
            b.setTails(3)
            b.accents = Balloon.accentKinds
        }
        model.duplicate()
        try check(model.doc.layers.count == 4)
        model.raise(-99)
        try check(model.doc.layers[0].id == model.current?.id)
        model.deleteSelection()
        try check(model.doc.layers.count == 3)
        model.undo()
        try check(model.doc.layers.count == 4)
        model.undo(true)
        try check(model.doc.layers.count == 3)
        guard await model.save() else { throw StudioError(model.warning ?? "测试保存失败") }
        let pageProject = model.project!
        let archive = Portable(name: "双格漫画", document: model.doc)
        let file = root.appendingPathComponent("native-page-v3.sbe")
        // Keep a separate legacy fixture for the optional Qt reader.
        var v1 = model.doc
        v1.layers[v1.layers.count - 1].bubble.layoutOptions = nil
        try Portable(name: "旧版双格漫画", document: v1).write(
            root.appendingPathComponent("roundtrip/native-page.sbe"), from: library.assets)
        try archive.write(file, from: library.assets)
        let doc = model.doc
        let checkIn = try Portable.read(file, into: library.assets)
        try check(checkIn.publication.cover == doc)
        model.editPage { $0.layout.split_ratio = 1 / 3 }
        try await Task.sleep(for: .seconds(2.35))
        try check(!model.dirty, "autosave")
        let revisions = try library.history(pageProject.id)
        try check(revisions.count == 2 && revisions[0].kind == "auto")
        model.editPage { $0.layout.split_ratio = 2 / 3 }
        await model.home()
        try check(try library.load(pageProject.id).cover.page?.layout.split_ratio == 2 / 3)
        model.open(pageProject, version: pageProject.version)
        for _ in 0..<200 where model.busy != nil { try await Task.sleep(for: .milliseconds(20)) }
        try check(model.doc == doc && model.warning == nil, "restore")
        try check(try library.history(pageProject.id).first?.kind == "restore")
        model.load([root.appendingPathComponent("missing-image.png")])
        for _ in 0..<200 where model.busy != nil { try await Task.sleep(for: .milliseconds(20)) }
        try check(model.doc == doc && model.warning != nil, "failed import preserves work")
        model.warning = nil
        await model.home()
        let duplicate = try library.duplicate(library.list().first { $0.id == pageProject.id }!)
        try library.delete(pageProject.id)
        let other = try library.load(duplicate.id)
        for ref in other.refs { try check(try library.assets.url(ref).checkResourceIsReachable()) }
        print(
            "✓ Editor state, grouped undo, page switching, multi-source layouts, auto-save, history and failed import")
    }

    static func invalidData(_ root: URL) throws {
        let lib = try Library(root: root.appendingPathComponent("defensive"))
        func mustFail(_ f: () throws -> Void) throws {
            do { try f() } catch { return }
            throw StudioError("未拒绝无效数据")
        }
        try mustFail { _ = try lib.assets.url(.init("../invalid.png")) }
        var d = Artwork()
        d.layers = [Element(.bubble(Balloon()))]
        d.layers[0].bubble.tail_count = 70
        try mustFail { try d.validate() }
        d.layers[0].bubble.tail_count = 1
        d.layers[0].pose.matrix = [0, 0, 0]
        try mustFail { try d.validate() }
        d.layers.removeAll()
        d.updatePage(Page(manga: true))
        d.page?.layout.split_angle = 89
        try mustFail { try d.validate() }
        d.page = nil
        d.rect.size.width = .infinity
        try mustFail { try d.validate() }
        let bad = root.appendingPathComponent("tampered.sbe")
        if FileManager.default.fileExists(atPath: bad.path) {
            try mustFail { _ = try Portable.read(bad, into: lib.assets) }
        }
        try check(try lib.list().isEmpty)
        print("✓ Invalid asset paths, corrupted packages, invalid dimensions and unsupported properties rejected")
    }
}
