import AppKit
import Foundation

extension Checks {
    @MainActor static func publicationFlow(_ root: URL) async throws {
        let library = try Library(root: root.appendingPathComponent("series"))
        let studio = Studio(library: library)
        let names = ["第1张", "第2张", "第10张"]
        let sizes = [CGSize(width: 360, height: 480), CGSize(width: 525, height: 350), CGSize(width: 400, height: 400)]
        var inputs = [URL]()
        for (index, size) in sizes.enumerated() {
            let image = try Raster.make(size) { c in
                c.fill(CGRect(origin: .zero, size: size), color: ["#fcb651", "#6894ff", "#45af8a"][index].ink)
            }
            let file = root.appendingPathComponent(names[index] + ".png")
            try image.encoded().write(to: file)
            inputs.append(file)
        }
        @MainActor func ready() async throws {
            for _ in 0..<500 where studio.busy != nil { try await Task.sleep(for: .milliseconds(15)) }
            try check(studio.busy == nil && studio.warning == nil, studio.warning ?? "等待导入")
        }
        studio.load([inputs[2], inputs[0], inputs[1]])
        try await ready()
        try check(studio.pageCount == 3 && studio.pageIndex == 0)
        try check(studio.publication.pages.map(\.title) == names)
        try check(studio.publication.pages.allSatisfy { $0.artwork.layers.isEmpty })
        let projectID = studio.project!.id
        let first = studio.currentPage.id
        studio.addBubble("oval")
        studio.editBubble { $0.setText("第一张的对白") }
        let selected = studio.selection
        let a = studio.doc
        studio.goToPage(1)
        try check(!studio.canUndo && studio.current?.kind == .media)
        studio.adjust(.init(darken: 46, blur: 4))
        studio.addBubble("rect")
        studio.editBubble { $0.setText("第二张独有") }
        let priorControl = studio.field(\.bubble.fill, "#ffffff")
        let b = studio.doc
        studio.goToPage(2)
        priorControl.wrappedValue = "#000000"
        try check(studio.doc.layers.isEmpty && studio.publication.pages[1].artwork == b)
        studio.addEffect("lines")
        let c = studio.doc
        studio.goToPage(0)
        try check(studio.selection == selected && studio.doc == a)
        studio.undo()
        try check(studio.doc != a)
        studio.goToPage(1)
        try check(studio.doc == b && studio.doc.base?.media.settings.darken == 46)
        studio.goToPage(0)
        studio.undo(true)
        try check(studio.doc == a)
        try check(studio.publication.pages.map(\.artwork) == [a, b, c])
        studio.goToPage(2)
        guard await studio.save() else { throw StudioError(studio.warning ?? "测试保存失败") }
        let item = try library.list()[0]
        try check(item.pageCount == 3 && item.id == projectID)
        let original = studio.publication
        studio.goToPage(1)
        try check(!studio.dirty)
        await studio.home()
        try check(try library.history(projectID).count == 1, "changing pages creates no revisions")
        studio.open(item)
        try await ready()
        try check(studio.pageIndex == 1 && studio.doc == b && studio.publication == original)
        let copy = try library.duplicate(item)
        try check(try library.load(copy.id) == original)
        studio.movePage(first, to: 2)
        try check(studio.publication.pages.map(\.artwork) == [b, c, a] && studio.doc == b)
        studio.duplicatePage(first)
        try await settled(studio)
        try check(studio.pageIndex == 3 && studio.pageCount == 4 && studio.currentPage.id != first)
        let clone = studio.currentPage.id
        studio.renamePage(clone, to: "副本")
        try await settled(studio)
        studio.select(.layer(studio.doc.layers[0].id))
        studio.editBubble { $0.setText("只改副本") }
        try check(studio.publication.pages[2].artwork == a)
        studio.removePage(clone)
        try check(studio.pageCount == 3 && studio.currentPage.id == first)
        studio.undo()
        try check(studio.pageCount == 4 && studio.currentPage.id == clone && studio.doc.layers[0].bubble.text == "只改副本")
        studio.undo(true)
        try check(studio.pageCount == 3)
        studio.load([inputs[1]], into: .appendPages)
        try await ready()
        try check(studio.pageCount == 4 && studio.pageIndex == 3 && studio.project?.id == projectID)
        try check(studio.doc.layers.isEmpty && studio.doc.base?.media.settings.darken == 0)
        studio.goToPage(1)
        try await Task.sleep(for: .seconds(2.5))
        try check(!studio.dirty)
        let saved = try library.load(projectID)
        try check(saved == studio.publication && saved.pages.count == 4 && saved.refs.count == 3)
        let portable = root.appendingPathComponent("multi-test.sbe")
        try Portable(name: "整组作品", publication: saved).write(portable, from: library.assets)
        let independent = try Library(root: root.appendingPathComponent("independent"))
        let imported = try Portable.read(portable, into: independent.assets)
        try check(imported.publication == saved)
        var bank = try await MediaImport.open(imported.publication, store: independent.assets)
        try check(bank.values.count == 1, "打开时只加载活动页")
        // The full set here is a test oracle for comparison with streamed export.
        let provider = PageResourceProvider(store: independent.assets)
        for (i, page) in imported.publication.pages.enumerated() {
            bank.merge(try await provider.resources(for: page, number: i + 1, purpose: .output))
        }
        try check(bank.values.count == 3)
        let out = try await BatchExport.write(
            original, sources: ResourceSet(), style: .init(), format: .png, quality: 1, title: "发稿", into: root,
            provider: provider
        ) { _ in }
        for i in sizes.indices {
            let url = out.appendingPathComponent("0\(i+1) - " + names[i] + ".png")
            let exported = try Raster.load(url)
            try check(exported.size == sizes[i])
            let expected = try Renderer(doc: original.pages[i].artwork, sources: bank).image()
            try check(try exported.encoded() == expected.encoded(), "page content and order")
        }
        let next = try await BatchExport.write(
            original, sources: bank, style: .init(), format: .jpeg, quality: 0.9, title: "发稿", into: root
        ) { _ in }
        try check(next != out && FileManager.default.fileExists(atPath: out.path))
        try check(!BatchExport.safeName("../../x:y").contains("/"))
        try await exportDestinations(original, bank, root)
        try await creatorExports(original, bank, root)
        await studio.home()
        studio.open(item, version: item.version)
        try await ready()
        try check(studio.publication == original)
        try check(try library.history(item.id).first?.pageCount == 3)
        studio.load([inputs[0], root.appendingPathComponent("missing.PNG"), inputs[1]], into: .appendPages)
        for _ in 0..<500 where studio.busy != nil { try await Task.sleep(for: .milliseconds(15)) }
        try check(studio.warning != nil && studio.publication == original)
        studio.warning = nil
        await studio.home()
        try library.delete(item.id)
        try check(try library.load(copy.id) == original)
        for ref in original.refs { try check(try library.assets.url(ref).checkResourceIsReachable()) }
        // A v1 project can gain new pages without losing the old document,
        // and an extracted page stays readable in the original editor.
        let prior = root.appendingPathComponent("prior.sbe")
        try Portable(name: "单张旧稿", document: a).write(prior, from: library.assets)
        studio.openFile(prior)
        try await ready()
        let id = studio.project!.id
        try check(studio.pageCount == 1 && studio.doc == a)
        studio.load(Array(inputs.suffix(2)), into: .appendPages)
        try await ready()
        try check(studio.project?.id == id && studio.pageCount == 3 && studio.publication.cover == a)
        guard await studio.save() else { throw StudioError(studio.warning ?? "测试保存失败") }
        let upgraded = try library.load(id)
        try check(upgraded.pages.count == 3 && upgraded.cover == a)
        try Portable(name: "抽取单页", document: upgraded.pages[1].artwork).write(
            root.appendingPathComponent("roundtrip/single-extracted.sbe"), from: library.assets)
        await studio.home()
        studio.newProject("manga")
        studio.load(inputs, into: .appendPages)
        try await ready()
        try check(studio.pageCount == 3 && studio.publication.pages.map(\.title) == names)
        await studio.home()
        studio.openFile(URL(fileURLWithPath: "Examples/三页漫画示例.sbe"))
        try await ready()
        try check(studio.pageCount == 3 && studio.publication.pages.allSatisfy { !$0.artwork.layers.isEmpty })
        await studio.home()
        print(
            "✓ Three-page import, page-specific undo, page operations, autosave, reopen, history, archive and ordered batch export"
        )
    }

