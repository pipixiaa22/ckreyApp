import AppKit

extension Checks {
    static func publishingBenchmark(_ root: URL) async throws {
        let store = try AssetStore(root.appendingPathComponent("publication-assets"))
        let url = URL(fileURLWithPath: "Examples/望潮岬 · 十二页漫画.sbe")
        let original = try Portable.read(url, into: store).publication
        let ids = try ExportPlan.parse("8,2,5,1,3,4,6,7,9-12", in: original)
        let book = Publication(pages: try original.pagesForExport(ids: ids))
        var style = FrameDesign(style: 4, caption: "望潮岬 · 试印")
        style.factor = 0.6
        let provider = PageResourceProvider(store: store)
        let kind = ProcessInfo.processInfo.environment["BOOK_OUTPUT"] ?? "png"
        let sampler = FilmBench.Sampler()
        let begin = ProcessInfo.processInfo.systemUptime
        let file: URL
        if kind == "png" {
            file = try await BatchExport.write(book, sources: .init(), style: style, format: .png, quality: 1,
                                               title: "望潮岬", into: root, provider: provider) { _ in }
        } else if let format = PublicationFormat(rawValue: kind) {
            let destination = try ExportDestination(name: "望潮岬", directory: root.path)
            file = try await PublicationExport(format: format).write(book.pages, numbers: original.pageNumbers,
                provider: provider, style: style, destination: destination, replace: false)
        } else if kind == "srt" {
            let plan = try FilmPlan(book: book, draft: FilmDraft(pages: book.pages), store: store)
            file = root.appendingPathComponent("望潮岬.srt")
            try FilmSubtitles.data(plan).write(to: file, options: .atomic)
        } else { throw StudioError("请检查待测格式") }
        let elapsed = ProcessInfo.processInfo.systemUptime - begin
        let paths = (try? FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil)) ?? [file]
        let bytes = try paths.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        print(String(format: "publication,%@,%d,%.6f,%.3f,%d", kind, book.pages.count, elapsed, sampler.peak, bytes))
    }


    static func stripBenchmark(_ root: URL) async throws {
        let store = try AssetStore(root.appendingPathComponent("strip-assets"))
        let format: OutputFormat = CommandLine.arguments.contains("--webp") ? .webp : .png
        let n = format == .webp ? 4 : 10
        let size = CGSize(width: 2000, height: 4000)
        let picture = try StoryFixture.landscape(3)
        let ref = try store.putPNG(picture.encoded())
        let pages = (0..<n).map { i in
            var art = Artwork()
            art.base = Element(.media(Media(size: size, image: ref)), z: -1)
            art.fitMedia()
            var bubble = Balloon.make(style: "oval", canvas: art.rect)
            bubble.ink_seed = 1
            bubble.setText("第 \(i + 1) 页，灯塔。")
            art.layers = [Element(.bubble(bubble), at: CGPoint(x: 950, y: 530 + i * 200))]
            return PublicationPage(art)
        }
        let destination = try ExportDestination(name: "strip", directory: root.path)
        let sampler = FilmBench.Sampler()
        let start = ProcessInfo.processInfo.systemUptime
        let url = try await StripOptions().write(pages, numbers: [:], provider: PageResourceProvider(store: store),
            style: FrameDesign(), format: format, quality: 1, destination: destination, replace: true) { _ in }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print("strip,\(format.ext),\(elapsed),\(Double(usage.ru_maxrss) / 1048576),\(sampler.peak)")
        let result = try Raster.load(url)
        try check(result.width == 2000 && result.height == 4000 * n)
    }

    @MainActor static func exportPlan(_ root: URL) async throws {
        let lib = try Library(root: root.appendingPathComponent("export-plan"))
        let provider = PageResourceProvider(store: lib.assets)
        let fm = FileManager.default
        var pages = try (0..<12).map { i -> PublicationPage in
            let image = try Raster.make(CGSize(width: 400 + i * 8, height: 360)) { c in
                c.fill(
                    CGRect(x: 0, y: 0, width: 640, height: 360), color: String(format: "#%06x", (i + 1) * 617149).ink)
            }
            let input = try MediaImport.prepare(image, name: "封面\(i + 1).png", store: lib.assets)
            return PublicationPage(input)
        }
        let movie = root.appendingPathComponent("test.mp4")
        if fm.fileExists(atPath: movie.path) {
            let clip = try await MediaImport.load(movie, into: lib.assets)
            pages[3] = PublicationPage(clip)
            pages[3].artwork.base?.media.trim = [6, 18]
        }
        let original = Publication(pages: pages)
        var revised = original
        revised.pages[4].artwork.base?.media.adjustments = Adjustments(contrast: 23)
        try check(original.sameCover(as: revised))
        revised.pages[1].artwork.base?.media.adjustments = Adjustments(temperature: 24)
        try check(!original.sameCover(as: revised))
        let active = try await provider.resources(for: pages[0], number: 1, purpose: .editing)
        lib.assets.decoded.activate(active)
        let reuse = try await active.originals(for: pages[0], number: 1, provider: provider)
        let originalRef = pages[0].artwork.base!.ref!
        try check(active[originalRef] === reuse[originalRef], "导出应复用活跃原图")
        let cancelFolder = root.appendingPathComponent("cancel-batch")
        try fm.createDirectory(at: cancelFolder, withIntermediateDirectories: false)
        let batchTask = Task {
            try await BatchExport.write(Publication(pages: Array(pages.prefix(3))), sources: active,
                style: .init(), format: .png, quality: 1, title: "取消", into: cancelFolder, provider: provider) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await batchTask.value; throw StudioError("取消批量导出后仍写出文件") } catch is CancellationError {}
        try check(try fm.contentsOfDirectory(atPath: cancelFolder.path).isEmpty)
        let ids = pages.map(\.id)
        let result = try ExportPlan.parse("3,1-3,5", in: original)
        try check(result == [ids[2], ids[0], ids[1], ids[4]])
        try check(try ExportPlan.parse(" 2， 5 - 7 10 ", in: original) == [ids[1], ids[4], ids[5], ids[6], ids[9]])
        for bad in [
            "", " ", "0", "-1", "1,,2", "1, ,2", ",2", "1,", "3-2", "3-", "3--4", "2-4-5", "13",
            "1-999999999999999999999", "1.5", "3+4",
        ] {
            try check((try? ExportPlan.parse(bad, in: original)) == nil, "无效页码 \(bad)")
        }
        for bad in [[], [ids[0], ids[0]], [UUID()]] {
            try check((try? original.pagesForExport(ids: bad)) == nil)
        }
        try check((try? original.orderedForExport(result)) == nil)
        var plan = ExportPlan(scope: .specified, orderedIDs: result, revision: 20)
        try check(plan.previewID == ids[2] && plan.count == 4)
        plan.preview(3)
        try check(plan.previewID == ids[4])
        plan.move(ids[4], to: 0)
        try check(plan.previewID == ids[4])
        plan.toggle(ids[2])
        plan.toggle(ids[2])
        try check(plan.numbers(in: original) == "5,1,2,3")
        plan.restoreOrder(in: original)
        try check(plan.numbers(in: original) == "1,2,3,5")
        try check((try? plan.resolve(in: original, revision: 21)) == nil)
        plan.replace(try ExportPlan.parse("8，2，5", in: original))
        let selected = try plan.resolve(in: original, revision: 20)
        try check(selected.pages == [pages[7], pages[1], pages[4]])
        try check(selected.pages.allSatisfy { $0.artwork.videos.isEmpty })
        let out = try await BatchExport.write(
            selected, sources: .init(), style: .init(), format: .png, quality: 1,
            title: "选页", into: root, provider: provider, pageNumbers: original.pageNumbers
        ) { _ in }
        let files = try fm.contentsOfDirectory(atPath: out.path).sorted()
        try check(files == ["01 - 封面8.png", "02 - 封面2.png", "03 - 封面5.png"])
        let job = CreatorExport(platforms: [.douyin, .kuaishou], count: selected.pages.count, format: .png, root: root)
        defer { job.remove() }
        let dummy = Renderer(doc: pages[0].artwork, sources: .init())
        try await job.prepare(
            current: dummy, batch: selected, style: .init(), quality: 1, provider: provider,
            pageNumbers: original.pageNumbers
        ) { _ in }
        for i in files.indices {
            let output = out.appendingPathComponent(files[i])
            let data = try Data(contentsOf: output)
            try check(try data == Data(contentsOf: job.folder.appendingPathComponent("\(i + 1).png")))
            try check(try Raster.load(output).size == selected.pages[i].artwork.rect.size)
        }
        let cancel = CreatorExport(platforms: [.douyin], count: 3, format: .png, root: root)
        let cancelled = Task {
            try await cancel.prepare(
                current: dummy, batch: selected, style: .init(), quality: 1,
                provider: provider, pageNumbers: original.pageNumbers
            ) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do { try await cancelled.value; throw StudioError("平台导出应取消") } catch is CancellationError {}
        try check(!fm.fileExists(atPath: cancel.folder.path))
        if let clip = pages[3].artwork.base, clip.media.video != nil {
            let page = pages[3]
            let head = RecordedFrame(clip: clip.id, frame: 13)
            let session = Studio(library: lib)
            session.enter(Project(name: "视频切页"), original, try await MediaImport.open(original, store: lib.assets))
            lib.assets.decoded.handlePressure(true)
            session.goToPage(3)
            for _ in 0..<500 where session.loadingPage { try await Task.sleep(for: .milliseconds(10)) }
            try check(session.player.frame == 6)
            session.player.seek(13)
            session.goToPage(0)
            session.goToPage(3)
            session.goToPage(2)
            try check(session.recordedFrame(for: page.id)?.frame == 13, "快速经过视频页时不能覆盖已记录帧")
            lib.assets.decoded.handlePressure(false)
            let preview = try await provider.renderer(page, number: 4, playhead: head, preview: true)
            let still = try await provider.renderer(page, number: 4, playhead: head, preview: false)
            let first = try await provider.renderer(page, number: 4, playhead: nil, preview: false)
            try check(try still.image().encoded() == preview.image().encoded())
            try check(try first.image().encoded() != preview.image().encoded())
            let mixed = Publication(pages: [pages[0], page])
            let mixedOutput = try await BatchExport.write(
                mixed, sources: .init(), style: .init(), format: .jpeg, quality: 0.8,
                title: "混合", into: root, filenamePrefix: "两页", provider: provider
            ) { _ in }
            try check(try fm.contentsOfDirectory(atPath: mixedOutput.path).sorted() == ["两页-01.jpg", "两页-02.mp4"])
            let platform = CreatorExport(platforms: [.kuaishou], count: 2, format: .png, root: root)
            do {
                try await platform.prepare(
                    current: dummy, batch: mixed, style: .init(), quality: 1,
                    provider: provider, pageNumbers: original.pageNumbers
                ) { _ in }
                throw StudioError("图文不能批量包含视频")
            } catch {
                try check(
                    error.localizedDescription.contains("原第 4 页") && error.localizedDescription.contains("输出第 2 张"))
            }
        }
        var problem = selected
        var bubble = Balloon.make(style: "oval", canvas: problem.cover.rect)
        bubble.setFont("未安装的测试字体", size: 44)
        bubble.layoutOptions?.minimumSize = 40
        bubble.setText(String(repeating: "太长！", count: 30))
        problem.pages[2].artwork.layers.append(Element(.bubble(bubble)))
        let warnings = ExportWarning.scan(
            problem, numbers: original.pageNumbers, fonts: .init(families: ["PingFang SC"]))
        try check(warnings.count == 1 && warnings[0].outputIndex == 3 && warnings[0].number == 5)
        try check(warnings[0].message.contains("文字超出") && warnings[0].message.contains("未安装的测试字体"))
        try check(original.pages == pages)
        try await largePlatformImage(root)
        print(
            "✓ E01 Range parser, stale plans, 8/2/5 names and pixels, mixed video, preflight, mock platform limits and cancellation"
        )
    }

    private static func largePlatformImage(_ root: URL) async throws {
        // High-entropy opaque RGB yields a real encoded PNG over 15 MB.
        let image = try Raster.make(CGSize(width: 2520, height: 2220)) { c in
            var value: UInt32 = 87
            for row in 0..<c.height {
                let pixels = c.data!.advanced(by: row * c.bytesPerRow).assumingMemoryBound(to: UInt32.self)
                for column in 0..<c.width {
                    value = value &* 1664525 &+ 1013904223
                    pixels[column] = 0xff000000 | (value >> 8)
                }
            }
        }
        let ref = AssetRef(String(repeating: "a", count: 64) + ".png")
        var art = Artwork()
        art.base = Element(.media(Media(size: image.size, image: ref)))
        art.fitMedia()
        let page = PublicationPage(art)
        let renderer = Renderer(doc: art, sources: ResourceSet(values: [ref: SourceImage(image: image)]))
        let job = CreatorExport(platforms: [.kuaishou, .douyin], count: 1, format: .png, root: root)
        defer { job.remove() }
        do {
            try await job.prepare(
                current: renderer, batch: nil, style: .init(), quality: 1,
                pageNumbers: [page.id: 8], singlePage: page
            ) { _ in }
            throw StudioError("超过平台限制的成品未被拦截")
        } catch {
            try check(
                error.localizedDescription.contains("15 MB") && error.localizedDescription.contains("原第 8 页"),
                error.localizedDescription)
            try check(!FileManager.default.fileExists(atPath: job.folder.path))
        }
    }
}
