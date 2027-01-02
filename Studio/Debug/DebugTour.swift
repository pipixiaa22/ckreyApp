#if DEBUG
    import AppKit

    // Opt-in integration run using only a fresh disposable library.
    @MainActor enum DebugTour {
        static let updateDomain = "MangaStudio.updates." + UUID().uuidString
        static var active = false

        static func updateFixture(_ defaults: UserDefaults) -> SoftwareUpdates {
            defaults.set(true, forKey: "softwareUpdates.automatic")
            defaults.set(true, forKey: "softwareUpdates.installOnQuit")
            let release = StudioRelease(version: "1.5.7", page: StudioRelease.releases, download: nil,
                size: 43_832_797, notes: """
                ### 漫画编辑
                - 形状选择和更多排版选项采用统一的卡片布局。
                - 鼠标移到选框的边中点时，手柄会高亮显示。
                ### 软件更新
                - 手动检查时，先查看更新日志，再决定是否更新。
                - 更新选项与操作按钮靠右对齐。
                ### 其他改进
                - 改善浅色模式下侧栏的滚动渐隐效果。
                - 修复新建气泡后立即输入文字时可能出现的重影。
                """)
            return SoftwareUpdates(defaults: defaults, installed: "1.5.6", prepare: { _, _, report in
                report(.downloading(12_000_000, 43_832_797))
                try await Task.sleep(for: .seconds(30))
                throw StudioError("模拟下载超时")
            }, fetch: { release })
        }

        private static func checkUpdateReview(_ window: NSWindow, _ studio: Studio,
                                              capture: (String) async throws -> Void) async throws {
            guard let settings = window.attachedSheet else { throw StudioError("未显示软件更新设置") }
            try await pointer(settings, from: CGPoint(x: 660, y: settings.frame.height - 173))
            try await capture("update-review")
            let updates = studio.updates
            guard let review = settings.attachedSheet, updates.review?.version == "1.5.7",
                updates.progress == .idle else { throw StudioError("手动检查应等待用户确认") }
            try await pointer(review, from: CGPoint(x: review.frame.width - 120, y: 34))
            try await capture("update-cancelled")
            guard settings.attachedSheet == nil, updates.review == nil, updates.progress == .idle,
                updates.installOnQuit, !updates.restartRequested else { throw StudioError("取消更新后状态错误") }
            try await pointer(settings, from: CGPoint(x: 665, y: settings.frame.height - 173))
            guard let confirm = settings.attachedSheet else { throw StudioError("未能重新打开更新日志") }
            try await pointer(confirm, from: CGPoint(x: confirm.frame.width - 50, y: 34))
            try await capture("update-downloading")
            guard case .downloading = updates.progress else { throw StudioError("确认更新未启动下载") }
            updates.cancelDownload()
            guard updates.progress == .idle, !updates.restartRequested else { throw StudioError("无法取消下载") }
            studio.sheet = nil
            for _ in 0..<100 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(20)) }
            // The menu command starts its check before Settings has appeared.
            studio.showUpdateSettings(checkNow: true)
            try await Task.sleep(for: .milliseconds(700))
            guard window.attachedSheet?.attachedSheet != nil, updates.review?.version == "1.5.7",
                updates.progress == .idle else { throw StudioError("菜单检查更新未显示新版确认窗口") }
            updates.dismissReview()
            try await Task.sleep(for: .milliseconds(300))
            print("✓ 模拟新版 · 自动下载已开启，手动检查仍先确认，取消、重新查看、下载和取消下载")
        }

        // Return from the current main-actor job before AppKit spins its
        // termination run loop. Otherwise the shutdown task cannot resume.
        private static func finishTour() {
            RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }

        static func start(window: NSWindow, studio: Studio) {
            guard !active, ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"] != nil,
                studio.projects.isEmpty || ProcessInfo.processInfo.environment["MANGA_RECOVERY_RUN"] != nil
            else { return }
            active = true
            let root = studio.library.root
            let fm = FileManager.default
            Task {
                do {
                    @MainActor func capture(_ name: String) async throws {
                        try await Task.sleep(for: .milliseconds(440))
                        try snapshot(name)
                    }
                    @MainActor func snapshot(_ name: String) throws {
                        var activeWindow = window
                        while let sheet = activeWindow.attachedSheet { activeWindow = sheet }
                        guard let content = activeWindow.contentView else {
                            throw StudioError("窗口未就绪")
                        }
                        let view = content.superview ?? content
                        guard
                            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                        else {
                            throw StudioError("无法读取原生窗口")
                        }
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                        NSColor.windowBackgroundColor.setFill()
                        view.bounds.fill()
                        NSGraphicsContext.restoreGraphicsState()
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try rep.representation(using: .png, properties: [:])?.write(
                            to: root.appendingPathComponent(name + ".png"))
                    }
                    guard let screen = window.screen, window.frame == screen.visibleFrame,
                        !window.styleMask.contains(.fullScreen) else {
                        throw StudioError("启动窗口未铺满可用桌面：\(window.frame)，预期 \(String(describing: window.screen?.visibleFrame))")
                    }
                    print("✓ 启动窗口铺满可用桌面", window.frame)
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                    window.setContentSize(.init(width: 1240, height: 800))
                    if let domain = guideDomain {
                        try await checkIntroduction(window, studio, domain: domain, capture: capture)
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    if let step = ProcessInfo.processInfo.environment["MANGA_RECOVERY_PHASE"] {
                        try await checkRecovery(step, studio, capture: capture)
                        finishTour()
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_UPDATES_CHECK"] == "1" {
                        defer { UserDefaults.standard.removePersistentDomain(forName: updateDomain) }
                        if StudioMotion.testReduced { NSApp.appearance = NSAppearance(named: .aqua) }
                        studio.showSettings(.updates)
                        try await capture("updates")
                        if ProcessInfo.processInfo.environment["MANGA_UPDATE_PREVIEW"] == "1" {
                            try await checkUpdateReview(window, studio, capture: capture)
                        } else {
                            await studio.updates.check(manual: true)?.value
                            try await capture("updates-result")
                            studio.updates.dismissReview()
                        }
                        studio.sheet = nil
                        for _ in 0..<100 where window.attachedSheet != nil {
                            try await Task.sleep(for: .milliseconds(20))
                        }
                        if case .failed(let reason) = studio.updates.status { throw StudioError(reason) }
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    // Interactive inspection only. Opens the video workspace
                    // with the bundled story. Never clicks export or upload.
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_FILM_PREVIEW"] == "1" {
                        studio.openFile(root.appendingPathComponent("fixtures/workflow.sbe"))
                        for _ in 0..<600 where studio.busy != nil || studio.loadingPage {
                            try await Task.sleep(for: .milliseconds(25))
                        }
                        let ids = try ExportPlan.parse("1,2,5,8", in: studio.publication)
                        studio.startFilm(ids: ids)
                        studio.filmSession?.edit("预览无声漫画") { film in
                            film.ratio = .original
                            for i in film.scenes.indices {
                                film.scenes[i].ordered = true
                                for j in film.scenes[i].cues.indices { film.scenes[i].cues[j].silent = true }
                            }
                        }
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_SHAPE_CHECK"] == "1" {
                        try await checkShapeTools(window, studio, capture: capture)
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_POLISH_CHECK"] == "1" {
                        try await checkPolish(window, studio, capture: capture)
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_FILM_CHECK"] == "1" {
                        try await checkFilm(window, studio, capture: capture)
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_BUBBLE_BENCH"] == "1" {
                        try await bubbleBenchmark(window, studio)
                        guard await studio.save() else { throw StudioError("基准测试工程保存失败") }
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    if let scenario = ProcessInfo.processInfo.environment["MANGA_BOOK_BENCH"] {
                        try await bookBenchmark(scenario, window, studio)
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_ENGLISH_CHECK"] == "1" {
                        try await checkEnglish(window, studio, capture: capture)
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_BOOK_CHECK"] == "1" {
                        try await checkWorkflow(window, studio, capture: capture)
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_NAV_CHECK"] == "1" {
                        try await checkNavigation(window, studio)
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    // Interactive handoff check. Never initiate an upload from a test launch.
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_EXPORT_CHECK"] == "1" {
                        guard let folder = Bundle.main.url(forResource: "DouyinImport", withExtension: nil) else {
                            throw StudioError("缺少图文扩展")
                        }
                        studio.load(["01", "02", "03"].map { folder.appendingPathComponent("sample/\($0).png") })
                        for _ in 0..<300 where studio.busy != nil { try await Task.sleep(for: .milliseconds(30)) }
                        guard studio.pageCount == 3 else { throw StudioError("测试图导入失败") }
                        studio.showExport()
                        try await capture("creator-export")
                        if ProcessInfo.processInfo.environment["MANGA_STUDIO_POST_CHECK"] == "1" {
                            guard let sheet = window.attachedSheet, let content = sheet.contentView else {
                                throw StudioError("未打开图文导出面板")
                            }
                            @MainActor func editor(in view: NSView) -> TopicTextView? {
                                if let field = view as? TopicTextView { return field }
                                for child in view.subviews {
                                    if let field = editor(in: child) { return field }
                                }
                                return nil
                            }
                            guard let field = editor(in: content), field.string == CreatorPost.newDraft.text else {
                                throw StudioError("缺少默认话题")
                            }
                            let box = field.convert(field.visibleRect, to: nil)
                            let point = CGPoint(x: box.maxX - 20, y: box.minY - 18)
                            for stage in ["expand", "collapse"] {
                                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                                    guard let event = NSEvent.mouseEvent(
                                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: sheet.windowNumber, context: nil, eventNumber: 51, clickCount: 1, pressure: 1
                                    ) else { throw StudioError("无法生成定时开关事件") }
                                    NSApp.postEvent(event, atStart: false)
                                }
                                try await Task.sleep(for: .milliseconds(120))
                                try snapshot("post-" + stage + "-mid")
                                try await capture("post-" + stage)
                            }
                            studio.sheet = nil
                            for _ in 0..<100 where window.attachedSheet != nil {
                                try await Task.sleep(for: .milliseconds(20))
                            }
                            try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                            finishTour()
                        }
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_INPUT_CHECK"] == "1" {
                        try await checkInput(window, studio, capture: capture)
                        try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                        finishTour()
                        return
                    }
                    try await capture("home")
                    try checkSampleArt()
                    let examples = root.appendingPathComponent("fixtures")
                    let urls = try fm.contentsOfDirectory(at: examples, includingPropertiesForKeys: nil).filter {
                        $0.pathExtension == "sbe"
                    }.sorted { $0.path < $1.path }
                    var prepared = [Prepared]()
                    var samples = [PublicationPage]()
                    for url in urls {
                        let entry = try Portable.read(url, into: studio.library.assets)
                        let bank = try await MediaImport.open(entry.publication, store: studio.library.assets)
                        studio.enter(Project(name: entry.name), entry.publication, bank)
                        guard await studio.save("import") else { throw StudioError("导入失败") }
                        var art = entry.publication.cover
                        art.pageTitle = entry.name.components(separatedBy: " · ").first
                        samples.append(PublicationPage(art))
                        if let base = entry.publication.cover.base, let ref = base.ref, let src = bank.values[ref] {
                            prepared.append(Prepared(media: base.media, source: src))
                        }
                    }
                    guard prepared.count >= 2 else { throw StudioError("Missing sample projects") }
                    await studio.home()
                    try await capture("library")
                    let sample = root.appendingPathComponent("三页漫画示例.sbe")
                    let book = Publication(pages: samples)
                    try Portable(name: "周末小记", publication: book).write(sample, from: studio.library.assets)
                    studio.openFile(sample)
                    for _ in 0..<300 where studio.busy != nil { try await Task.sleep(for: .milliseconds(20)) }
                    guard studio.pageCount == 3 else { throw StudioError("三页导入失败") }
                    try await capture("publication")
                    studio.goToPage(1)
                    if let balloon = studio.doc.layers.first {
                        studio.select(.layer(balloon.id))
                        studio.tab(.type)
                    }
                    try await capture("publication-edit")
                    studio.goToPage(2)
                    try await capture("publication-end")
                    studio.goToPage(1)
                    studio.showExport()
                    try await capture("publication-export")
                    studio.sheet = nil
                    try await Task.sleep(for: .milliseconds(320))
                    await studio.home()
                    try await capture("publication-library")
                    let series = try studio.library.addFolder("周末企划")
                    let drafts = try studio.library.addFolder("草稿", parent: series)
                    let chapter = try studio.library.addFolder("第二话", parent: drafts)
                    _ = try studio.library.addFolder("已发布", parent: series)
                    studio.loadCatalog()
                    await studio.waitForCatalog()
                    guard let card = studio.projects.first(where: { $0.pageCount == 3 }) else {
                        throw StudioError("缺少多页项目")
                    }
                    studio.filter = .unfiled
                    studio.moveProject(card, to: chapter)
                    await studio.catalogTask?.value
                    guard !studio.filtered.contains(where: { $0.id == card.id }),
                          try studio.library.list().first(where: { $0.id == card.id })?.folder == chapter else {
                        throw StudioError("项目移动失败")
                    }
                    studio.filter = .folder(chapter)
                    guard studio.filtered.map(\.id) == [card.id] else { throw StudioError("子文件夹筛选失败") }
                    try await capture("folders")
                    studio.showSettings(.shortcuts)
                    try await capture("shortcuts")
                    studio.sheet = nil
                    studio.filter = .all
                    try await Task.sleep(for: .milliseconds(350))
                    studio.newProject("manga")
                    studio.install(Array(prepared.prefix(2)), into: .pair)
                    studio.editPage { $0.layout.split_angle = -12 }
                    try await capture("page")
                    studio.addBubble("oval", at: CGPoint(x: 835, y: 165))
                    studio.editBubble {
                        $0.text = "周末见！"
                        $0.tips = [CGPoint(x: -147, y: 205)]
                        $0.setFont("PingFang SC", size: 48, bold: true, italic: false)
                    }
                    try await capture("bubble")
                    studio.tab(.type)
                    try await capture("type")
                    studio.select(.panel(1))
                    studio.adjust(.init(darken: 35, blur: 12))
                    try await capture("photo")
                    studio.tab(.layers)
                    try await capture("layers")
                    await studio.save()
                    studio.newProject("collage")
                    studio.install(prepared, into: .panels(0))
                    try await capture("collage")
                    await studio.home()
                    try await capture("saved")
                    if let card = studio.projects.first {
                        studio.sheet = .history(card)
                        try await capture("history")
                        studio.sheet = nil
                        try await Task.sleep(for: .milliseconds(350))
                    }
                    NSApp.appearance = NSAppearance(named: .aqua)
                    window.appearance = NSAppearance(named: .aqua)
                    window.setContentSize(.init(width: 1010, height: 672))
                    studio.newProject()
                    studio.install([prepared[0]], into: .primary)
                    try await capture("compact")
                    studio.sheet = .crop
                    try await capture("crop")
                    studio.sheet = nil
                    try await Task.sleep(for: .milliseconds(350))
                    studio.sheet = .export
                    try await capture("export")
                    studio.sheet = nil
                    try await Task.sleep(for: .milliseconds(350))
                    studio.toggleDual()
                    studio.install([prepared[1]], into: .right)
                    studio.toggleMeme()
                    try await capture("dual")
                    let video = examples.appendingPathComponent("sample.mp4")
                    if fm.fileExists(atPath: video.path) {
                        await studio.home()
                        let item = try await MediaImport.load(video, into: studio.library.assets)
                        studio.newProject()
                        studio.install([item], into: .primary)
                        studio.toggleDual()
                        studio.install([item], into: .right)
                        studio.player.seek(20)
                        try await capture("video")
                        guard let canvas = studio.canvas, let id = studio.playingID,
                              let start = studio.player.frames[id] else { throw StudioError("视频画布尚未就绪") }
                        let frame = studio.player.frame
                        studio.player.toggle()
                        for _ in 0..<10 {
                            canvas.setZoom(canvas.scale * 1.01, around: canvas.bounds.center, continuous: true)
                            canvas.pan(to: canvas.shift + CGPoint(x: 2, y: 1), dragging: false)
                            guard !canvas.viewportActive else { throw StudioError("播放中的视频被视口快照冻结") }
                            try await Task.sleep(for: .milliseconds(25))
                        }
                        studio.player.stop()
                        guard studio.player.frame > frame, let end = studio.player.frames[id], start !== end else {
                            throw StudioError("缩放平移期间视频未进帧")
                        }
                        print("✓ Video advanced during viewport zoom and pan")
                    }
                    await studio.home()
                    try await capture("light")
                    studio.showSettings()
                    try await capture("storage")
                    @MainActor func storageClick(_ host: NSWindow, x: CGFloat, y: CGFloat) async throws {
                        guard let view = host.contentView else { throw StudioError("未找到存储界面") }
                        let point = view.convert(CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
                        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                                context: nil, eventNumber: 71, clickCount: 1, pressure: 1) else { throw StudioError("存储点击失败") }
                            NSApp.postEvent(event, atStart: false)
                        }
                        try await Task.sleep(for: .milliseconds(370))
                    }
                    guard let settings = window.attachedSheet else { throw StudioError("未显示设置") }
                    try await storageClick(settings, x: 650, y: 91)
                    guard let report = settings.attachedSheet else { throw StudioError("未显示存储明细") }
                    try await capture("storage-details")
                    try await storageClick(report, x: 82, y: 210)
                    try await capture("storage-expanded")
                    try await storageClick(report, x: 549, y: 507)
                    guard settings.attachedSheet == nil else { throw StudioError("未能关闭存储明细") }
                    let originalProjects = try studio.library.list()
                    @MainActor func usage() throws -> StorageReport {
                        try StorageReport.measure(studio.library, bundle: root.appendingPathComponent("mock"),
                                                  support: root, caches: root)
                    }
                    let originalStorage = try usage()
                    try await storageClick(settings, x: 515, y: 389)
                    for _ in 0..<800 where studio.storage.progress != nil { try await Task.sleep(for: .milliseconds(25)) }
                    guard !studio.storage.message.isEmpty, studio.storage.progress == nil,
                          try usage().documents == originalStorage.documents, try usage().saved == originalStorage.saved
                    else { throw StudioError("空间预估应只读且返回结果") }
                    try await capture("storage-estimate")
                    studio.storage.start(studio, scope: .all)
                    for _ in 0..<800 where studio.storage.progress != nil { try await Task.sleep(for: .milliseconds(25)) }
                    let optimized = try usage()
                    guard studio.storage.progress == nil, try studio.library.list() == originalProjects, !optimized.incomplete,
                          optimized.saved > originalStorage.saved,
                          optimized.saved - originalStorage.saved == originalStorage.documents - optimized.documents
                    else { throw StudioError("智能存储未节省空间或改变了项目记录") }
                    try await capture("storage-optimized")
                    print("✓ 只读预估、智能存储与项目列表一致性", studio.storage.message)
                    studio.sheet = nil
                    // AppKit ignores terminate while the window still owns a sheet.
                    for _ in 0..<100 where window.attachedSheet != nil {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    guard window.attachedSheet == nil else { throw StudioError("设置窗口未关闭") }
                    try Data("ok".utf8).write(to: root.appendingPathComponent("result.txt"))
                } catch {
                    try? Data(String(describing: error).utf8).write(to: root.appendingPathComponent("result.txt"))
                    if ProcessInfo.processInfo.environment["MANGA_BUBBLE_BENCH"] == "1"
                        || ProcessInfo.processInfo.environment["MANGA_LOCAL_VOICE"] != nil {
                        print(error)
                        exit(1)
                    }
                    // A failing test must not keep a modal test process alive.
                    studio.warning = nil
                    studio.sheet = nil
                    if let sheet = window.attachedSheet { window.endSheet(sheet) }
                    if window.attachedSheet != nil || studio.busy != nil { exit(1) }
                }
                finishTour()
            }
        }
    }
#endif
