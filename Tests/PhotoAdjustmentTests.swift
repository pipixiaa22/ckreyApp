import AppKit

private struct Pixel {
    let r, g, b, alpha: Int
    var spread: Int { max(r, g, b) - min(r, g, b) }

    init(_ image: CGImage, x: Int, y: Int = 6) throws {
        let rect = CGRect(x: x, y: y, width: 1, height: 1)
        let c = try Raster.context(rect.size)
        guard let crop = image.cropping(to: rect), let data = c.data else { throw StudioError("读取像素失败") }
        c.picture(crop, in: CGRect(origin: .zero, size: rect.size))
        c.flush()
        let p = data.assumingMemoryBound(to: UInt8.self)
        (r, g, b, alpha) = (Int(p[2]), Int(p[1]), Int(p[0]), Int(p[3]))
    }
}

extension Checks {
    static func photoPixels() throws {
        let old = Data(#"{"darken":30,"blur":14,"contrast":-8,"saturation":28}"#.utf8)
        let oldSettings = try JSONDecoder().decode(Adjustments.self, from: old)
        try check(oldSettings == Adjustments(darken: 30, blur: 14, contrast: -8, saturation: 28))
        for json in [#"{"exposure":31}"#, #"{"levels":{"black":55,"mid":55,"white":120}}"#,
            #"{"levels":{"black":0,"mid":11,"white":999}}"#, #"{"tint":-101}"#] {
            try check((try? JSONDecoder().decode(Adjustments.self, from: Data(json.utf8))) == nil)
        }
        let colors = ["#303030", "#808080", "#cccccc", "#998060"]
        let sample = try Raster.make(CGSize(width: 100, height: 16)) { c in
            for (i, color) in colors.enumerated() {
                c.fill(CGRect(x: i * 20, y: 0, width: 20, height: 16), color: color.ink)
            }
        }
        let filters = Filters.shared
        func color(_ recipe: Adjustments, _ x: Int = 30) throws -> Pixel {
            try Pixel(filters.image(sample, key: "test-patches", recipe: recipe), x: x)
        }
        try check(filters.image(sample, key: "test-patches", recipe: .init()) === sample)
        let opaque = try Raster.make(.init(width: 256, height: 1)) { c in
            for i in 0..<256 {
                c.fill(CGRect(x: i, y: 0, width: 1, height: 1),
                       color: CGColor(srgbRed: CGFloat(i) / 255, green: 0, blue: 0, alpha: 1))
            }
        }
        let accelerated = PhotoHistogram(opaque)
        var expected = [Int](repeating: 0, count: 256)
        for i in 0..<256 { expected[(54 * i + 128) >> 8] += 255 }
        try check(accelerated.luminance == expected && accelerated.rgb[0].allSatisfy { $0 == 255 })
        let histogram = PhotoHistogram(sample)
        try check(histogram.luminance.reduce(0, +) == 80 * 16 * 255, "透明区域不能拉低黑点")
        guard let automatic = histogram.automatic else { throw StudioError("缺少自动色阶") }
        try check(automatic.black == 48 && automatic.white == 204 && automatic.valid)
        try check(PhotoHistogram(try Raster.make(.init(width: 8, height: 8)) { _ in }).automatic == nil)
        var levels = InputLevels()
        for v in [-10, 0, 100, 133, 254, 255, 900] {
            for handle in InputLevels.Handle.allCases {
                levels = levels.moving(handle, to: v)
                try check(levels.valid && levels.power.isFinite)
            }
        }
        let mid = try color(.init()).r
        try check(try color(.init(levels: automatic), 10).r < 3 && color(.init(levels: automatic), 50).r > 252)
        try check(try color(.init(levels: .init(mid: 90))).r > mid + 10)
        try check(try color(.init(levels: .init(mid: 160))).r < mid - 10)
        try check(try abs(color(.init(exposure: -10)).r - 92) <= 3 && abs(color(.init(exposure: 10)).r - 176) <= 3,
            "±1 EV 按线性光强减半或加倍")
        try check(try color(.init(contrast: 45), 50).r > 211)
        try check(try color(.init(highlights: 85), 50).r < 201)
        try check(try color(.init(shadows: 85), 10).r > 51)
        try check(try color(.init(saturation: -100), 70).spread <= 2)
        let cool = try color(.init(temperature: -35)), warm = try color(.init(temperature: 35))
        try check(cool.r < cool.b && warm.r > warm.b)
        let green = try color(.init(tint: -40)), magenta = try color(.init(tint: 40))
        try check(green.g > green.r && magenta.r > magenta.g)
        let sepia = try color(.init(sepia: 100))
        try check(sepia.r > sepia.g && sepia.g > sepia.b)
        try check(try color(.init(sharpness: 80), 19).r < 45 && color(.init(sharpness: -90), 19).r > 51)
        var neutral = Adjustments()
        neutral.neutralize(red: 153, green: 128, blue: 96)
        try check(try color(neutral, 70).spread <= 3)
        try check(try color(.init(levels: automatic, shadows: 40, temperature: 26, sepia: 45), 93).alpha == 0)
        print("✓ RGB histogram, automatic and manual levels, nine controls, neutral point, alpha and v1.2 defaults")
    }
}

extension Checks {
    @MainActor static func photoFlow(_ root: URL) async throws {
        let library = try Library(root: root.appendingPathComponent("color-adjustments"))
        let model = Studio(library: library)
        let image = try Raster.make(.init(width: 128, height: 96)) { c in
            c.fill(CGRect(x: 0, y: 0, width: 64, height: 48), color: "#998060".ink)
            c.fill(CGRect(x: 64, y: 48, width: 64, height: 48), color: "#68809f".ink)
        }
        let source = try MediaImport.prepare(image, name: "色温测试.png", store: library.assets)
        model.newProject()
        model.install([source], into: .primary)
        var masked = model.doc
        var area = MaskEffect()
        area.rect = CGRect(x: 0, y: 0, width: 64, height: 48)
        area.frame = masked.rect
        let item = Element(.redaction(area))
        masked.layers = [item]
        let firstMask = try Renderer(doc: masked, sources: model.sources).image().encoded()
        masked.base?.media.adjustments = Adjustments(darken: 80)
        let changedMask = try Renderer(doc: masked, sources: model.sources).image().encoded()
        try check(firstMask != changedMask)
        let streamed = root.appendingPathComponent("mask-direct.png")
        try FrameDesign().writeImage(Renderer(doc: masked, sources: model.sources), format: .png, quality: 1, to: streamed)
        let control = root.appendingPathComponent("mask-control.png")
        try changedMask.write(to: control)
        try check(try Raster.load(streamed).encoded() == Raster.load(control).encoded(),
                  "直接输出的滤镜和遮挡必须与普通绘制一致")
        library.assets.decoded.handlePressure(true)
        try check(RenderCache.shared.masks.object(forKey: item.id.uuidString as NSString) == nil)
        library.assets.decoded.handlePressure(false)
        try check(try changedMask == Renderer(doc: masked, sources: model.sources).image().encoded())
        model.showAdjust()
        model.beginWhiteBalance()
        // Transparent pixels and clicks outside the picture keep the sampler active.
        try check(!model.sampleWhite(at: .init(x: 1, y: 85)) && model.samplingWhite)
        try check(!model.sampleWhite(at: .init(x: -1, y: 0)) && model.samplingWhite)
        try check(model.sampleWhite(at: .init(x: 20, y: 6)) && !model.samplingWhite)
        try check((model.adjusted?.temperature ?? 0) < 0)
        let renderer = Renderer(doc: model.doc, sources: model.sources)
        try check(try Pixel(renderer.image(), x: 20).spread <= 3)
        let output = root.appendingPathComponent("白平衡导出.png")
        try FrameDesign().imageData(renderer, format: .png, quality: 1).write(to: output)
        let exported = try Raster.load(output)
        try check(try exported.size == image.size && Pixel(exported, x: 20).spread <= 3)
        try check(try Pixel(exported, x: 20, y: 85).alpha == 0)
        var original = renderer
        original.compare = .base
        try check(try Pixel(original.image(), x: 20).spread >= 50)
        model.undo()
        try check(model.adjusted == Adjustments())
        model.undo(true)
        try check((model.adjusted?.temperature ?? 0) < 0)
        model.beginWhiteBalance()
        model.tab(.layers)
        try check(!model.samplingWhite)
        model.showAdjust()
        // Map a pixel through a transformed, flipped media overlay.
        model.install([source], into: .overlay)
        model.edit("变换图层") { element in
            element.pose.origin = element.localRect.center
            element.pose.rotation = 26
            element.pose.scale = 0.8
            element.media.flip_h = true
            element.media.flip_v = true
        }
        guard let selected = model.current else { throw StudioError("图层选择失败") }
        let point = selected.localRect.relative(.init(x: 0.2, y: 0.2)).applying(selected.pose.transform)
        let pixel = model.doc.sourcePixel(at: point, for: model.selection, size: image.size)
        try check(pixel == CGPoint(x: 102, y: 76))
        model.beginWhiteBalance()
        try check(model.sampleWhite(at: point) && (model.adjusted?.temperature ?? 0) > 0)
        let recipe = Adjustments(darken: 7, blur: 5, contrast: 12, saturation: -31,
            levels: .init(black: 5, mid: 109, white: 245), exposure: -2, highlights: 50,
            shadows: 15, temperature: -26, tint: 2, sepia: 72, sharpness: 30)
        model.adjust(recipe)
        model.adjust(.init(exposure: 101))
        try check(model.adjusted == recipe, "无效参数不可修改项目")
        let archive = root.appendingPathComponent("颜色与色阶.sbe")
        try Portable(name: "调色", publication: model.publication).write(archive, from: library.assets)
        let reopened = try Portable.read(archive, into: library.assets).publication
        try check(reopened.cover.layers.last?.media.settings == recipe)
        let saved = try Renderer(doc: reopened.cover, sources: model.sources).image()
        try check(try saved.encoded() == Renderer(doc: model.doc, sources: model.sources).image().encoded())

        // Force a failed save at the library boundary, then restore the test file and retry.
        guard let ref = source.media.ref, let project = model.project else { throw StudioError("项目未创建") }
        let file = try library.assets.url(ref), missing = root.appendingPathComponent("held-for-retry.png")
        try FileManager.default.moveItem(at: file, to: missing)
        let edited = model.publication
        await model.home()
        try check(model.project?.id == project.id && model.dirty && model.publication == edited && model.warning != nil)
        try check(model.navigation == nil && model.busy == nil)
        try FileManager.default.moveItem(at: missing, to: file)
        model.warning = nil
        await model.home()
        try check(!model.editing && model.projects.count == 1)
        let loaded = try library.load(project.id)
        try check(loaded.cover.layers.last?.media.settings == recipe)
        let first = try await MediaImport.open(loaded, store: library.assets)
        let cached = try await MediaImport.open(loaded, store: library.assets)
        try check(first[ref] === cached[ref])
        try FileManager.default.moveItem(at: file, to: missing)
        var rejected = false
        do { _ = try await MediaImport.open(loaded, store: library.assets) } catch { rejected = true }
        try check(rejected, "已缓存图像也须校验磁盘文件")
        try FileManager.default.moveItem(at: missing, to: file)

        model.newProject("manga")
        model.install([source, source], into: .pair)
        model.select(.panel(0))
        model.editPage(rebuild: false) { $0.panels[0].crop = [1.4, 0.5, 0] }
        guard let panel = model.currentPanel, let other = model.doc.page?.panels[1] else {
            throw StudioError("没有测试分格")
        }
        let p = model.doc.sourcePixel(at: panel.rect.center, for: .panel(0), size: image.size)
        try check((p?.x ?? 128) < 64)
        try check(model.doc.sourcePixel(at: other.rect.center, for: .panel(0), size: image.size) == nil)
        model.adjust(recipe)
        model.syncAdjustments()
        try check(model.doc.page?.panels.allSatisfy { $0.settings == recipe } == true)
        model.adjust(.init())
        try check(model.adjusted == Adjustments() && model.doc.page?.panels[1].settings == recipe)
        print("✓ White balance, transforms, cropped panels, sync, undo, archive, retry after failed save and image caching")
    }
}
