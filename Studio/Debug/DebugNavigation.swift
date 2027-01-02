#if DEBUG
    import AppKit

    extension DebugTour {
        static let guideDomain = ProcessInfo.processInfo.environment["MANGA_GUIDE_RUN"]
            .flatMap(UUID.init(uuidString:)).map { "MangaStudio.introduction." + $0.uuidString }

        static var guideCard = CGRect.zero
        static var guideFocus = CGRect.zero

        static func checkIntroduction(_ window: NSWindow, _ studio: Studio, domain: String,
                                      capture: @MainActor (String) async throws -> Void) async throws {
            await studio.waitForCatalog()
            if ProcessInfo.processInfo.environment["MANGA_GUIDE_PHASE"] == "reopen" {
                defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
                try await capture("reopen")
                guard studio.introduction == nil, window.attachedSheet == nil else { throw StudioError("引导重复出现") }
                print("✓ 重启后不再自动打开引导")
                return
            }
            func check(_ step: GuideStep) async throws {
                try await capture("guide-\(step)")
                guard studio.introduction?.step == step, !guideCard.isEmpty, window.attachedSheet == nil,
                      step == .export || (!guideFocus.isEmpty && !guideFocus.intersects(guideCard)) else {
                    throw StudioError("引导位置异常 \(step) · \(guideCard) / \(guideFocus)")
                }
            }
            func click(_ x: CGFloat, _ y: CGFloat) async throws {
                try await pointer(window, from: CGPoint(x: x, y: window.contentLayoutRect.height - y))
            }
            func next() async throws { try await click(guideCard.maxX - 52, guideCard.maxY - 32) }
            func skip() async throws { try await click(guideCard.maxX - 32, guideCard.minY + 25) }
            try await check(.starters)
            if StudioMotion.testReduced {
                try await skip()
            } else {
                try await next()
                try await check(.folders)
                try await next()
                try await check(.tools)
                try await next()
                try await check(.bubble)
                try await click(guideFocus.midX, guideFocus.midY)
                try await check(.canvas)
                guard let practice = studio.introduction?.practice, practice.doc.layers.count == 1,
                      let canvas = practice.canvas, let bubble = practice.current else { throw StudioError("未添加练习气泡") }
                let point = canvas.convert(canvas.screen(bubble.bounds.center), to: nil)
                guard window.contentView?.superview?.hitTest(point) === canvas else { throw StudioError("画布被引导层遮挡") }
                func mouse(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 4, clickCount: 1, pressure: 1)!
                }
                let end = point + CGPoint(x: 54, y: 28)
                canvas.mouseDown(with: mouse(.leftMouseDown, point))
                canvas.mouseDragged(with: mouse(.leftMouseDragged, end))
                canvas.mouseUp(with: mouse(.leftMouseUp, end))
                guard practice.current?.bounds != bubble.bounds else { throw StudioError("高亮区挡住了气泡拖动") }
                try await next()
                try await check(.inspector)
                let before = practice.doc
                try await click(guideFocus.minX + 115, guideFocus.minY + 100)
                guard practice.doc != before else { throw StudioError("高亮区挡住了气泡形状") }
                try await next()
                try await check(.pages)
                try await click(guideFocus.minX + 265, guideFocus.midY)
                guard practice.pageIndex == 1 else { throw StudioError("高亮区挡住了翻页") }
                try await next()
                try await check(.export)
                try await next()
            }
            guard studio.introduction == nil, !studio.editing, studio.projects.isEmpty,
                  try studio.library.list().isEmpty else { throw StudioError("引导没有正常关闭或写入了项目") }
            NSApp.appearance = NSAppearance(named: .aqua)
            window.setContentSize(CGSize(width: 1010, height: 672))
            studio.newProject()
            studio.addBubble("oval")
            let document = studio.publication
            let projectID = studio.project?.id
            studio.showSettings(.shortcuts)
            try await capture("settings-guide")
            guard let settings = window.attachedSheet else { throw StudioError("设置未打开") }
            try await pointer(settings, from: CGPoint(x: 79, y: 37))
            try await capture("replay")
            guard studio.introduction?.step == .starters, window.attachedSheet == nil else { throw StudioError("无法重看引导") }
            try await next()
            try await next()
            try await capture("replay-tools")
            guard studio.introduction?.step == .tools, let temporary = studio.introduction?.practice?.library.root else {
                throw StudioError("重看时未进入练习稿")
            }
            try await click(guideCard.minX + 50, guideCard.maxY - 30)
            guard studio.introduction?.step == .folders else { throw StudioError("未返回上一步") }
            try await skip()
            guard !FileManager.default.fileExists(atPath: temporary.path) else { throw StudioError("练习稿未清理") }
            guard studio.introduction == nil, studio.publication == document, studio.project?.id == projectID,
                  studio.canvas?.window === window else { throw StudioError("退出引导后未恢复原稿") }
            print("✓ 真实界面高亮引导、设置重看、跳过与退出")
        }

        static var recoveryDomain: String {
            "MangaStudio.recovery." + (ProcessInfo.processInfo.environment["MANGA_RECOVERY_RUN"] ?? "isolated")
        }
        static func checkRecovery(_ step: String, _ studio: Studio,
                                  capture: @MainActor (String) async throws -> Void) async throws {
            let root = studio.library.root
            guard ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"] == root.path,
                  ProcessInfo.processInfo.environment["MANGA_RECOVERY_RUN"].flatMap(UUID.init(uuidString:)) != nil
            else { throw StudioError("会话检查缺少隔离库") }
            let cursor = root.appendingPathComponent("page.txt")
            await studio.waitForCatalog()
            switch step {
            case "interrupt":
                guard studio.projects.isEmpty else { throw StudioError("测试库已有项目") }
                studio.openFile(root.appendingPathComponent("fixtures/workflow.sbe"))
                try await waitForOpen(studio)
                guard studio.pageCount == 12 else { throw StudioError("恢复测试缺少 12 页样稿") }
                studio.goToPage(7)
                try Data(studio.currentPage.id.uuidString.utf8).write(to: cursor)
                // Simulate losing the process without running termination
                // observers. Only the test preference domain is synchronized.
                guard UserDefaults(suiteName: recoveryDomain)?.synchronize() == true else {
                    throw StudioError("无法刷新测试偏好")
                }
                _exit(0)
            case "resume":
                guard !studio.editing, studio.interruptedProject != nil, studio.sheet == nil else {
                    throw StudioError("首页没有非阻塞恢复提示")
                }
                try await capture("recovery")
                studio.resumeInterruptedProject()
                try await waitForOpen(studio)
                let expected = try String(contentsOf: cursor, encoding: .utf8)
                guard studio.currentPage.id.uuidString == expected, studio.pageIndex == 7 else {
                    throw StudioError("恢复到了错误页面")
                }
                try await capture("resumed")
            case "clean":
                guard !studio.editing, studio.interruptedProject == nil, studio.projects.count == 1 else {
                    throw StudioError("正常退出后错误提示恢复或丢失项目")
                }
                UserDefaults.standard.removePersistentDomain(forName: recoveryDomain)
            default: throw StudioError("会话检查参数错误")
            }
            print("✓ 会话恢复", step)
            try Data("ok".utf8).write(to: root.appendingPathComponent(step + ".txt"))
        }
        private static func waitForOpen(_ studio: Studio) async throws {
            for _ in 0..<600 where studio.busy != nil || studio.loadingPage {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard studio.busy == nil, studio.editing, !studio.loadingPage, studio.warning == nil else {
                throw StudioError(studio.warning ?? "恢复测试项目未就绪")
            }
        }
    }

    /// Measure a real main queue callback's lateness separately from the total
    /// duration of a worker job. The fixture lives in an isolated test store.
    @MainActor private final class LibraryHeartbeat {
        var gaps = [Double]()
        private var active = true
        init() { tick() }
        private func tick() {
            let deadline = DispatchTime.now() + .milliseconds(1)
            DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
                guard let self, self.active else { return }
                let wait = Double(DispatchTime.now().uptimeNanoseconds) - Double(deadline.uptimeNanoseconds)
                self.gaps.append(max(0, wait) / 1e6)
                self.tick()
            }
        }
        func report(_ event: String, extra: Double) throws -> Double {
            active = false
            guard !gaps.isEmpty else { throw StudioError("未采集到窗口响应样本") }
            let sorted = gaps.sorted()
            let peak = max(extra, sorted.last!)
            print(String(format: "stall,%@,%d,%.4f,%.4f,%.4f", event, gaps.count, sorted[sorted.count / 2],
                         sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1], peak))
            return peak
        }
    }

    extension DebugTour {
        private static var observedCards: Set<String>?
        static func observeCard(_ id: String) { observedCards?.insert(id) }

        private static func stressLibrary(_ window: NSWindow, _ studio: Studio) async throws {
            let db = studio.library
            guard ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"] == db.root.path,
                  try db.list().isEmpty else { throw StudioError("压力测试必须使用空的隔离库") }
            let items = try await Task.detached(priority: .userInitiated) {
                for index in 0..<200 {
                    try autoreleasepool {
                        let size = CGSize(width: 360, height: 240)
                        let image = try Raster.make(size) { c in
                            c.fill(CGRect(origin: .zero, size: size), color: "#457296".ink)
                            c.fill(CGRect(x: 35, y: 22, width: 28 + index, height: 155), color: "#fff1de".ink)
                        }
                        let source = try MediaImport.prepare(image, name: "封面.png", store: db.assets, cache: false)
                        let thumbnail = try image.encoded(.jpeg, quality: 0.85)
                        let project = Project(name: "连载 \(index)")
                        var book = Publication(pages: (0..<8).map { _ in PublicationPage(source) })
                        for version in 1...5 {
                            book.pages[0].artwork.pageTitle = "第 \(version) 稿"
                            try db.save(project, publication: book, thumbnail: thumbnail, kind: "manual")
                        }
                    }
                }
                let items = try db.list()
                let revisions = try items.flatMap { try db.history($0.id) }
                guard items.count == 200, revisions.count == 1000 else { throw StudioError("压力库规模不符") }
                let opened = Library.openCount
                let start = CACurrentMediaTime()
                var bytes = 0
                for item in revisions { bytes += try db.thumbnail(item.id).count }
                print(String(format: "sqlite,1000,%d,%d,%.3f", Library.openCount - opened, bytes,
                             (CACurrentMediaTime() - start) * 1000))
                return items
            }.value
            observedCards = []
            defer { observedCards = nil }
            studio.projects = items
            try await Task.sleep(for: .milliseconds(700))
            func scrollers(_ view: NSView) -> [NSScrollView] {
                (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollers)
            }
            guard let content = window.contentView,
                  let scroll = scrollers(content).first(where: { $0.contentView.documentRect.height > 5000 }) else {
                throw StudioError("未找到项目卡片滚动区")
            }
            let origin = scroll.contentView.bounds.origin
            let span = scroll.contentView.documentRect.height - scroll.contentView.bounds.height
            let steps = Int(ceil(span / 54))
            let heartbeat = LibraryHeartbeat()
            var longest = 0.0
            for step in 0...(2 * steps) {
                let start = CACurrentMediaTime()
                let y = CGFloat(steps - abs(steps - step)) / CGFloat(steps) * span
                scroll.contentView.scroll(to: CGPoint(x: origin.x, y: origin.y + y))
                scroll.reflectScrolledClipView(scroll.contentView)
                let moved = CACurrentMediaTime()
                window.displayIfNeeded()
                let drawn = CACurrentMediaTime()
                CATransaction.flush()
                let committed = CACurrentMediaTime()
                let cost = (committed - start) * 1000
                if cost > 8 {
                    print(String(format: "step,%d,%.3f,%.3f,%.3f", step, 1000 * (moved - start),
                                 1000 * (drawn - moved), 1000 * (committed - drawn)))
                }
                longest = max(longest, cost)
                try await Task.sleep(for: .milliseconds(16))
            }
            try await Task.sleep(for: .milliseconds(250))
            print("grid", span, steps, "max synchronous ms", longest)
            let scrollPeak = try heartbeat.report("scroll", extra: longest)
            guard observedCards == Set(items.map(\.id)) else {
                throw StudioError("滚动未展示全部项目，实际 \(observedCards?.count ?? 0) 个")
            }
            let item = items[0]
            let action = LibraryHeartbeat()
            let start = CACurrentMediaTime()
            studio.perform { try $0.delete(item.id) }
            let blocked = (CACurrentMediaTime() - start) * 1000
            for _ in 0..<1000 where studio.projects.count == 200 && studio.warning == nil {
                try await Task.sleep(for: .milliseconds(5))
            }
            let elapsed = (CACurrentMediaTime() - start) * 1000
            try await Task.sleep(for: .milliseconds(400))
            let deletionPeak = try action.report("delete", extra: blocked)
            print(String(format: "remove,%.4f,%.4f", blocked, elapsed))
            guard studio.projects.count == 199, try db.history(item.id).isEmpty,
                  !studio.projects.contains(where: { $0.id == item.id }) else {
                throw StudioError(studio.warning ?? "删除未刷新目录与历史")
            }
            print("stress max ms", max(scrollPeak, deletionPeak))
            let point = CGPoint(x: 350, y: window.contentLayoutRect.maxY - 408)
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 90, clickCount: 1, pressure: 1) else {
                    throw StudioError("无法创建点击事件")
                }
                window.sendEvent(event)
            }
            for _ in 0..<500 where !studio.editing { try await Task.sleep(for: .milliseconds(10)) }
            guard studio.project?.id == items[1].id else { throw StudioError("滚动复用后卡片指向过期的项目") }
            print("✓ 200 cards, 1000 revisions and recycled click target")
        }
    }

    extension DebugTour {
        static func checkNavigation(_ window: NSWindow, _ studio: Studio) async throws {
            if ProcessInfo.processInfo.environment["MANGA_LIBRARY_BENCH"] == "1" {
                try await stressLibrary(window, studio)
                return
            }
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
            studio.loadCatalog()
            await studio.waitForCatalog()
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
