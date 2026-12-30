#if DEBUG
    import AppKit

    extension DebugTour {
        static func checkNavigation(_ window: NSWindow, _ studio: Studio) async throws {
            guard let folder = Bundle.main.url(forResource: "DouyinImport", withExtension: nil) else {
                throw StudioError("缺少测试素材")
            }
            // Import through a separate store so the first open also tests
            // decoding from disk. Later opens exercise the in-memory cache.
            let fixtureStore = try AssetStore(studio.library.assets.directory)
            let pages = try await MediaImport.openSamples(folder, store: fixtureStore)
            studio.newProject()
            studio.install(pages, into: .primary)
            studio.addBubble("oval")
            var expected = studio.publication
            guard await studio.save() else { throw StudioError("无法保存测试项目") }
            await studio.home()
            try await Task.sleep(for: .milliseconds(550))

            @MainActor func toolbar() -> [CGFloat] {
                (window.toolbar?.items ?? []).compactMap { item in
                    guard let view = item.view, view.window != nil else { return nil }
                    return view.convert(view.bounds, to: nil).minX
                }
            }

            for round in 1...4 {
                guard let project = studio.projects.first else { throw StudioError("未找到测试项目") }
                let start = CACurrentMediaTime()
                studio.open(project)
                var x = [CGFloat]()
                var drawn = 0.0
                while CACurrentMediaTime() - start < 5 {
                    try await Task.sleep(for: .milliseconds(4))
                    if let canvas = studio.canvas, canvas.window != nil, studio.busy == nil {
                        if drawn == 0 {
                            window.displayIfNeeded()
                            CATransaction.flush()
                            drawn = CACurrentMediaTime()
                        }
                        if let first = toolbar().filter({ $0 > 55 }).min() { x.append(first) }
                        if CACurrentMediaTime() - drawn > 0.42 { break }
                    }
                }
                guard drawn > 0, studio.publication == expected else {
                    throw StudioError("项目内容与上次返回前不一致")
                }
                guard let left = x.min(), let right = x.max(), right - left < 1 else {
                    throw StudioError("编辑器左上角工具栏在切换时发生位移")
                }
                if round.isMultiple(of: 2) { studio.addBubble("oval") }
                expected = studio.publication
                try await Task.sleep(for: .milliseconds(75))
                let back = CACurrentMediaTime()
                await studio.home()
                let returned = CACurrentMediaTime()
                try await Task.sleep(for: .milliseconds(1))
                window.displayIfNeeded()
                CATransaction.flush()
                let committed = CACurrentMediaTime()
                guard !studio.editing, studio.projects.count == 1 else { throw StudioError("未返回项目库") }
                print(String(format: "Round %d · open %.1f ms · home %.1f ms · library %.1f ms · toolbar x %.1f...%.1f",
                    round, (drawn - start) * 1000, (returned - back) * 1000, (committed - back) * 1000,
                    left, right))
                guard try studio.library.load(project.id) == expected else { throw StudioError("返回前的修改没有保存") }
                try await Task.sleep(for: .milliseconds(400))
            }
            try await checkFolderDrop(window, studio)
        }

        // Use a real cross-column drag. Calling moveProject directly would
        // miss differences between AppKit list cells and SwiftUI coordinates.
        private static func checkFolderDrop(_ window: NSWindow, _ studio: Studio) async throws {
            let parent = try studio.library.addFolder("漫画")
            let child = try studio.library.addFolder("第一话", parent: parent)
            studio.refresh()
            studio.filter = .unfiled
            try await Task.sleep(for: .milliseconds(400))
            let top = window.contentLayoutRect.maxY
            let start = CGPoint(x: 350, y: top - 408)
            let end = CGPoint(x: 85, y: top - 292)
            let now = ProcessInfo.processInfo.systemUptime
            for i in 0...16 {
                let type: NSEvent.EventType = i == 0 ? .leftMouseDown : (i == 16 ? .leftMouseUp : .leftMouseDragged)
                let point = start + (end - start) * (CGFloat(i) / 16)
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: now + Double(i) / 60, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 31, clickCount: 1, pressure: 1) else { throw StudioError("无法创建拖动事件") }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(550))
            guard !studio.editing, studio.filtered.isEmpty, try studio.library.list().first?.folder == child else {
                throw StudioError("从未分类拖入子文件夹失败")
            }
            print("✓ Drag from Unfiled into a nested folder")
        }
    }

    private extension MediaImport {
        static func openSamples(_ root: URL, store: AssetStore) async throws -> [Prepared] {
            var items = [Prepared]()
            for name in ["01", "02", "03"] {
                items.append(try await load(root.appendingPathComponent("sample/\(name).png"), into: store))
            }
            return items
        }
    }
#endif
