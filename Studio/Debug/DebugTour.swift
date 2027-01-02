#if DEBUG
    import AppKit

    // Opt-in integration run using only a fresh disposable library.
    @MainActor enum DebugTour {
        static let updateDomain = "MangaStudio.updates." + UUID().uuidString
        static var active = false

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
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                    window.setContentSize(.init(width: 1240, height: 800))
                    if let step = ProcessInfo.processInfo.environment["MANGA_RECOVERY_PHASE"] {
                        try await checkRecovery(step, studio, capture: capture)
                        finishTour()
                        return
                    }
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_UPDATES_CHECK"] == "1" {
                        defer { UserDefaults.standard.removePersistentDomain(forName: updateDomain) }
                        studio.showSettings(.updates)
                        try await capture("updates")
                        await studio.updates.check(manual: true)?.value
                        try await capture("updates-result")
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
