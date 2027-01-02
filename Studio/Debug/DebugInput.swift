#if DEBUG
    import AppKit

    extension DebugTour {
        private static func checkBubbleWheel(_ canvas: StudioCanvas, _ id: UUID) throws {
            let studio = canvas.studio
            let old = studio.doc, scale = canvas.scale, shift = canvas.shift
            guard let bubble = studio.current?.bubble else { throw StudioError("未选中测试气泡") }
            let wheel = ViewportEvent()
            wheel.precise = false
            wheel.gesturePhase = []
            wheel.point = canvas.convert(CGPoint(x: 25, y: 40), to: nil)
            wheel.delta.y = 1
            wheel.flags = .option
            for _ in 0..<3 { canvas.scrollWheel(with: wheel) }
            let bigger = studio.doc
            guard let grown = studio.current?.bubble, grown.rect.width > bubble.rect.width,
                  grown.rect.height > bubble.rect.height, (grown.rect.center - bubble.rect.center).length < 0.001,
                  grown.font_pt == bubble.font_pt, grown.tips == bubble.tips else { throw StudioError("气泡滚轮未保持中心和字号") }
            wheel.flags = .command
            for _ in 0..<2 { canvas.scrollWheel(with: wheel) }
            guard studio.current?.bubble.font_pt == bubble.font_pt + 2, canvas.scale == scale, canvas.shift == shift
            else { throw StudioError("字号滚轮错误改变画布") }
            let enlarged = studio.doc
            studio.undo()
            guard studio.doc == bigger else { throw StudioError("字号滚轮没有单独撤销") }
            studio.undo()
            guard studio.doc == old else { throw StudioError("气泡滚轮未合并") }
            studio.undo(true)
            studio.undo(true)
            guard studio.doc == enlarged else { throw StudioError("滚轮修改未能重做") }
            studio.undo()
            studio.undo()
            wheel.precise = true
            wheel.gesturePhase = .began
            wheel.delta.y = -2
            canvas.scrollWheel(with: wheel)
            wheel.gesturePhase = .changed
            for _ in 0..<7 { canvas.scrollWheel(with: wheel) }
            wheel.inertia = .changed
            wheel.flags = []
            wheel.delta.y = -70
            canvas.scrollWheel(with: wheel)
            guard studio.current?.bubble.font_pt == bubble.font_pt - 1, canvas.shift == shift else {
                throw StudioError("触控板累积或惯性错误")
            }
            studio.undo()
            studio.select(.base)
            wheel.inertia = []
            wheel.flags = .command
            wheel.precise = false
            wheel.delta.y = 1
            canvas.scrollWheel(with: wheel)
            guard canvas.scale > scale && studio.doc == old else { throw StudioError("非气泡选择未保留画布缩放") }
            canvas.fit()
            studio.select(.layer(id))
            print("✓ 气泡滚轮缩放与字号、分开撤销重做、触控板累积、惯性和画布缩放")
        }

        // Send real down/up pairs through AppKit. Calling select() directly misses
        // gesture arbitration, SwiftUI layout and the canvas update.
        static func checkInput(
            _ window: NSWindow, _ studio: Studio, capture: @MainActor (String) async throws -> Void
        ) async throws {
            let size = CGSize(width: 1024, height: 1792)
            let img = try Raster.make(size) { c in
                c.fill(CGRect(origin: .zero, size: size), color: "#bfd8f2".ink)
            }
            let base = try MediaImport.prepare(img, name: "底图.png", store: studio.library.assets)
            studio.newProject()
            studio.install([base], into: .primary)
            studio.addBubble("oval")
            guard let id = studio.current?.id else { throw StudioError("添加气泡失败") }
            studio.select(.base, openTab: false)
            studio.tab(.layers)
            try await capture("before-click")
            guard let canvas = studio.canvas else { throw StudioError("画布未就绪") }

            // Relative to the divider at the top-right of the canvas in this test window.
            let anchor = canvas.convert(CGPoint(x: canvas.bounds.maxX, y: 0), to: nil)
            var eventNumber = 0
            var stamp = CACurrentMediaTime()
            @MainActor func click(_ x: CGFloat, _ y: CGFloat, count: Int = 1) {
                eventNumber += 1
                let point = CGPoint(x: anchor.x + x, y: anchor.y - y)
                stamp = CACurrentMediaTime()
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: count,
                        pressure: 1)!
                    NSApp.postEvent(event, atStart: false)
                }
            }
            @MainActor func expect(_ name: String, _ condition: () -> Bool) async throws {
                let deadline = CACurrentMediaTime() + 1.5
                while !condition() {
                    if CACurrentMediaTime() > deadline {
                        try await capture("failed")
                        throw StudioError("未响应操作 · " + name)
                    }
                    try await Task.sleep(for: .milliseconds(1))
                }
            }
            @MainActor func measure(_ name: String, top: Selection, second: Selection) async throws {
                // Let initial window layout and any first-use drawing settle.
                try await Task.sleep(for: .milliseconds(850))
                window.displayIfNeeded()
                CATransaction.flush()
                let initial = canvas.artworkDraws
                var updates = [Double](), commits = [Double]()
                studio.selectionDidChange = {
                    updates.append((CACurrentMediaTime() - stamp) * 1000)
                }
                defer { studio.selectionDidChange = nil }
                for i in 0..<10 {
                    let first = i.isMultiple(of: 2)
                    let expected = first ? top : second
                    click(100, first ? 97 : 134)
                    try await expect("图层 \(i)") { canvas.previousTarget == expected && studio.inspector == .layers }
                    window.displayIfNeeded()
                    CATransaction.flush()
                    commits.append((CACurrentMediaTime() - stamp) * 1000)
                    try await Task.sleep(for: .milliseconds(180))
                }
                guard updates.count == commits.count else { throw StudioError("图层点击次数不符") }
                func median(_ values: [Double]) -> Double {
                    let ordered = values.sorted()
                    return (ordered[4] + ordered[5]) / 2
                }
                print(name, String(
                    format: "10 clicks (ms) · selection median %.2f · window median %.2f · max %.2f · artwork draws %d",
                    median(updates), median(commits), commits.max()!, canvas.artworkDraws - initial))
                guard median(updates) < 150 else { throw StudioError("图层单击响应过慢") }
                guard canvas.artworkDraws - initial < commits.count else { throw StudioError("切换图层时重复绘制画面") }
            }
            try await measure("底图 + 气泡", top: .layer(id), second: .base)
            let original = studio.doc
            @MainActor func motion(at point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
            }
            let center = canvas.convert(canvas.screen(studio.doc.rect.center), to: nil)
            let previousDraws = canvas.artworkDraws
            canvas.mouseMoved(with: motion(at: center))
            window.displayIfNeeded()
            guard canvas.hoverLayer == id, canvas.artworkDraws == previousDraws, studio.selection == .base else {
                throw StudioError("气泡悬停不应重绘画面或更改选中图层")
            }
            try await capture("hover-canvas")
            canvas.mouseExited(with: motion(at: center))
            guard canvas.hoverLayer == nil else { throw StudioError("移出画布后仍有预选框") }
            click(270, 97)
            try await expect("隐藏气泡") { studio.doc.layers.first?.pose.visible == false }
            guard studio.selection == .base else { throw StudioError("切换可见性时误选图层") }
            click(270, 97)
            try await expect("显示气泡") { studio.doc.layers.first?.pose.visible == true }
            click(100, 97)
            try await expect("选中气泡") { studio.selection == .layer(id) }
            try await Task.sleep(for: .milliseconds(65))
            click(100, 97, count: 2)
            try await expect("双击图层") { studio.inspector == .object }
            try await capture("double")
            try await checkHover(studio, dark: true)
            try await checkHover(studio, dark: false)
            guard studio.doc == original, studio.selection == .layer(id), studio.inspector == .object else {
                throw StudioError("悬停不应应用气泡样式或切换属性")
            }

            // Exercise the actual label hit target and more than one edit per drag.
            @MainActor func scrub(_ name: String, y: CGFloat, dx: CGFloat, flags: NSEvent.ModifierFlags = [],
                changed: () -> Bool) async throws
            {
                let baseline = studio.doc
                try await Task.sleep(for: .milliseconds(380))
                for i in 0...5 {
                    let point = CGPoint(x: anchor.x + 42 + dx * CGFloat(min(i, 4)) / 4, y: anchor.y - y)
                    let type: NSEvent.EventType = i == 0 ? .leftMouseDown : i == 5 ? .leftMouseUp : .leftMouseDragged
                    let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1)!
                    NSApp.postEvent(event, atStart: false)
                    try await Task.sleep(for: .milliseconds(32))
                }
                try await expect("拖动" + name) { !studio.inGesture && changed() && studio.undoName == "调整参数" }
                studio.undo()
                guard studio.doc == baseline else { throw StudioError(name + "未合并为一次撤销") }
            }
            try await scrub("不透明度", y: 666, dx: -16) { studio.current?.pose.opacity == 0.96 }
            studio.tab(.type)
            let sizeBefore = studio.current?.bubble.font_pt ?? 0
            try await scrub("字号", y: 294, dx: 16, flags: .shift) { studio.current?.bubble.font_pt == sizeBefore + 20 }
            studio.select(.base)
            studio.tab(.photo)
            try await scrub("曝光", y: 229, dx: 40, flags: .option) { studio.adjusted?.exposure == 2 }
            studio.select(.layer(id))
            studio.tab(.object)
            try await Task.sleep(for: .milliseconds(350))
            print("✓ 标题拖动不透明度、字号、曝光，含 Shift / Option 速度和单次撤销")

            try checkBubbleWheel(canvas, id)
            let tabs: [InspectorTab] = [.object, .type, .effects, .layers]
            for i in [1, 2, 3, 0, 2, 1, 3] {
                click(19 + 269 * (CGFloat(i) + 0.5) / 4, -21)
                try await expect(tabs[i].rawValue) { studio.inspector == tabs[i] }
                try await Task.sleep(for: .milliseconds(45))
            }
            let toolX = canvas.convert(.zero, to: nil).x / 2 - anchor.x
            for i in [0, 1, 2] {
                let before = studio.doc.layers.count
                click(toolX, 68 + CGFloat(i) * 35)
                try await expect("气泡、信息框和文字") { studio.doc.layers.count == before + 1 }
                if i > 0 {
                    try await expect("画布文字焦点") {
                        canvas.textLayer == studio.current?.id && canvas.entrance == nil
                            && studio.current?.bubble.style == (i == 1 ? "info" : "text")
                    }
                }
                try await Task.sleep(for: .milliseconds(65))
            }
            try await capture("tools")
            canvas.finishText()
            studio.change("多图层测试") { doc in
                let sample = doc.layers[0]
                doc.layers = (0..<500).map { i in
                    var layer = sample
                    layer.id = UUID()
                    layer.pose.scale = 0.2
                    layer.pose.pos = CGPoint(x: 32 + 50 * (i % 20), y: 42 + 70 * (i / 20))
                    return layer
                }
                doc.reorder()
            }
            studio.select(.base, openTab: false)
            studio.tab(.layers)
            try await capture("many-layers")
            try await measure("500 个气泡", top: .layer(studio.doc.layers[499].id), second: .layer(studio.doc.layers[498].id))
            let stacked = studio.doc
            let row = anchor + CGPoint(x: 100, y: -97)
            try await pointer(window, from: row, to: row + CGPoint(x: 0, y: -37))
            try await expect("图层拖动排序") { studio.doc.layers[498].id == stacked.layers[499].id }
            studio.undo()
            guard studio.doc == stacked else { throw StudioError("拖动图层排序未合并为一次撤销") }
        }
    }
#endif