    private static func exportDestinations(_ book: Publication, _ bank: ResourceSet, _ root: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("导出成品", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for bad in ["", ".png", "..", "../../name", "a/b", "a:b", "x\ny", String(repeating: "文", count: 53)] {
            try check((try? ExportDestination(name: bad, directory: folder.path)) == nil, "Invalid name")
        }
        try check((try? ExportDestination(name: "作品", directory: "relative")) == nil)
        try check((try? ExportDestination(name: "作品", directory: folder.path + "/missing")) == nil)
        let output = try ExportDestination(name: "  连载第 1 话.PnG ", directory: folder.path)
        try check(output.file(.jpeg).lastPathComponent == "连载第 1 话.jpg")
        let target = output.file(.png)
        let older = Data("preserve".utf8)
        try older.write(to: target)
        let renderer = Renderer(doc: book.cover, sources: bank)
        do {
            _ = try await output.write(renderer: renderer, style: .init(), format: .png, quality: 1, replace: false) { _ in }
            throw StudioError("不应覆盖已有文件")
        } catch is CocoaError {}
        try check(try Data(contentsOf: target) == older)
        let saved = try await output.write(renderer: renderer, style: .init(), format: .png, quality: 1, replace: true) { _ in }
        try check(try saved == target && Raster.load(saved).size == book.cover.rect.size)
        let batch = try await BatchExport.write(book, sources: bank, style: .init(), format: .png, quality: 1,
            title: output.stem, into: folder, filenamePrefix: output.stem) { _ in }
        let files = try fm.contentsOfDirectory(atPath: batch.path).sorted()
        try check(files == ["连载第 1 话-01.png", "连载第 1 话-02.png", "连载第 1 话-03.png"])
        try check(try !fm.contentsOfDirectory(atPath: folder.path).contains(where: { $0.hasPrefix(".manga-") }))
        print("✓ Direct export paths, validation, explicit overwrite, custom series filenames and cleanup")
    }
}
