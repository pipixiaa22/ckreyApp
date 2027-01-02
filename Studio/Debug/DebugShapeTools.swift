#if DEBUG
    import AppKit

    extension DebugTour {
        private static let shapeRun = UUID(uuidString: ProcessInfo.processInfo.environment["MANGA_SHAPE_RUN"] ?? "")
        private static let shapeDomain = "local.mangastudio.shape-ui.\(shapeRun ?? UUID())"
        static let shapePreferences = UserDefaults(suiteName: shapeDomain)!

        static func checkShapeTools(
            _ window: NSWindow, _ studio: Studio, capture: @MainActor (String) async throws -> Void
        )
            async throws
        {
            var retainForRelaunch = false
            defer { if !retainForRelaunch { shapePreferences.removePersistentDomain(forName: shapeDomain) } }
            if StudioMotion.testReduced { NSApp.appearance = NSAppearance(named: .aqua) }
            func require(_ value: Bool, _ reason: String) throws {
                if !value { throw StudioError("形状工具检查失败 · " + reason) }
            }
            if ProcessInfo.processInfo.environment["MANGA_SHAPE_REOPEN"] == "1" {
                try require(studio.bubbleOrder.keys.prefix(3) == ["blob", "caption", "oval"], "重启后顺序")
                try require(studio.bubbleShelf.creation == .irregular, "重启后默认设置")
                studio.newProject()
                studio.addBubble()
                try require(
                    studio.current?.bubble.choice == "blob" && studio.current?.bubble.tail_shape == "curved",
                    "新项目默认气泡")
                try require(await studio.save(), "保存新项目")
                print("✓ 重启后在另一项目库保留图标顺序和新建默认值")
                return
            }
            func wait(_ test: () -> Bool) async throws {
                for _ in 0..<400 {
                    if test() { return }
                    if let warning = studio.warning { throw StudioError(warning) }
                    try await Task.sleep(for: .milliseconds(20))
                }
                throw StudioError("形状面板未就绪")
            }
            func post(_ type: NSEvent.EventType, _ point: CGPoint, in target: NSWindow) throws {
                guard
                    let event = NSEvent.mouseEvent(
                        with: type, location: CGPoint(x: point.x, y: target.frame.height - point.y),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: target.windowNumber,
                        context: nil, eventNumber: 55, clickCount: 1, pressure: 1)
                else { throw StudioError("无法创建鼠标事件") }
                NSApp.postEvent(event, atStart: false)
            }
            func click(_ x: CGFloat, _ y: CGFloat, sheet: NSWindow? = nil) async throws {
                let point = CGPoint(x: x, y: y)
                try post(.leftMouseDown, point, in: sheet ?? window)
                try post(.leftMouseUp, point, in: sheet ?? window)
                try await Task.sleep(for: .milliseconds(330))
            }
            // A persistent scrollbar reserves space inside the inspector.
            // Anchor both the buttons and grid to its actual clip view.
            func shapeViewport(_ view: NSView) -> CGRect? {
                if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor {
                    let clip = scroll.contentView
                    let area = clip.convert(clip.bounds, to: nil)
                    let header = CGPoint(x: window.frame.width - 145, y: window.frame.height - 111)
                    if area.minX > window.frame.width / 2 && area.contains(header) { return area }
                }
                for child in view.subviews {
                    if let area = shapeViewport(child) { return area }
                }
                return nil
            }
            studio.openFile(studio.library.root.appendingPathComponent("fixtures/workflow.sbe"))
            try await wait { studio.editing && studio.busy == nil && studio.canvas != nil && !studio.loadingPage }
            studio.addBubble("thought", at: CGPoint(x: 668, y: 836))
            studio.editBubble { $0.setText("先听听海浪吧。") }
            studio.canvas?.fit()
            studio.canvas?.focus()
            try require(await studio.save(), "保存基准工程")
            let before = studio.publication
            let revision = studio.revision
            let selected = studio.selection
            try await capture("shapes-start")
            guard let view = window.contentView, let area = shapeViewport(view) else {
                throw StudioError("找不到形状检查器的滚动区域")
            }
            let w = area.maxX
            let grid = BubbleGridLayout(width: area.width - 32, count: studio.bubbleOrder.keys.count)
            print("形状面板可用宽度", area.width)
            func slot(_ i: Int) -> CGPoint {
                let cell = grid.rect(i)
                return CGPoint(x: area.minX + 16 + cell.midX, y: 130 + cell.midY)
            }
            func drag(_ index: Int, to end: CGPoint, sample: Bool = false) async throws {
                let start = slot(index)
                try post(.leftMouseDown, start, in: window)
                for i in 1...12 {
                    try post(.leftMouseDragged, start + (end - start) * (CGFloat(i) / 12), in: window)
                    try await Task.sleep(for: .milliseconds(14))
                }
                if sample { try await capture("shapes-dragging") }
                try post(.leftMouseUp, end, in: window)
                try await Task.sleep(for: .milliseconds(350))
            }
            try await click(w - 57, 112)
            try await capture("shapes-custom")
            try await click(slot(9).x, slot(9).y)
            try require(studio.publication == before, "自定义时点击不套用样式")
            try await drag(9, to: slot(0) + CGPoint(x: 9, y: 7), sample: true)
            try await capture("shapes-first")
            try require(studio.bubbleOrder.keys[0] == "blob", "跨行拖动不规则到第一格")
            try await drag(20, to: slot(1))
            try require(Array(studio.bubbleOrder.keys.prefix(3)) == ["blob", "caption", "oval"], "最后一项插入第二格")
            let sorted = studio.bubbleOrder
            try await drag(1, to: CGPoint(x: w - 370, y: 274))
            try require(studio.bubbleOrder == sorted, "拖出取消")
            try await click(w - 47, 111)
            try await capture("shapes-sorted")
            try require(
                studio.publication == before && studio.revision == revision && studio.selection == selected
                    && !studio.dirty,
                "排序不应改动原稿或撤销记录")
            try require(BubbleShapeOrder(preferences: shapePreferences) == sorted, "本机排序持久化")
            try await click(w - 57, 112)
            try await drag(0, to: slot(17))
            try require(studio.bubbleOrder.keys[17] == "blob", "向下跨行")
            try await click(w - 81, 111)
            try require(studio.bubbleOrder == sorted, "取消排序还原原顺序")
            try await click(w - 57, 112)
            try await click(w - 73, 480)
            try require(!studio.bubbleOrder.isCustom, "恢复出厂顺序")
            try await click(w - 81, 111)
            try require(studio.bubbleOrder == sorted, "取消重置顺序")
            try await click(w - 135, 111)
            try await wait { window.attachedSheet != nil }
            try await capture("shapes-defaults")
            guard let settings = window.attachedSheet else { throw StudioError("无法打开默认气泡") }
            try await click(242, 215, sheet: settings)
            try await click(329, 403, sheet: settings)
            try await capture("shapes-irregular")
            try require(!studio.bubbleShelf.hasDefault, "未保存的设置不得提前生效")
            try await click(settings.frame.width - 54, settings.frame.height - 33, sheet: settings)
            try await wait { window.attachedSheet == nil }
            try require(studio.bubbleShelf.creation == .irregular, "选定不规则和弧形")
            try require(studio.publication == before && !studio.dirty, "保存设置不改动当前作品")
            try require(BubbleShelf.load(shapePreferences).creation == .irregular, "默认气泡持久化")
            studio.performShortcut(.bubble)
            try require(
                studio.current?.bubble.style == "blob" && studio.current?.bubble.tail_shape == "curved", "新建采用默认值")
            try await capture("shapes-created")
            studio.undo()
            try require(studio.publication == before, "新建气泡可单步撤销")
            try await click(w - 135, 111)
            try await wait { window.attachedSheet != nil }
            if let settings = window.attachedSheet {
                try await click(252, settings.frame.height - 33, sheet: settings)
                try await click(settings.frame.width - 132, settings.frame.height - 33, sheet: settings)
            }
            try await wait { window.attachedSheet == nil }
            try require(studio.bubbleShelf.creation == .irregular && studio.bubbleOrder == sorted, "取消重置默认气泡")
            try await click(slot(1).x, slot(1).y)
            try require(studio.current?.bubble.choice == "caption", "排序后点击图标应应用对应样式")
            studio.undo()
            try require(studio.publication == before && studio.bubbleOrder == sorted, "撤销样式保留排序")
            try require(await studio.save(), "等待草稿保存")
            retainForRelaunch = shapeRun != nil
            print("✓ 气泡形状 · 自定义、跨行拖动、松手保存、拖出取消、撤销、原稿保护、不规则与弧形默认气泡")
        }
    }
#endif
