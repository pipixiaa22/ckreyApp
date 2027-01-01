import Foundation
import PDFKit

extension Checks {
    /// Inspect serialized entries in physical order, without trusting their
    /// names as filesystem paths or using the production ZIP writer to read.
    private static func entries(_ file: URL) throws -> [(String, Data)] {
        guard let handle = archive_read_new() else { throw StudioError("ZIP 测试初始化失败") }
        defer { archive_read_free(handle) }
        try check(archive_read_support_format_zip(handle) == 0)
        try check(archive_read_open_filename(handle, file.path, 131072) == 0)
        var result = [(String, Data)]()
        while true {
            var entry: OpaquePointer?
            let rc = archive_read_next_header(handle, &entry)
            if rc == 1 { break }
            guard rc == 0, let entry, let name = archive_entry_pathname(entry),
                  (1...16_777_216).contains(archive_entry_size(entry)) else { throw StudioError("CBZ 条目无效") }
            var data = Data(count: Int(archive_entry_size(entry)))
            let count = data.withUnsafeMutableBytes { archive_read_data(handle, $0.baseAddress, $0.count) }
            try check(count == data.count)
            result.append((String(cString: name), data))
        }
        return result
    }

    private static func publicationMAE(_ a: CGImage, _ b: CGImage) throws -> Double {
        try check(a.size == b.size)
        let left = try Raster.context(a.size), right = try Raster.context(a.size)
        let area = CGRect(origin: .zero, size: a.size)
        left.picture(a, in: area)
        right.picture(b, in: area)
        left.flush()
        right.flush()
        let lhs = left.data!.assumingMemoryBound(to: UInt8.self)
        let rhs = right.data!.assumingMemoryBound(to: UInt8.self)
        var diff: Int64 = 0
        for y in 0..<a.height {
            for x in 0..<(4 * a.width) {
                diff += Int64(abs(Int(lhs[y * left.bytesPerRow + x]) - Int(rhs[y * right.bytesPerRow + x])))
            }
        }
        return Double(diff) / Double(4 * a.width * a.height)
    }

