import Foundation

extension Checks {
    static func storageUsage(_ dir: URL) throws {
        let root = dir.appendingPathComponent("usage-check")
        let library = try Library(root: root)
        let app = root.appendingPathComponent("Mock.app")
        let caches = root.appendingPathComponent("Cache")
        let fm = FileManager.default
        func add(_ path: URL, _ size: Int) throws {
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: size).write(to: path)
        }
        func scan() throws -> StorageReport {
            try StorageReport.measure(library, bundle: app, support: root, caches: caches)
        }
        try add(app.appendingPathComponent("Contents/Binary"), 302)
        try add(caches.appendingPathComponent("MangaStudio/CreatorExports/a"), 67)
        try add(root.appendingPathComponent("MangaStudio/BrowserExtension/x"), 19)
        try add(root.appendingPathComponent("unrelated.png"), 4000)
        try fm.createSymbolicLink(at: app.appendingPathComponent("link"), withDestinationURL: root)
        let empty = try scan()
        try check(empty.app == 302 && empty.extras == 86 && empty.projects.isEmpty && !empty.incomplete)
        let a = Project(name: "风", folder: try library.addFolder("春天"))
        let b = Project(name: "月亮")
        let shared = try library.assets.putPNG(Data(repeating: 2, count: 2001))
        let single = try library.assets.putPNG(Data(repeating: 3, count: 5000))
        _ = try library.assets.putPNG(Data(repeating: 4, count: 170))
        func save(_ project: Project, _ asset: AssetRef, text: String) throws {
            var art = Artwork()
            art.base = Element(.media(Media(size: CGSize(width: 320, height: 360), image: asset)), z: -1)
            art.fitMedia()
            var bubble = Balloon.make(style: "oval", canvas: art.rect)
            bubble.setText(text)
            art.layers = [Element(.bubble(bubble))]
            _ = try library.save(project, publication: Publication(art), thumbnail: Data([1, 2]), kind: "manual")
        }
        try save(a, shared, text: "初稿")
        try save(a, shared, text: "修改")
        try save(a, single, text: "新素材")
        try save(b, shared, text: "共用")
        let draft = EnglishStore(project: a.id, library: root, base: root)
        try add(draft.file, 255)
        let report = try scan()
        try check(report.projects.count == 2 && !report.incomplete)
        let first = report.projects[0], last = report.projects[1]
        try check(first.id == a.id && first.folder == "春天" && first.versions == 3 && first.translation == 255)
        try check(first.owned == 5000 && last.owned == 0 && first.shared + last.shared == 2001)
        try check(abs(first.shared - last.shared) == 1 && report.unassigned == 170)
        let database = try ["", "-wal", "-shm", "-journal"].reduce(Int64(0)) { n, suffix in
            let file = root.appendingPathComponent("library.sqlite3" + suffix)
            guard fm.fileExists(atPath: file.path) else { return n }
            return n + Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        try check(report.documents == first.total + last.total && report.total == database + 302 + 86 + 7001 + 170 + 255)
        try fm.removeItem(at: library.assets.url(shared))
        let incomplete = try scan()
        try check(incomplete.incomplete && incomplete.projects.allSatisfy { $0.missing == 1 })
        print("✓ 存储统计 · 空库、跨版本去重、跨项目分摊、英文草稿、数据库、缺失和无关文件")
    }
}
