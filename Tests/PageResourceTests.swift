import AppKit

extension Checks {
    @MainActor static func pageResources(_ root: URL) async throws {
        let fm = FileManager.default
        let lib = try Library(root: root.appendingPathComponent("资源测试"))
        let store = lib.assets
        let provider = PageResourceProvider(store: store)
        let originalSize = CGSize(width: 1800, height: 823)
        let pages = try (0..<8).map { i in
            let image = try Raster.make(originalSize) { c in
                c.fill(CGRect(origin: .zero, size: originalSize), color: String(format: "#%06x", (i + 1) * 927731).ink)
            }
            return PublicationPage(try MediaImport.prepare(image, name: "测试图片\(i).png", store: store))
        }
        let book = Publication(pages: pages)
        let opened = try await MediaImport.open(book, store: store, pageID: pages[5].id)
        try check(Set(opened.values.keys) == pages[5].artwork.refs)
        let thumb = try await provider.resources(for: pages[5], number: 6, purpose: .thumbnail)
        guard let small = thumb.values.values.first else { throw StudioError("缺少缩略图") }
        try check(small.image.size.long == 256 && small.originalSize == originalSize)
        var rejected = false
        do { _ = try await thumb.originals(for: pages[5], number: 6, provider: nil) } catch { rejected = true }
        try check(rejected, "禁止以预览图导出")
        let tiny = try Raster.make(CGSize(width: 90, height: 100)) { _ in }
        let tinyPage = PublicationPage(try MediaImport.prepare(tiny, name: "小图", store: store))
        let preview = try await provider.resources(for: tinyPage, number: 1, purpose: .thumbnail)
        let tinyRender = Renderer(doc: tinyPage.artwork, sources: preview)
        try check((try? FrameDesign().imageData(tinyRender, format: .png, quality: 1)) == nil, "未缩小的预览也不能用于成品")
        let studio = Studio(library: lib)
        let item = Project(name: "按页加载")
        let version = try lib.save(item, publication: book, thumbnail: Data(), kind: "manual")
        let bank = try await MediaImport.open(book, store: store)
        studio.enter(item, book, bank)
        store.decoded.handlePressure(true)
        try check(provider.cached(book.cover) == nil && !store.decoded.canPrefetch)
        for i in [1, 7, 4, 3, 6, 0, 2] { studio.goToPage(i) }
        @MainActor func loaded() async throws {
            for _ in 0..<500 where studio.loadingPage { try await Task.sleep(for: .milliseconds(10)) }
            try check(!studio.loadingPage && studio.resourceProblem == nil, studio.resourceProblem ?? "读取超时")
            try check(Set(studio.sources.values.keys) == studio.doc.refs)
        }
        try await loaded()
        try check(studio.currentPage.id == pages[2].id)
        studio.removePage(pages[2].id)
        studio.undo()
        try await loaded()
        try check(studio.currentPage.id == pages[2].id)
        let missing = try store.url(pages[7].artwork.base!.ref!)
        let held = root.appendingPathComponent("离线测试")
        try fm.moveItem(at: missing, to: held)
        let location = root.appendingPathComponent("失败与取消")
        try fm.createDirectory(at: location, withIntermediateDirectories: true)
        let subset = Publication(pages: [pages[0], pages[7]])
        rejected = false
        do {
            _ = try await BatchExport.write(
                subset, sources: .init(), style: .init(), format: .png, quality: 1,
                title: "离线", into: location, provider: provider, pageNumbers: [pages[7].id: 8]
            ) { _ in }
        } catch {
            rejected = error.localizedDescription.contains("第 8 页") && error.localizedDescription.contains("测试图片7")
        }
        try check(rejected && (try fm.contentsOfDirectory(atPath: location.path)).isEmpty)
        studio.goToPage(7)
        for _ in 0..<500 where studio.loadingPage { try await Task.sleep(for: .milliseconds(10)) }
        try check(studio.resourceProblem?.contains("第 8 页") == true)
        try fm.moveItem(at: held, to: missing)
        let predicted = pages[6].artwork
        guard let ahead = predicted.base?.ref else { throw StudioError("缺少预读素材") }
        await provider.warm(ahead)
        try check(provider.cached(predicted) == nil, "内存压力时停止原图预读")
        store.decoded.handlePressure(false)
        await provider.warm(ahead)
        try check(provider.cached(predicted)?[ahead]?.size == originalSize, "在原图预算内准备下一张底图")
        let alpha = try Raster.make(CGSize(width: 751, height: 421)) { c in
            c.fill(CGRect(x: 0, y: 0, width: 751, height: 421), color: "#a84071c2".ink)
            c.fill(CGRect(x: 96, y: 146, width: 120, height: 155), color: "#ebf77c44".ink)
        }
        let prepared = try MediaImport.prepare(alpha, name: "半透明", store: store, cache: false)
        let alphaPage = PublicationPage(prepared)
        guard let alphaRef = prepared.media.ref else { throw StudioError("缺少透明图片") }
        await provider.warm(alphaRef)
        guard let warmed = provider.cached(alphaPage.artwork)?[alphaRef] else { throw StudioError("预读透明图片失败") }
        let original = try Raster.load(store.url(alphaRef))
        let crop = CGRect(x: 121, y: 161, width: 240, height: 220)
        try check(try original.encoded() == warmed.encoded())
        try check(try original.cropping(to: crop)?.encoded() == warmed.cropping(to: crop)?.encoded())
        let cachedSources = try await provider.resources(for: alphaPage, number: 1, purpose: .output)
        let direct = ResourceSet(values: [alphaRef: SourceImage(image: original)])
        var edited = alphaPage.artwork
        edited.base?.media.settings = Adjustments(contrast: 13, saturation: 11, exposure: -2)
        let uncached = try Renderer(doc: edited, sources: direct).image()
        let fromCache = try Renderer(doc: edited, sources: cachedSources).image()
        try check(try uncached.encoded() == fromCache.encoded(), "预读后调色与原图保持一致")
        // A window-sized backing cache is display-only. The exact media,
        // zoom and file version must match, or the canvas draws afresh.
        guard let request = CanvasBackground(alphaPage, scale: 0.65),
            let originalSource = cachedSources.values[alphaRef], let sourceVersion = originalSource.version
        else {
            throw StudioError("窗口底图缺少版本")
        }
        store.decoded.prepare(request, source: originalSource)
        guard let cachedImage = store.decoded.background(request, version: sourceVersion) else {
            throw StudioError("窗口底图缓存未生效")
        }
        let directBackground = try Renderer(doc: alphaPage.artwork, sources: direct, scale: 0.65).backgroundImage()
        try check(try directBackground.encoded() == cachedImage.encoded())
        let changedZoom = CanvasBackground(alphaPage, scale: 0.82)!
        var newRecipe = alphaPage
        newRecipe.artwork.base?.media.settings = Adjustments(contrast: 36)
        let changedPhoto = CanvasBackground(newRecipe, scale: 0.65)!
        let changedPage = CanvasBackground(PublicationPage(alphaPage.artwork), scale: 0.65)!
        for miss in [changedZoom, changedPhoto, changedPage] {
            try check(store.decoded.background(miss, version: sourceVersion) == nil)
        }
        try check(store.decoded.background(request, version: sourceVersion + "-old") == nil)
        store.decoded.handlePressure(true)
        try check(store.decoded.background(request, version: sourceVersion) == nil)
        store.decoded.handlePressure(false)
        studio.loadCurrentPage()
        try await loaded()
        let cancel = Task {
            try await BatchExport.write(
                book, sources: .init(), style: .init(), format: .png, quality: 1,
                title: "取消", into: location, provider: provider
            ) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await cancel.value
            throw StudioError("导出应当取消")
        } catch is CancellationError {}
        try check(try fm.contentsOfDirectory(atPath: location.path).isEmpty)
        try check(try lib.load(item.id, version: version) == book && studio.publication == book)
        let extra = root.appendingPathComponent("001.png")
        try Raster.make(CGSize(width: 127, height: 35)) { _ in }.encoded().write(to: extra)
        let before = try fm.contentsOfDirectory(atPath: store.directory.path).sorted()
        studio.load([extra, root.appendingPathComponent("002-不存在.png")], into: .appendPages)
        for _ in 0..<500 where studio.busy != nil { try await Task.sleep(for: .milliseconds(10)) }
        try check(studio.warning != nil && studio.publication == book)
        try check(try fm.contentsOfDirectory(atPath: store.directory.path).sorted() == before)
        studio.warning = nil
        await studio.home()
        try check(!studio.editing && studio.sources.values.isEmpty)
        studio.newProject()
        studio.addBubble("oval")
        studio.deleteSelection()
        await studio.home()
        try check(!studio.editing, "允许未保存的空稿返回项目库")
        print(
            "✓ M01 Active page, source pixels, rapid navigation, memory pressure, offline retry, cancellation and staged rollback"
        )
    }
}