    static func publishing(_ root: URL) async throws {
        let folder = root.appendingPathComponent("出版验证", isDirectory: true)
        let store = try AssetStore(folder.appendingPathComponent("assets"))
        let original = try Portable.read(URL(fileURLWithPath: "Examples/望潮岬 · 十二页漫画.sbe"), into: store).publication
        let ids = try ExportPlan.parse("8,2,5,1,3,4,6,7,9-12", in: original)
        let pages = try original.pagesForExport(ids: ids)
        let provider = PageResourceProvider(store: store)
        let dest = try ExportDestination(name: "望潮岬 & <校样>.PDF", directory: folder.path)
        let style = FrameDesign(style: 4, caption: "望潮岬 · 试印", factor: 0.6)
        let pdf = PublicationExport(format: .pdf)
        let cbz = PublicationExport(format: .cbz)
        let url = try await pdf.write(pages, numbers: original.pageNumbers, provider: provider, style: style,
                                      destination: dest, replace: false)
        let zip = try await cbz.write(pages, numbers: original.pageNumbers, provider: provider, style: style,
                                      destination: dest, replace: false)
        guard let document = PDFDocument(url: url) else { throw StudioError("PDFKit 无法打开 PDF") }
        try check(document.pageCount == 12 && url.lastPathComponent == "望潮岬 & <校样>.pdf")
        let files = try entries(zip)
        try check(files.map(\.0) == (1...12).map { String(format: "%03d.png", $0) } + ["ComicInfo.xml"])
        let xml = try XMLDocument(data: files.last!.1)
        try check(xml.rootElement()?.elements(forName: "Title").first?.stringValue == dest.stem)
        try check(xml.rootElement()?.elements(forName: "PageCount").first?.stringValue == "12")
        var error = 0.0
        for (i, page) in pages.enumerated() {
            let renderer = try await provider.renderer(page, number: original.pageNumbers[page.id]!,
                                                       playhead: nil, preview: false)
            let delta = try autoreleasepool { () throws -> Double in
                let reference = try style.render(renderer)
                guard let pdfPage = document.page(at: i), let pageRef = pdfPage.pageRef,
                      let source = CGImageSourceCreateWithData(files[i].1 as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
                else { throw StudioError("出版物页面读取失败") }
                try check(pdfPage.bounds(for: .mediaBox).size == reference.size)
                try check(try publicationMAE(reference, image) == 0, "CBZ 输出顺序与原始像素")
                let decoded = try Raster.make(reference.size) { c in
                    c.translateBy(x: 0, y: CGFloat(c.height))
                    c.scaleBy(x: 1, y: -1)
                    c.drawPDFPage(pageRef)
                }
                return try publicationMAE(reference, decoded)
            }
            error = max(error, delta)
        }
        try check(error < 0.05, "PDF 像素平均误差 \(error)")
        let mixed = [pages[1], PublicationPage(Artwork())]
        let mixedFile = try await pdf.write(mixed, numbers: [:], provider: provider,
            style: .init(keepSize: true, factor: 0.35), destination: dest, replace: true)
        let mixedDocument = PDFDocument(url: mixedFile)
        for (i, page) in mixed.enumerated() {
            let expected = FrameDesign(keepSize: true, factor: 0.35).outputSize(page.artwork.rect.size)
            try check(mixedDocument?.page(at: i)?.bounds(for: .mediaBox).size == expected)
        }
        let single = try await PublicationExport(format: .cbz, images: .jpeg, includeMetadata: false)
            .write([pages[0]], numbers: [:], provider: provider, style: style, destination: dest, replace: true)
        let jpeg = try entries(single)
        try check(jpeg.map(\.0) == ["001.jpg"] && jpeg.first?.1.starts(with: [0xff, 0xd8]) == true)
        let web = try await PublicationExport(format: .cbz, images: .webp, includeMetadata: false)
            .write([pages[0]], numbers: [:], provider: provider, style: style, destination: dest, replace: true)
        let webFiles = try entries(web)
        try check(webFiles.map(\.0) == ["001.webp"] && webFiles.first?.1.starts(with: "RIFF".utf8) == true)
        var moviePage = Artwork()
        let ref = AssetRef(String(repeating: "a", count: 64) + ".mp4")
        moviePage.base = Element(.media(Media(size: CGSize(width: 320, height: 180), video: ref)), z: -1)
        for format in [pdf, cbz] {
            do {
                _ = try await format.write([pages[0], PublicationPage(moviePage)], numbers: [:], provider: provider,
                                           style: style, destination: dest, replace: true)
                throw StudioError("不应允许视频页打包")
            } catch let error as StudioError {
                try check(error.localizedDescription.contains("仅支持静态页面"))
            }
            let existing = dest.bookURL(format.format)
            let prior = try Data(contentsOf: existing)
            let task = Task {
                try await format.write(pages, numbers: [:], provider: provider, style: style,
                                       destination: dest, replace: true) { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            do { _ = try await task.value; throw StudioError("取消后错误提交") } catch is CancellationError {}
            try check(try Data(contentsOf: existing) == prior)
            try check(try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .allSatisfy { !$0.hasPrefix(".manga-book-") })
        }
        print("✓ PDFKit 12 页尺寸与内容、混合页面、CBZ 顺序和像素、可选元数据、取消保留原文件，最大页 MAE \(error)")
        try subtitles(original, pages: pages, store: store, folder: folder)
        try browserRegistration(folder)
    }

    private static func subtitles(_ book: Publication, pages: [PublicationPage], store: AssetStore, folder: URL) throws {
        var draft = FilmDraft(pages: pages)
        draft.scenes[0].lead += 23
        draft.scenes[0].cues.append(FilmCue(text: "旁白 １２\n\n第二行", pronunciation: "旁白十二第二行"))
        let plan = try FilmPlan(book: book, draft: draft, store: store)
        let data = try FilmSubtitles.data(plan)
        let text = String(decoding: data, as: UTF8.self)
        let parts = text.components(separatedBy: "\n\n").filter { !$0.isEmpty }
        let lines = plan.shots.flatMap(\.lines)
        try check(parts.count == lines.count && plan.shots.count == 12 && text.contains("旁白 １２\n第二行"))
        func millis(_ text: String) throws -> Int {
            let components = text.split(whereSeparator: { $0 == ":" || $0 == "," }).compactMap { Int($0) }
            try check(components.count == 4)
            return ((components[0] * 60 + components[1]) * 60 + components[2]) * 1000 + components[3]
        }
        var previous = 0, largest = 0
        for (i, block) in parts.enumerated() {
            let rows = block.components(separatedBy: "\n")
            try check(rows.count >= 3 && rows[0] == String(i + 1))
            let range = rows[1].components(separatedBy: " --> ")
            try check(range.count == 2)
            let start = try millis(range[0]), end = try millis(range[1])
            try check(start >= previous && end > start)
            largest = max(largest, abs(start * 48 - lines[i].start), abs(end * 48 - lines[i].end))
            previous = end
        }
        try check(largest <= 48)
        let movie = folder.appendingPathComponent("测试.mp4")
        let sidecar = FilmSubtitles.url(beside: movie)
        let prior = Data("原字幕".utf8)
        try prior.write(to: sidecar)
        var published = false
        do {
            try FilmSubtitles(replace: false).publish(data, beside: movie) { published = true }
        } catch is StudioError {}
        let untouched = try Data(contentsOf: sidecar)
        try check(!published && untouched == prior, "未经确认不得覆盖同名字幕")
        do {
            try FilmSubtitles(replace: true).publish(data, beside: movie) { throw CancellationError() }
            throw StudioError("应回滚已暂存的字幕")
        } catch is CancellationError {}
        try check(try Data(contentsOf: sidecar) == prior)
        try FilmSubtitles(replace: true).publish(data, beside: movie) {}
        try check(try Data(contentsOf: sidecar) == data)
        print("✓ SRT 12 镜头 \(lines.count) 句，最大时间误差 \(Double(largest) / 48) ms，替换失败回滚")
    }

    private static func browserRegistration(_ root: URL) throws {
        let support = root.appendingPathComponent("mock-support")
        let fm = FileManager.default
        let source = URL(fileURLWithPath: "DouyinImport", isDirectory: true)
        let moved = root.appendingPathComponent("另一个版本.app/Contents/Resources/DouyinImport", isDirectory: true)
        try fm.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: moved)
        let installed = try CreatorExtension.install(support: support, bundled: source)
        try check(installed == CreatorExtension.folder(in: support))
        try check(fm.contentsEqual(atPath: installed.path, andPath: source.path))
        let manifest = moved.appendingPathComponent("manifest.json")
        var next = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as! [String: Any]
        next["version"] = "90.0.0"
        try JSONSerialization.data(withJSONObject: next).write(to: manifest)
        try Data("// Updated".utf8).write(to: moved.appendingPathComponent("open.js"))
        let executable = moved.deletingLastPathComponent().appendingPathComponent("NewApp")
        let origin = "chrome-extension://fmbpemildnomkandbglmfnkhlomkbfgb/"
        try check(CreatorExtension.origin == origin)
        let expected: [CreatorBrowser: String] = [.chrome: "Google/Chrome", .edge: "Microsoft Edge",
            .brave: "BraveSoftware/Brave-Browser", .arc: "Google/Chrome", .chromium: "Chromium"]
        for (browser, prefix) in expected {
            for video in [true, false] {
                try CreatorHost.register(browser: browser, video: video, support: support, bundled: source)
                try CreatorHost.register(browser: browser, video: video, support: support, bundled: moved, executable: executable)
                let name = video ? "local.mangastudio.film" : CreatorHost.name
                let path = support.appendingPathComponent(prefix + "/NativeMessagingHosts/" + name + ".json")
                let object = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any]
                try check(object?["allowed_origins"] as? [String] == [origin])
                try check(object?["path"] as? String == executable.path)
                try check(object?["name"] as? String == name)
            }
        }
        try check(try CreatorExtension.install(support: support, bundled: source) == installed)
        try check(fm.contentsEqual(atPath: installed.path, andPath: moved.path), "切换旧版应用不应降级已安装扩展")
        let valid = try Data(contentsOf: installed.appendingPathComponent("manifest.json"))
        for key in [nil, "d3Jvbmc="] as [String?] {
            next["key"] = key
            try JSONSerialization.data(withJSONObject: next).write(to: manifest)
            try check((try? CreatorExtension.install(support: support, bundled: moved)) == nil)
            try check(try Data(contentsOf: installed.appendingPathComponent("manifest.json")) == valid)
        }
        try check(CreatorBrowser.select(nil, from: [.edge, .chrome]) == .chrome)
        try check(CreatorBrowser.select("Brave", from: [.edge, .chrome, .brave]) == .brave)
        try check(CreatorBrowser.select("Arc", from: [.edge]) == .edge)
        print("✓ Chrome、Edge、Brave、Arc、Chromium 固定扩展 ID、版本迁移与隔离原生消息清单")
    }
}
