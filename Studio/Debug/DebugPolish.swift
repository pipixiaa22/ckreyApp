#if DEBUG
    import AppKit

    extension DebugTour {
        static func checkPolish(_ window: NSWindow, _ studio: Studio, capture: @MainActor (String) async throws -> Void)
            async throws
        {
            let root = studio.library.root
            func require(_ value: Bool, _ reason: String) throws {
                if !value { throw StudioError("交互检查失败 · " + reason) }
            }
            if StudioMotion.testReduced { NSApp.appearance = NSAppearance(named: .aqua) }
            studio.openFile(root.appendingPathComponent("fixtures/workflow.sbe"))
            for _ in 0..<600 where !studio.editing || studio.loadingPage || studio.canvas == nil || studio.busy != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let canvas = studio.canvas else { throw StudioError("画布未就绪") }
            @MainActor func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 43, clickCount: 1, pressure: 1)!
            }
            @MainActor func key(_ code: UInt16, _ value: String, _ flags: NSEvent.ModifierFlags, up: Bool = false) -> NSEvent {
                NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: value, charactersIgnoringModifiers: value, isARepeat: false, keyCode: code)!
            }
            // Settle the window, selection and inspector before measuring a
            // layer-only insertion. Initial display can change backing scale.
            if let existing = studio.doc.layers.first(where: { $0.kind == .bubble }) {
                studio.select(.layer(existing.id))
            }
            canvas.fit()
            try await capture("before-insert")
            try await Task.sleep(for: .milliseconds(200))
            window.displayIfNeeded()
            CATransaction.flush()
            let builds = canvas.backgroundBuilds
            let draws = canvas.artworkDraws
            studio.addBubble("thought")
            canvas.sync()
            let revision = studio.revision
            let animated = !canvas.reducedMotion
            try require((canvas.entrance != nil) == animated, "新建气泡弹入与减少动态效果")
            for _ in 0..<20 {
                window.displayIfNeeded()
                CATransaction.flush()
                try await Task.sleep(for: .milliseconds(20))
            }
            print("新建气泡 · 动画结束", canvas.entrance == nil, "额外修订", studio.revision - revision,
                "绘制", canvas.artworkDraws - draws, "背景重建", canvas.backgroundBuilds - builds)
            // Count the insertion and the final handoff together, including
            // any pending AppKit invalidation from the selection change.
            try require(canvas.entrance == nil && studio.revision == revision && canvas.artworkDraws - draws <= 2
                && canvas.backgroundBuilds == builds,
                "弹入结束应交还画布且不逐帧重绘")
            studio.editBubble { $0.setText("这是我的心声。") }
            canvas.fit()
            canvas.focus()
            try await capture("thought")
            let before = studio.doc
            guard let placement = canvas.overlays?.palette, let item = studio.current else {
                throw StudioError("缺少单选工具条")
            }
            try require(!placement.frame.intersects(canvas.screen(item.bounds)), "遮住选区")
            let copy = placement.frame.center - CGPoint(x: 14.5, y: 0)
            try await pointer(window, from: canvas.convert(copy, to: nil))
            try require(studio.doc.layers.count == before.layers.count + 1, "浮动工具条复制")
            studio.undo()
            try require(studio.doc == before && canvas.entrance == nil, "复制撤销不能触发新建动画")
            let handle = canvas.handles(item)[0]
            canvas.mouseMoved(with: mouse(.mouseMoved, handle))
            try require(canvas.hoverControl == .corner(0), "角点悬停")
            canvas.setZoom(90 / item.localRect.size.short)
            for index in [1, 3, 5, 7] {
                canvas.mouseMoved(with: mouse(.mouseMoved, canvas.handles(item)[index]))
                try require(canvas.hoverControl == .edge(index) && canvas.hoverHighlight?.path != nil, "边中点悬停")
                try require((canvas.hoverHighlight?.animation(forKey: "hover") != nil) == animated, "边中点减少动态效果")
            }
            canvas.mouseExited(with: mouse(.mouseMoved, .zero))
            try require(canvas.hoverControl == nil, "角点悬停清理")
            canvas.setZoom(20 / item.localRect.size.short)
            let tiny = canvas.handles(item)
            try require(canvas.control(tiny[0]) == nil, "极小选区隐藏角点仍有热区")
            guard case .resize(_, 4) = canvas.control(tiny[4]) else { throw StudioError("小选区缺少右下手柄") }
            canvas.setZoom(6 / item.localRect.size.long)
            let textPoint = canvas.convert(canvas.screen(item.bounds.center), to: nil)
            try await pointer(window, from: textPoint, clicks: 2)
            try require(canvas.textLayer == item.id && canvas.overlays?.palette == nil, "极小气泡双击输入")
            canvas.finishText()
            studio.tab(.object)
            canvas.fit()
            try await Task.sleep(for: .milliseconds(300))
            try await checkInspectorMotion(window, studio, capture: capture)
            try require(studio.doc == before, "收放样式或切换属性不应更改画稿")
            let e = studio.current!
            try require(e.bubble.choice == "thought" && e.bubble.tail_shape == "dots", "内心气泡")
            let corner = canvas.handles(e)[0] - CGPoint(x: 9, y: 9)
            let center = canvas.screen(e.bounds.center)
            let v = corner - center
            let point = center + v.applying(CGAffineTransform(rotationAngle: 0.48))
            canvas.mouseDown(with: mouse(.leftMouseDown, corner, .shift))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, point, .shift))
            try require(canvas.overlays?.palette == nil, "旋转时应隐藏工具条")
            try require(studio.current?.pose.rotation == 30 && studio.previewingInteraction, "角点吸附旋转")
            try await capture("rotation")
            canvas.cancelOperation(nil)
            try require(studio.doc == before && !studio.previewingInteraction, "旋转取消")
            canvas.mouseDown(with: mouse(.leftMouseDown, corner))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, point))
            canvas.mouseUp(with: mouse(.leftMouseUp, point))
            try require(abs(studio.current!.pose.rotation - 0.48 * 180 / .pi) < 0.01, "连续旋转")
            studio.undo()
            try require(studio.doc == before, "旋转一次撤销")
            let nearby = canvas.screen(studio.doc.rect.center) + CGPoint(x: 2, y: 7)
            canvas.mouseDown(with: mouse(.leftMouseDown, center))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, nearby))
            try require(!canvas.snapGuides.isEmpty, "吸附参考线")
            try await capture("snap")
            canvas.mouseDragged(with: mouse(.leftMouseDragged, nearby, .option))
            try require(canvas.snapGuides.isEmpty && studio.current!.bounds.midX != e.bounds.midX, "临时关闭吸附")
            canvas.cancelOperation(nil)
            canvas.keyDown(with: key(49, " ", []))
            canvas.mouseDown(with: mouse(.leftMouseDown, center))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, point))
            canvas.mouseUp(with: mouse(.leftMouseUp, point))
            canvas.keyUp(with: key(49, " ", [], up: true))
            try require(canvas.shift != .zero && !canvas.holdingSpace && studio.doc == before, "空格抓手")
            canvas.fit()
            canvas.startText(0)
            try require(canvas.overlays?.palette == nil, "输入文字时应隐藏工具条")
            guard let editor = canvas.textView else { throw StudioError("缺少文字编辑器") }
            editor.setSelectedRange(NSRange(location: 0, length: 2))
            _ = editor.performKeyEquivalent(with: key(11, "b", .command))
            try require(studio.doc.layers.count == before.layers.count && studio.current!.bubble.runs.first?.bold != nil,
                        "选区加粗")
            editor.keyDown(with: key(47, ".", [.command, .shift]))
            try require(studio.current!.bubble.runs.first?.size == CGFloat(e.bubble.font_pt + 1), "局部字号")
            canvas.finishText()
            canvas.focus()
            canvas.selectAll(nil)
            try require(studio.selectedIDs.count == studio.doc.layers.count, "全选")
            try await capture("common")
            studio.groupSelection()
            studio.tab(.layers)
            try await capture("layers")
            studio.undo()
            studio.select(.layer(e.id))
            studio.tab(.object)
            window.setContentSize(CGSize(width: 980, height: 640))
            try await capture("compact")
            try require(canvas.artwork.maxY <= canvas.bounds.height - CanvasOverlays.clearance + 0.01,
                "适应窗口时应避开缩放控件")
            let pageOrder = studio.publication.pages.map(\.id)
            let first = CGPoint(x: canvas.convert(.zero, to: nil).x + 163, y: 55)
            try await pointer(window, from: first, to: first + CGPoint(x: 102, y: 0))
            try require(studio.publication.pages[1].id == pageOrder[0] && studio.currentPage.id == pageOrder[0],
                "页条拖动排序及选中页")
            studio.undo()
            try require(studio.publication.pages.map(\.id) == pageOrder, "页条排序一次撤销")
            window.setContentSize(CGSize(width: 1240, height: 800))
            testPlan = ExportPlan(scope: .specified, orderedIDs: [7, 1, 4, 6, 9].map { studio.publication.pages[$0].id },
                                  revision: studio.revision)
            studio.showExport()
            try await capture("export")
            guard let sheet = window.attachedSheet else { throw StudioError("缺少导出窗口") }
            @MainActor func click(_ x: CGFloat, _ y: CGFloat) {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: sheet.frame.height - y),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                        context: nil, eventNumber: 48, clickCount: 1, pressure: 1)!
                    NSApp.postEvent(event, atStart: false)
                }
            }
            click(630, 242)
            try await Task.sleep(for: .milliseconds(650))
            try await capture("strip")
            click(787, 555)
            try await Task.sleep(for: .milliseconds(350))
            for _ in 0..<400 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(20)) }
            let out = root.appendingPathComponent("望潮岬 · 末班船.png")
            try require(try Raster.load(out).size == CGSize(width: 900, height: 6000), "五页长图尺寸")
            print("✓ Thought bubble, turn, snap, pan, bold, size, select all, compact inspector and 5-page strip")
        }

        private static func checkInspectorMotion(
            _ window: NSWindow, _ studio: Studio, capture: @MainActor (String) async throws -> Void
        ) async throws {
            // Use the actual disclosure and tab buttons. Capture during motion as
            // well as after it settles, when an overlapping old page is gone.
            @MainActor func click(_ x: CGFloat, _ y: CGFloat) throws {
                let p = CGPoint(x: window.frame.width - x, y: window.frame.height - y)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 52, clickCount: 1, pressure: 1)
                    else { throw StudioError("无法发送样式点击") }
                    NSApp.postEvent(event, atStart: false)
                }
            }
            @MainActor func sample(_ name: String, after delay: Int) async throws {
                try await Task.sleep(for: .milliseconds(delay))
                window.displayIfNeeded()
                guard let view = window.contentView?.superview,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                else { throw StudioError("无法读取属性栏过渡") }
                view.cacheDisplay(in: view.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(
                    to: studio.library.root.appendingPathComponent(name + ".png"))
            }
            try click(248, 260)
            try await sample("shapes-opening", after: 120)
            try await capture("shapes-open")
            guard studio.allBubbleShapes else { throw StudioError("展开样式失败") }
            try click(248, 484)
            try await sample("shapes-closing", after: 120)
            try await capture("shapes-closed")
            guard !studio.allBubbleShapes else { throw StudioError("收起样式失败") }
            try click(186, 73)
            try await sample("type-arrival", after: 65)
            guard studio.inspector == .type else { throw StudioError("切换文字属性失败") }
            try click(255, 73)
            try await sample("shapes-return", after: 65)
            guard studio.inspector == .object else { throw StudioError("返回形状属性失败") }
            try await Task.sleep(for: .milliseconds(220))
        }
    }
#endif
