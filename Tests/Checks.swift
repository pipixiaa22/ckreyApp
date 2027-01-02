import CoreGraphics
import Foundation

func check(_ condition: @autoclosure () throws -> Bool, _ hint: String = #function, line: Int = #line) throws {
    if try !condition() { throw StudioError("测试失败 \(hint) 第 \(line) 行") }
}

@main struct Checks {
    @MainActor static func settled(_ studio: Studio) async throws {
        await studio.catalogTask?.value
        for _ in 0..<5000 where studio.busy != nil { try await Task.sleep(for: .milliseconds(2)) }
        try check(studio.busy == nil, "后台操作未完成")
    }

    static func main() async {
        do { try await run() } catch {
            print("✗", error)
            exit(1)
        }
    }
    static func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        try await softwareUpdates()
        try await updateInstallation(root)
        if CommandLine.arguments.contains("--install-fixture") {
            try await packagedUpdate(root, online: CommandLine.arguments.contains("--online"))
            return
        }
        Lettering.registerFonts()
        try storageUsage(root)
        try await smartStorage(root)
        if CommandLine.arguments.contains("--storage-only") { return }
        try englishFitting()
        try await englishExport(root)
        if CommandLine.arguments.contains("--english-only") { return }
        if CommandLine.arguments.contains("--publication-only") {
            try await publishing(root)
            return
        }
        if CommandLine.arguments.contains("--publication-benchmark") {
            try await publishingBenchmark(root)
            return
        }
        if CommandLine.arguments.contains("--strip-benchmark") {
            try await stripBenchmark(root)
            return
        }
        if CommandLine.arguments.contains("--device-voice") {
            try await voiceInput(root, verifyTap: true)
            try await systemVoice(root)
            try await localAlignmentChecks(root)
            try await localVoiceTransactions(root, render: true)
            return
        }
        if CommandLine.arguments.contains("--voice-benchmark") {
            try await voiceBenchmark(root)
            return
        }
        if CommandLine.arguments.contains("--motion-only") {
            try await motionChecks(root)
            return
        }
        if CommandLine.arguments.contains("--v4-frames") {
            try await FilmBench.compatibility(root)
            return
        }
        if CommandLine.arguments.contains("--film-benchmark") {
            try await FilmBench.run(root)
            return
        }
        if CommandLine.arguments.contains("--film-example") {
            try await filmExample(root)
            return
        }
        if CommandLine.arguments.contains("--film-frame-cache") {
            try await filmFrameStress(root)
            return
        }
        if CommandLine.arguments.contains("--film-only") {
            try await filmChecks(root)
            return
        }
        if CommandLine.arguments.contains("--benchmark") {
            try Benchmark.run(root)
            return
        }
        try await structuralHistory(root)
        try await pageResources(root)
        try editingFormat(root)
        try bezierTails(root)
        try lettering(root)
        try await fitting(root)
        try await fontRepairs(root)
        try await dialogueFlow(root)
        try await exportPlan(root)
        try await publishing(root)
        try await workflow(root)
        try await layerFlow(root)
        try await polish(root)
        try await clipboardAssets(root)
        try pages()
        try database(root)
        try folderUpgrade(root)
        try await settingsFlow(root)
        try await libraryConcurrency(root)
        try await transactionValidation(root)
        try archives(root)
        try invalidData(root)
        try imageChecks(root)
        try photoPixels()
        try await photoFlow(root)
        try await editing(root)
        try await publicationFlow(root)
        try await video(root)
        try await renderedText(root)
        try await filmChecks(root)
        try await motionChecks(root)
        try await voiceInput(root)
        try await localAlignmentChecks(root)
        try await localVoiceTransactions(root, render: false)
        print("✓ All native checks passed")
    }
    static func pages() throws {
        var p = Page(manga: true)
        try check(p.panels.count == 2 && p.panels[0].rect.height == 960)
        for angle in [-60, -25, 0, 12, 40, 85] {
            p.layout.split_angle = CGFloat(angle)
            p.rebuild()
            let d = p.divider
            var l = p.layout
            (l.split_ratio, l.split_angle) = d.dragged(.left, dy: 180, snap: 0)
            try check(abs(DividerGeometry(l).right.y - d.right.y) < 0.001)
            (l.split_ratio, l.split_angle) = d.dragged(.right, dy: -777, snap: 0)
            try check(abs(DividerGeometry(l).left.y - d.left.y) < 0.001)
            try check(p.valid)
        }
        var count = 0
        func verify(_ p: Page) throws {
            try check(p.valid)
            for (i, a) in p.panels.enumerated() {
                try check(CGRect(origin: .zero, size: p.size).padded(0.01).contains(a.rect))
                for b in p.panels.dropFirst(i + 1) {
                    try check(!a.rect.padded(-0.01).intersects(b.rect))
                }
            }
            count += 1
        }
        for n in [4, 6, 7, 8] {
            p.layout.panel_count = n
            for i in 0..<50 {
                p.seed = i
                p.layout.variation = i * 2
                p.rebuild()
                try verify(p)
            }
        }
        p = Page(manga: false)
        for n in 2...9 {
            p.layout.photo_count = n
            for r in Layout.ratios {
                p.layout.aspect_ratio = r
                for t in Layout.templates {
                    p.layout.layout_type = t
                    for i in 0...10 {
                        p.seed = i
                        p.layout.gap = i * 12
                        p.layout.margin = i * 16
                        p.rebuild()
                        try verify(p)
                    }
                }
            }
        }
        p.panels[8].image = AssetRef("keep")
        p.panels[8].settings.darken = 53
        p.layout.photo_count = 2
        p.rebuild()
        try check(p.panels.contains { $0.image?.asset == "keep" && $0.settings.darken == 53 })
        print("✓ \(count) layouts, split pivots and photo retention")
    }
    static func database(_ root: URL) throws {
        let lib = try Library(root: root.appendingPathComponent("db"))
        let folder = try lib.addFolder("画册")
        let p = Project(name: "测试", folder: folder)
        var d = Artwork()
        d.layers = [Element(.bubble(Balloon()))]
        let thumb = Data([0, 1, 2])
        let a = try lib.save(p, publication: Publication(d), thumbnail: thumb, kind: "auto")
        d.layers[0].bubble.text = "自动"
        try check(try lib.save(p, publication: Publication(d), thumbnail: thumb, kind: "auto", previousAuto: a) == a)
        try check(try lib.save(p, publication: Publication(d), thumbnail: thumb, kind: "manual") == a)
        d.layers[0].bubble.text = "新稿"
        try check(try lib.save(p, publication: Publication(d), thumbnail: thumb, kind: "auto", previousAuto: a) != a)
        try check(try lib.load(p.id, version: a).cover.layers[0].bubble.text == "自动")
        for i in 0..<36 {
            d.layers[0].bubble.text = String(i)
            try lib.save(p, publication: Publication(d), thumbnail: thumb, kind: "manual")
        }
        try check(try lib.history(p.id).count == 31)
        try lib.renameFolder(folder, "旅途")
        try check(try lib.folders().first?.name == "旅途")
        try lib.rename(p.id, "旅行相册")
        try check(try lib.list().first?.name == "旅行相册")
        try lib.move(p.id, to: nil)
        try check(try lib.list().first?.folder == nil)
        try lib.move(p.id, to: folder)
        let copy = try lib.duplicate(lib.list()[0], name: "新副本")
        try check(copy.folder == folder && copy.name == "新副本")
        try lib.removeFolder(folder)
        try lib.delete(p.id)
        try check(try lib.list().count == 1 && lib.list()[0].folder == nil && lib.load(copy.id).cover == d)
        print("✓ SQLite transactions, checkpoints, history limit and project copies")
    }
    static func archives(_ root: URL) throws {
        let lib = try Library(root: root.appendingPathComponent("native"))
        let out = root.appendingPathComponent("roundtrip")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let fm = FileManager.default
        var files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let samples = try fm.contentsOfDirectory(
            at: URL(fileURLWithPath: "Examples/Single"), includingPropertiesForKeys: nil)
        try check(samples.filter { $0.pathExtension == "sbe" }.count >= 3, "缺少单页示例工程")
        files += samples
        var images = [String: CGImage]()
        for url in files where url.pathExtension == "sbe" && url.lastPathComponent != "tampered.sbe" {
            do {
                let archive = try Portable.read(url, into: lib.assets)
                let doc = archive.publication.cover
                var bank = ResourceSet()
                for ref in doc.refs where !ref.isMovie {
                    bank.values[ref] = SourceImage(image: try Raster.load(lib.assets.url(ref)))
                }
                let renderer = Renderer(doc: doc, sources: bank)
                let result = try renderer.image(maxEdge: 640)
                images[archive.name] = result
                try result.encoded().write(
                    to: root.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".png"))
                let dest = out.appendingPathComponent(url.lastPathComponent)
                try archive.write(dest, from: lib.assets)
                let back = try Portable.read(dest, into: lib.assets)
                try check(doc == back.publication.cover, url.lastPathComponent)
            } catch {
                print("✗", url.lastPathComponent, error)
                throw error
            }
        }
        let gallery = try Raster.make(CGSize(width: 1200, height: 900)) { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 900), color: "#ffffff".ink)
            for (i, name) in Balloon.styles.enumerated() {
                if let img = images[name] {
                    let box = CGRect(x: i % 4 * 300, y: i / 4 * 180, width: 300, height: 180)
                    ctx.saved {
                        ctx.clip(to: box.padded(-2))
                        ctx.picture(img, in: CGRect(center: box.center, size: CGSize(width: 600, height: 450)))
                    }
                }
            }
        }
        try gallery.encoded().write(to: root.appendingPathComponent("grid.png"))
        if fm.fileExists(atPath: root.appendingPathComponent("old").path) {
            let old = root.appendingPathComponent("old", isDirectory: true)
            let database = old.appendingPathComponent("library.sqlite3")
            let original = try Data(contentsOf: database)
            try check(try lib.migrate(old) == 24)
            try check(try lib.migrate(old) == 0)
            try check(try Data(contentsOf: database) == original, "只读导入不得更改旧版数据库")
        }
        print("✓ Legacy SBE import, export, round trips and library migration")
    }
}
