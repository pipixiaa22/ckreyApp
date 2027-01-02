#if DEBUG
    import AppKit
    import SwiftUI

    extension DebugTour {
        /// Release-optimized, isolated window. Measure event handling through
        /// layer submission, not hardware mouse or display latency.
        static func bubbleBenchmark(_ window: NSWindow, _ studio: Studio) async throws {
            let root = studio.library.root
            let store = studio.library.assets
            let book = try Portable.read(root.appendingPathComponent("sample.sbe"), into: store).publication
            let renderer = try await PageResourceProvider(store: store).renderer(
                book.pages[0], number: 1, playhead: nil, preview: false)
            let art = try renderer.image()
            let size = CGSize(width: 3840, height: 2160)
            let rect = CGRect(origin: .zero, size: size)
            let base = try Raster.make(size) { c in
                c.picture(art, in: CGRect(center: rect.center, size: art.size.scaled(art.size.cover(size))))
            }
            let prepared = try MediaImport.prepare(base, name: "望潮岬.png", store: store)
            studio.newProject()
            studio.install([prepared], into: .primary)
            for _ in 0..<300 where studio.canvas?.window == nil || studio.loadingPage {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let canvas = studio.canvas, canvas.window === window else { throw StudioError("画布未就绪") }
            let original = studio.doc
            func bubble(_ i: Int, at position: CGPoint) -> Element {
                var b = Balloon.make(style: "oval", canvas: rect)
                b.ink_seed = 1
                b.rect = CGRect(center: .zero, size: CGSize(width: 820, height: 368))
                b.setFont("PingFang SC", size: 62, bold: true, italic: false)
                b.setText("第 \(i) 句，看见灯塔了吗？")
                b.tips = [CGPoint(x: 245, y: 305)]
                return Element(.bubble(b), at: position)
            }
            @MainActor func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            @MainActor func display() {
                canvas.sync()
                window.displayIfNeeded()
                CATransaction.flush()
            }
            let color = ProcessInfo.processInfo.environment["MANGA_COLOR_BENCH"] == "1"
            let viewport = ProcessInfo.processInfo.environment["MANGA_VIEWPORT_BENCH"] == "1"
            let layers = ProcessInfo.processInfo.environment["MANGA_LAYER_BENCH"] == "1"
            for count in viewport || layers || color ? [16] : [1, 16] {
                var doc = original
                let center = CGPoint(x: 1440, y: 810)
                let target = bubble(1, at: center)
                if count > 1 {
                    for i in 0..<16 {
                        let p = CGPoint(x: 480 + 960 * (i % 4), y: 270 + 540 * (i / 4))
                        doc.layers.append(i == 5 ? target : bubble(i + 1, at: p))
                    }
                } else {
                    doc.layers = [target]
                }
                if viewport { doc.base?.media.adjustments = Adjustments(contrast: 12, saturation: 20, exposure: 2) }
                doc.reorder()
                studio.doc = doc
                studio.select(.layer(target.id))
                canvas.fit()
                try await Task.sleep(for: .milliseconds(420))
                display()
                print("fixture,\(count),\(canvas.bounds.size),\(canvas.scale),\(window.backingScaleFactor)")
                if color {
                    try await colorBenchmark(canvas, window)
                    return
                }
                if layers {
                    try await layerBenchmark(canvas, window)
                    return
                }
                if viewport {
                    try await viewportBenchmark(canvas, window)
                    return
                }
                for operation in ["move", "resize", "rotate"] {
                    let start = operation == "move" ? canvas.screen(center) : canvas.handles(target)[4]
                    let rotation = studio.field(\.pose.rotation, 0)
                    let steps = 60
                    if operation == "rotate" { studio.sliding(true) }
                    else { canvas.mouseDown(with: mouse(.leftMouseDown, start)) }
                    let draws = canvas.artworkDraws
                    var durations = [Double]()
                    for i in 1...steps {
                        let fraction = CGFloat(i) / CGFloat(steps)
                        let point = start + CGPoint(x: 680, y: 390) * (fraction * canvas.scale)
                        let begin = CACurrentMediaTime()
                        if operation == "rotate" { rotation.wrappedValue = fraction * 120 }
                        else { canvas.mouseDragged(with: mouse(.leftMouseDragged, point)) }
                        display()
                        durations.append((CACurrentMediaTime() - begin) * 1000)
                    }
                    let redraws = canvas.artworkDraws - draws
                    if count == 16 && operation == "move" && redraws > 1 {
                        throw StudioError("吸附中的移动重复绘制底图")
                    }
                    guard let item = studio.current, item.id == target.id,
                        operation == "move" ? item.pose.pos.x > center.x + 670 :
                        operation == "resize" ? item.localRect.width > 1490 : item.pose.rotation == 120
                    else { throw StudioError("气泡操作未生效 · " + operation) }
                    if ProcessInfo.processInfo.environment["MANGA_BUBBLE_CAPTURE"] == "1" {
                        try snapshot(canvas, root.appendingPathComponent("\(count)-\(operation)-live.png"))
                    }
                    let end = CACurrentMediaTime()
                    if operation == "rotate" { studio.sliding(false) }
                    else { canvas.mouseUp(with: mouse(.leftMouseUp, start)) }
                    display()
                    let commit = (CACurrentMediaTime() - end) * 1000
                    let sorted = durations.sorted()
                    print(String(format: "bubble,%d,%@,%.3f,%.3f,%.3f,%.3f,%.3f,%d", count, operation,
                        (sorted[29] + sorted[30]) / 2, sorted[56], durations.reduce(0,+) / Double(steps),
                        durations[0], commit, redraws))
                    if ProcessInfo.processInfo.environment["MANGA_BUBBLE_CAPTURE"] == "1" {
                        try snapshot(canvas, root.appendingPathComponent("\(count)-\(operation)-end.png"))
                    }
                    studio.undo()
                    display()
                    guard studio.doc == doc else { throw StudioError("一次撤销未恢复气泡 · " + operation) }
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
        }

        private static func colorBenchmark(_ canvas: StudioCanvas, _ window: NSWindow) async throws {
            let studio = canvas.studio
            studio.select(.base)
            studio.showAdjust()
            let initial = studio.doc
            for name in ["exposure", "temperature", "levels"] {
                try await Task.sleep(for: .milliseconds(320))
                window.displayIfNeeded()
                var samples = [Double]()
                let reads = Filters.shared.mainReadbacks
                studio.sliding(true)
                for i in 1...60 {
                    var a = Adjustments()
                    switch name {
                    case "exposure": a.exposure = i - 30
                    case "temperature": a.temperature = i - 30
                    default: a.levels = InputLevels(black: i, mid: 128, white: 255)
                    }
                    let start = CACurrentMediaTime()
                    studio.adjust(a)
                    canvas.sync()
                    window.displayIfNeeded()
                    CATransaction.flush()
                    samples.append(1000 * (CACurrentMediaTime() - start))
                    try await Task.sleep(for: .milliseconds(8))
                }
                let count = Filters.shared.mainReadbacks - reads
                let isolated = studio.currentPage.artwork == initial
                guard let view = canvas.photoPreview, view.presented > 0 else { throw StudioError("Metal 未提交预览帧") }
                print("metal frames", view.presented)
                studio.sliding(false)
                canvas.sync()
                window.displayIfNeeded()
                let renderer = Renderer(doc: studio.doc, sources: studio.sources)
                let full = try renderer.image()
                let url = studio.library.root.appendingPathComponent("adjusted.png")
                try FrameDesign().imageData(renderer, format: .png, quality: 1).write(to: url)
                let exported = try Raster.load(url)
                let same = try full.encoded() == exported.encoded()
                // At one physical pixel per source pixel compare the actual
                // visible window with its corresponding crop of the PNG.
                studio.select(.none, openTab: false)
                let retina = window.backingScaleFactor
                canvas.setZoom(1 / retina)
                canvas.sync()
                window.displayIfNeeded()
                guard let layer = canvas.layer else { throw StudioError("调色画布未就绪") }
                let viewport = try Raster.make(canvas.bounds.size.scaled(retina)) { c in
                    c.scaleBy(x: retina, y: retina)
                    layer.render(in: c)
                }
                let origin = canvas.origin * -retina
                guard let rawCrop = exported.cropping(to: CGRect(origin: origin, size: viewport.size)) else {
                    throw StudioError("调色导出裁剪失败")
                }
                let crop = try Raster.make(viewport.size) { $0.picture(rawCrop, in: CGRect(origin: .zero, size: viewport.size)) }
                guard let lhs = viewport.dataProvider?.data, let rhs = crop.dataProvider?.data,
                      let a = CFDataGetBytePtr(lhs), let b = CFDataGetBytePtr(rhs),
                      crop.width == viewport.width, crop.height == viewport.height else { throw StudioError("调色窗口取样失败") }
                var diff = 0
                for y in 0..<viewport.height {
                    for x in 0..<viewport.width {
                        for c in 0..<3 {
                            diff += abs(Int(a[y * viewport.bytesPerRow + 4 * x + c]) - Int(b[y * crop.bytesPerRow + 4 * x + c]))
                        }
                    }
                }
                let mae = Double(diff) / Double(3 * viewport.width * viewport.height)
                print("viewport RGB MAE", mae)
                guard mae <= 1 else { throw StudioError("调色导出像素不一致") }
                studio.select(.base, openTab: false)
                canvas.fit()
                let sorted = samples.sorted(), median = (sorted[29] + sorted[30]) / 2
                print(String(format: "color,%@,%.4f,%.4f,%d,%d,%d", name, median, sorted[56], count, isolated ? 1 : 0, same ? 1 : 0))
                fflush(stdout)
                guard same, studio.doc != initial else { throw StudioError("调色导出不一致") }
                guard median <= 2, count == 0, isolated, canvas.photoPreview == nil else {
                    throw StudioError("调色手势未达标")
                }
                studio.undo()
                guard studio.doc == initial else { throw StudioError("调色撤销失败") }
            }
            studio.sliding(true)
            studio.adjust(Adjustments(exposure: 8))
            guard canvas.photoPreview != nil else { throw StudioError("未建立预览层") }
            studio.library.assets.decoded.handlePressure(true)
            guard canvas.photoPreview == nil else { throw StudioError("内存压力未释放调色层") }
            studio.endGroup(cancel: true)
            studio.library.assets.decoded.handlePressure(false)
            guard studio.doc == initial else { throw StudioError("取消调色未恢复") }
        }

        private static func layerBenchmark(_ canvas: StudioCanvas, _ window: NSWindow) async throws {
            let studio = canvas.studio
            let fixture = studio.doc
            func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            func display() {
                canvas.sync()
                window.displayIfNeeded()
                CATransaction.flush()
            }
            func pixels() throws -> Data {
                guard let layer = canvas.layer else { throw StudioError("缺少画布图层") }
                let scale = window.backingScaleFactor
                return try Raster.make(canvas.bounds.size.scaled(scale)) { c in
                    c.scaleBy(x: scale, y: scale)
                    layer.render(in: c)
                }.encoded()
            }
            for name in ["group", "interleaved", "curve", "tip"] {
                var art = fixture
                let multi = name == "group" || name == "interleaved"
                let indices = name == "group" ? [4,5,6,7] : [1,5,9,10]
                let selected = indices.map { art.layers[$0].id }
                let id = art.layers[5].id
                if multi {
                    // Leave enough space for unclamped movement on both axes.
                    for i in indices { art.layers[i].pose.pos.x -= i == 7 ? 440 : 0 }
                    if name == "group" { art.groups = [LayerGroup(name: "四层", members: selected)] }
                } else {
                    art.layers[5].bubble.setTailShape("bezier")
                    art.layers[5].bubble.tips = [CGPoint(x: 280, y: 525)]
                }
                studio.doc = art
                studio.selectLayers(multi ? selected : [id], primary: id)
                try await Task.sleep(for: .milliseconds(260))
                display()
                let item = art.layers[5]
                var start = canvas.screen(item.pose.pos)
                if !multi {
                    guard let curve = item.bubble.bezier(at: 0) else { throw StudioError("缺少曲线") }
                    start = canvas.screen((name == "tip" ? curve.tip : curve.first).applying(item.pose.transform))
                }
                let delta = (multi ? CGPoint(x: 285, y: 150) : CGPoint(x: -186, y: 55)) * canvas.scale
                let revision = studio.revision
                canvas.mouseDown(with: event(.leftMouseDown, start))
                let draws = canvas.artworkDraws
                var durations = [Double]()
                for i in 1...60 {
                    let p = start + delta * (CGFloat(i) / 60)
                    let t = CACurrentMediaTime()
                    canvas.mouseDragged(with: event(.leftMouseDragged, p))
                    display()
                    durations.append((CACurrentMediaTime() - t) * 1000)
                }
                let redraws = canvas.artworkDraws - draws
                if name == "interleaved" {
                    let preview = canvas.subviews.compactMap { $0 as? InteractiveLayerPreview }.first
                    guard preview?.order == [1..<2, 2..<5, 5..<6, 6..<9, 9..<11, 11..<16] else {
                        throw StudioError("夹层遮挡顺序错误")
                    }
                }
                let unchanged = studio.currentPage.artwork == art && studio.revision == revision
                let draft = studio.doc
                canvas.mouseUp(with: event(.leftMouseUp, start + delta))
                display()
                let finished = try pixels()
                canvas.cachedBackground = nil
                canvas.needsDisplay = true
                canvas.redrawGuides()
                display()
                let exact = try finished == pixels()
                let sorted = durations.sorted(), median = (sorted[29] + sorted[30]) / 2
                print(String(format: "layers,%@,%.4f,%.4f,%d,%d,%d", name, median, sorted[56], redraws,
                             unchanged ? 1 : 0, exact ? 1 : 0))
                guard exact, draft != art, studio.doc == draft else { throw StudioError("图层提交或像素对照失败 · " + name) }
                fflush(stdout)
                guard unchanged, redraws == 1, median <= (multi ? 0.4 : 2.5) else {
                    throw StudioError("图层手势超出预算 · " + name)
                }
                studio.undo()
                guard studio.doc == art else { throw StudioError("图层手势未合并撤销") }
                studio.undo(true)
                guard studio.doc == draft else { throw StudioError("图层手势重做失败") }
                studio.undo()
                display()
                canvas.mouseDown(with: event(.leftMouseDown, start))
                canvas.mouseDragged(with: event(.leftMouseDragged, start + delta))
                canvas.cancelOperation(nil)
                display()
                guard studio.doc == art, !studio.inGesture else { throw StudioError("取消图层手势失败") }
            }
            var panels = fixture
            panels.layers = []
            var page = Page(manga: true)
            page.panels[0].image = fixture.base?.ref
            panels.updatePage(page)
            studio.doc = panels
            studio.select(.panel(0), openTab: false)
            canvas.fit()
            display()
            let wheel = ViewportEvent()
            wheel.point = canvas.convert(canvas.screen(page.panels[0].rect.center), to: nil)
            wheel.delta = CGPoint(x: 0, y: 1)
            for _ in 0..<30 { canvas.scrollWheel(with: wheel) }
            guard studio.scrollingPanel, studio.currentPage.artwork == panels, studio.doc != panels,
                  canvas.subviews.contains(where: { $0 is PanelPreview }) else { throw StudioError("分格草稿未隔离") }
            canvas.cancelOperation(nil)
            guard studio.doc == panels && !studio.inGesture else { throw StudioError("分格取消失败") }
            for _ in 0..<30 { canvas.scrollWheel(with: wheel) }
            try await Task.sleep(for: .milliseconds(240))
            guard studio.doc != panels, !studio.inGesture else { throw StudioError("分格防抖提交失败") }
            studio.undo()
            guard studio.doc == panels else { throw StudioError("滚轮缩放未合并为一次撤销") }
            print("✓ interleaved z-order, panel debounce, cancel and undo")
        }

        private static func snapshot(_ canvas: StudioCanvas, _ file: URL) throws {
            guard let layer = canvas.layer else { throw StudioError("缺少画布图层") }
            let bitmap = try Raster.make(canvas.bounds.size.scaled(2)) { c in
                c.scaleBy(x: 2, y: 2)
                layer.render(in: c)
            }
            try bitmap.encoded().write(to: file)
        }
    }

    // AppKit provides no public constructor for a pinch with a chosen phase.
    final class ViewportEvent: NSEvent, @unchecked Sendable {
        var point = CGPoint.zero
        var delta = CGPoint.zero
        var gesturePhase = NSEvent.Phase.changed
        var precise = true
        override var phase: NSEvent.Phase { gesturePhase }
        var inertia = NSEvent.Phase()
        override var momentumPhase: NSEvent.Phase { inertia }
        override var magnification: CGFloat { delta.y }
        override var locationInWindow: CGPoint { point }
        var flags: NSEvent.ModifierFlags = []
        override var modifierFlags: NSEvent.ModifierFlags { flags }
        override var hasPreciseScrollingDeltas: Bool { precise }
        override var scrollingDeltaX: CGFloat { delta.x }
        override var scrollingDeltaY: CGFloat { delta.y }
    }

    extension DebugTour {
        private static func viewportBenchmark(_ canvas: StudioCanvas, _ window: NSWindow) async throws {
            let studio = canvas.studio
            let doc = studio.doc, revision = studio.revision
            let undo = studio.undoName, redo = studio.redoName
            let anchor = canvas.bounds.center + CGPoint(x: 109.125, y: -68.75)
            let distance = CGPoint(x: -123.75, y: 68.25)
            let event = ViewportEvent()
            event.point = canvas.convert(anchor, to: nil)
            func mouse(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            func display() {
                canvas.sync()
                window.displayIfNeeded()
                CATransaction.flush()
            }
            func pixels() throws -> Data {
                guard let layer = canvas.layer else { throw StudioError("缺少画布图层") }
                let retina = window.backingScaleFactor
                return try Raster.make(canvas.bounds.size.scaled(retina)) { c in
                    c.scaleBy(x: retina, y: retina)
                    layer.render(in: c)
                }.encoded()
            }
            print("viewport-mode,\(StudioMotion.testReduced ? "reduced" : "normal")")
            for operation in ["pinch", "pan", "wheel", "space", "moveTool"] {
                let zoom = operation == "pinch" || operation == "wheel"
                let hand = operation == "space" || operation == "moveTool"
                studio.tool = operation == "moveTool" ? .move : .select
                canvas.fit()
                if !zoom { canvas.setZoom(canvas.scale * 1.65) }
                try await Task.sleep(for: .milliseconds(180))
                display()
                let startImage = try pixels()
                let initial = canvas.scale, fixed = canvas.world(anchor)
                let draws = canvas.artworkDraws, builds = canvas.backgroundBuilds, captures = canvas.viewportCaptures
                var samples = [Double]()
                var drift: CGFloat = 0
                var updates = 0
                let observation = studio.zoomReadout.$scale.dropFirst().sink { _ in updates += 1 }
                canvas.holdingSpace = operation == "space"
                if hand { canvas.mouseDown(with: mouse(.leftMouseDown, anchor)) }
                event.precise = operation != "wheel"
                for step in 1...60 {
                    event.gesturePhase = step == 1 ? .began : .changed
                    let start = CACurrentMediaTime()
                    if hand {
                        canvas.mouseDragged(with: mouse(.leftMouseDragged, anchor + distance * (CGFloat(step) / 60)))
                    } else if operation == "pinch" {
                        event.delta = CGPoint(x: 0, y: pow(1.65, 1.0 / 60) - 1)
                        canvas.magnify(with: event)
                    } else {
                        event.delta = zoom ? CGPoint(x: 0, y: log(1.65) / (60 * 0.08)) : distance * (1.0 / 60)
                        canvas.scrollWheel(with: event)
                    }
                    display()
                    samples.append((CACurrentMediaTime() - start) * 1000)
                    let expected = zoom ? anchor : anchor + distance * (CGFloat(step) / 60)
                    drift = max(drift, (canvas.screen(fixed) - expected).length)
                    guard let page = canvas.viewportBounds,
                          (page.origin - canvas.artwork.origin).length < 1e-6,
                          abs(page.width - canvas.artwork.width) < 1e-6,
                          abs(page.height - canvas.artwork.height) < 1e-6
                    else { throw StudioError("内容层未跟随视口 · " + operation) }
                    if step < 60 { try await Task.sleep(for: .milliseconds(8)) }
                }
                let repaint = canvas.artworkDraws - draws, rebuild = canvas.backgroundBuilds - builds
                let snapshots = canvas.viewportCaptures - captures
                if ProcessInfo.processInfo.environment["MANGA_BUBBLE_CAPTURE"] == "1" {
                    try pixels().write(to: studio.library.root.appendingPathComponent(operation + "-live.png"))
                }
                let stop = CACurrentMediaTime()
                if hand {
                    canvas.mouseUp(with: mouse(.leftMouseUp, anchor + distance))
                    canvas.holdingSpace = false
                } else if operation == "pinch" {
                    event.gesturePhase = .ended
                    event.delta = .zero
                    canvas.magnify(with: event)
                }
                while canvas.viewportActive && CACurrentMediaTime() - stop < 1 {
                    try await Task.sleep(for: .milliseconds(2))
                }
                display()
                let settled = (CACurrentMediaTime() - stop) * 1000
                let endDraws = canvas.artworkDraws - draws - repaint
                // CALayer.render can ask AppKit to draw again. Check the real
                // submitted frame and backing cache *before* taking a copy.
                guard !canvas.viewportActive, !canvas.hasGuideProxy, endDraws > 0,
                      canvas.lastPaintedPage == canvas.artwork, canvas.cachedBackground != nil,
                      canvas.cachedZoom == canvas.scale * window.backingScaleFactor
                else { throw StudioError("清晰画面尚未提交 · " + operation) }
                try await Task.sleep(for: .milliseconds(20))
                observation.cancel()
                let finished = try pixels()
                if ProcessInfo.processInfo.environment["MANGA_BUBBLE_CAPTURE"] == "1" {
                    try finished.write(to: studio.library.root.appendingPathComponent(operation + "-end.png"))
                }
                canvas.cachedBackground = nil
                canvas.needsDisplay = true
                canvas.redrawGuides()
                display()
                let identical = try finished == pixels()
                let sorted = samples.sorted()
                let median = (sorted[29] + sorted[30]) / 2
                print(String(format: "viewport,%@,%.4f,%.4f,%.4f,%d,%d,%d,%d,%.3f,%.12f,%d,%d",
                    operation, median, sorted[56], samples[0], repaint, rebuild, snapshots, endDraws,
                    settled, drift, updates, identical ? 1 : 0))
                guard !canvas.viewportActive, finished != startImage, identical, drift < 0.000001,
                      abs(canvas.scale - initial * (zoom ? 1.65 : 1)) < 0.000001, studio.zoomReadout.scale == canvas.scale,
                      doc == studio.doc, revision == studio.revision, undo == studio.undoName, redo == studio.redoName
                else { throw StudioError("视口、锚点或最终画面不一致 · " + operation) }
                guard median <= 0.5, repaint <= 1, rebuild <= 1, snapshots == 1, settled <= 150, endDraws > 0,
                      !zoom || updates < 60 else { throw StudioError("视口手势未达标 · " + operation) }
            }

            // Mixed input, direction reversal, inertia and very large views.
            // No intermediate forced display between the input sources.
            studio.tool = .select
            canvas.fit()
            try await Task.sleep(for: .milliseconds(100))
            display()
            let fitted = canvas.scale
            let start = try pixels()
            canvas.holdingSpace = true
            canvas.mouseDown(with: mouse(.leftMouseDown, anchor))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, anchor + distance))
            canvas.cancelOperation(nil)
            canvas.holdingSpace = false
            display()
            guard canvas.shift == .zero, canvas.fitting, !canvas.viewportActive, try start == pixels()
            else { throw StudioError("取消平移未恢复初始视口") }

            let captures = canvas.viewportCaptures
            event.precise = true
            event.gesturePhase = .changed
            for i in 0..<120 {
                let p = anchor + CGPoint(x: CGFloat(i % 24), y: -CGFloat(i % 10))
                let fixed = canvas.world(p)
                event.point = canvas.convert(p, to: nil)
                event.delta = CGPoint(x: 0, y: i % 2 == 0 ? 0.025 : 1 / 1.025 - 1)
                canvas.magnify(with: event)
                guard (canvas.screen(fixed) - p).length < 1e-6 else { throw StudioError("变锚点缩放漂移") }
                event.delta = CGPoint(x: i % 2 == 0 ? 4 : -4, y: 0)
                canvas.scrollWheel(with: event)
            }
            event.inertia = .ended
            event.delta = .zero
            canvas.scrollWheel(with: event)
            event.inertia = []
            display()
            guard !canvas.viewportActive, abs(canvas.scale - fitted) < 1e-6, canvas.viewportCaptures == captures + 1
            else { throw StudioError("混合手势或惯性停止错误") }

            canvas.fit()
            canvas.setZoom(4)
            display()
            event.delta = CGPoint(x: -50, y: 65)
            canvas.scrollWheel(with: event)
            event.delta = CGPoint(x: 0, y: -0.1)
            canvas.magnify(with: event)
            event.delta = .zero
            event.gesturePhase = .ended
            canvas.magnify(with: event)
            display()
            let large = try pixels()
            canvas.needsDisplay = true
            canvas.redrawGuides()
            display()
            guard canvas.cachedBackground == nil, !canvas.viewportActive, try large == pixels()
            else { throw StudioError("高倍率视口裁剪不一致") }

            canvas.fit()
            canvas.holdingSpace = true
            canvas.mouseDown(with: mouse(.leftMouseDown, anchor))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, anchor + distance))
            window.makeFirstResponder(nil)
            guard !canvas.viewportActive, canvas.drag == nil else { throw StudioError("失焦未结束平移") }
            canvas.focus()
            canvas.fit()
            display()
            print("✓ cancel, focus, 120 alternating zoom/pan pairs, momentum end and clipped high zoom")
        }
    }
#endif
