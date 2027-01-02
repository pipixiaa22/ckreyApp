import AppKit
import SQLite3

extension Checks {
    private static func rejected(_ action: () throws -> Void, line: Int = #line) throws {
        do { try action() } catch { return }
        throw StudioError("预期拒绝无效操作，第 \(line) 行")
    }

    // Exercise the actual UNIQUE(name) schema used by builds 1–3, including
    // the project's foreign key that would be cleared by an unsafe table swap.
    static func folderUpgrade(_ root: URL) throws {
        let path = root.appendingPathComponent("upgrade", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let file = path.appendingPathComponent("library.sqlite3")
        var handle: OpaquePointer?
        try check(sqlite3_open(file.path, &handle) == SQLITE_OK)
        let schema = """
            CREATE TABLE folders(id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE);
            CREATE TABLE projects(id TEXT PRIMARY KEY,name TEXT NOT NULL,modified REAL NOT NULL,
                folder INTEGER REFERENCES folders ON DELETE SET NULL);
            CREATE TABLE versions(id INTEGER PRIMARY KEY AUTOINCREMENT,
                project TEXT NOT NULL REFERENCES projects ON DELETE CASCADE,created REAL NOT NULL,
                saved REAL NOT NULL,kind TEXT NOT NULL,document TEXT NOT NULL,thumbnail BLOB NOT NULL);
            INSERT INTO folders VALUES(37,'原文件夹');
            INSERT INTO projects VALUES('legacy','旧项目',1,37);
            INSERT INTO versions VALUES(19,'legacy',1,1,'manual','\(String(decoding: try Artwork().encoded(), as: UTF8.self))',X'0102');
            """
        let created = sqlite3_exec(handle, schema, nil, nil, nil)
        sqlite3_close(handle)
        try check(created == SQLITE_OK)
        let lib = try Library(root: path)
        try check(try lib.list().first?.folder == 37 && lib.history("legacy").first?.id == 19)
        try check(try lib.load("legacy").cover == Artwork() && lib.thumbnail(19) == Data([1, 2]))
        let top = try lib.addFolder("另一个")
        let duplicate = try lib.addFolder("草稿", parent: top)
        let first = try lib.addFolder("草稿", parent: 37)
        let child = try lib.addFolder("第二话", parent: first)
        try rejected { _ = try lib.addFolder("  草稿 ", parent: 37) }
        try rejected { _ = try lib.addFolder("另一个") }
        try rejected { _ = try lib.addFolder("无父节点", parent: 123456) }
        try rejected { try lib.move("legacy", to: 123456) }
        try rejected { try lib.move("不存在", to: top) }
        try lib.renameFolder(first, "草稿")
        try lib.renameFolder(37, "作品")
        let siblings = try lib.addFolder("副本", parent: top)
        try rejected { try lib.renameFolder(siblings, "草稿") }
        let open = try Library(root: path)
        let nested = try open.folders().first { $0.id == child }
        try check(nested?.path == "作品 › 草稿 › 第二话" && nested?.ancestors == [37, first])
        try check(try open.folders().first(where: { $0.id == duplicate })?.path == "另一个 › 草稿")
        try check(try open.list().first?.folder == 37)
        try open.move("legacy", to: nil)
        try check(try open.list().first?.folder == nil)
        try open.move("legacy", to: child)
        try check(try open.list().first?.folder == child && open.history("legacy").count == 1)
        _ = try open.addFolder("草稿")
        try open.removeFolder(37)
        let promoted = try open.folders().first { $0.id == child }
        try check(promoted?.path == "草稿 2 › 第二话" && promoted?.ancestors == [first])
        try check(try open.list().first?.folder == child)
        try open.removeFolder(child)
        try check(try open.list().first?.folder == nil && open.list().first?.version == 19)
        print("✓ Flat library upgrade, nested folders, sibling uniqueness, moving projects and safe removal")
    }

    @MainActor static func settingsFlow(_ root: URL) async throws {
        let domain = "local.mangastudio.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let oldShortcuts = ["crop": KeyChord("g", .command), "rotate": KeyChord("v", [.command, .option])]
        defaults.set(try JSONEncoder().encode(oldShortcuts), forKey: "studio-shortcuts-v1")
        let migrated = Shortcuts(preferences: defaults)
        try check(migrated[.crop] == oldShortcuts["crop"] && migrated[.groupLayers] == nil)
        try check(migrated[.rotate] == oldShortcuts["rotate"] && migrated[.pasteStyle] == nil)
        try check(migrated[.copyStyle] == KeyChord("c", [.command, .option]))
        try check(migrated.wheelAction(for: .option) == .size && migrated.wheelAction(for: .command) == .font)
        try check(migrated.wheelAction(for: []) == nil && migrated.wheelAction(for: [.command, .option]) == nil)
        defaults.removeObject(forKey: "studio-shortcuts-v1")
        var bindings = Shortcuts()
        for action in ShortcutAction.allCases {
            if let initial = action.initial { try check(bindings.action(for: initial) == action) }
        }
        try rejected { try bindings.set(KeyChord("m"), for: .select) }
        try rejected { try bindings.set(KeyChord("s", .command), for: .crop) }
        try rejected { try bindings.set(KeyChord("z", .command), for: .crop) }
        try rejected { try bindings.set(KeyChord(""), for: .select) }
        try check(bindings[.select] == KeyChord("v"))
        try bindings.set(KeyChord("a"), for: .select)
        try bindings.set(KeyChord("h"), for: .move)
        try bindings.set(KeyChord("B"), for: .bubble)
        try bindings.set(KeyChord("k", [.command, .shift]), for: .crop)
        try bindings.set(KeyChord("r", .shift), for: .rotate)
        try bindings.set(nil, for: .markOut)
        bindings.setWheel(.command, for: .size)
        try check(bindings[.font] == .option && bindings[.size] == .command)
        bindings.setWheel(.disabled, for: .font)
        bindings.setWheel(.shiftOption, for: .size)
        try check(bindings.wheelAction(for: .command) == nil && bindings.wheelAction(for: [.shift,.option]) == .size)
        try check(bindings.action(for: KeyChord("v")) == nil && bindings[.bubble]?.menuShortcut == nil)
        try check(bindings[.crop]?.label == "⇧⌘K" && bindings[.crop]?.menuShortcut != nil)

        let fm = FileManager.default
        let source = try Library(root: root.appendingPathComponent("original-library"))
        let folder = try source.addFolder("组")
        let nested = try source.addFolder("草稿", parent: folder)
        let studio = Studio(library: source, preferences: defaults)
        studio.filter = .folder(nested)
        studio.newProject()
        let image = try Raster.make(.init(width: 96, height: 144)) { ctx in
            ctx.fill(.init(x: 0, y: 0, width: 96, height: 144), color: "#35A8EE".ink)
        }
        let asset = try MediaImport.prepare(image, name: "测试.png", store: source.assets)
        studio.install([asset, asset], into: .primary)
        guard await studio.save() else { throw StudioError(studio.warning ?? "测试保存失败") }
        let id = studio.project!.id
        let first = studio.project!.version
        studio.performShortcut(.move)
        try check(studio.tool == .move)
        studio.performShortcut(.select)
        try check(studio.tool == .select)
        studio.performShortcut(.bubble)
        try check(studio.current?.kind == .bubble)
        let pending = studio.publication
        let target = root.appendingPathComponent("新位置", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try rejected { _ = try source.location(for: source.assets.directory) }
        let plan = try source.location(for: target)
        try check(!plan.existing && plan.root.path == target.path)
        studio.showSettings()
        studio.applySettings(bindings, location: plan)
        for _ in 0..<300 where studio.busy != nil { try await Task.sleep(for: .milliseconds(20)) }
        try check(studio.warning == nil && !studio.editing && studio.library.root.path == target.path)
        try check(Shortcuts(preferences: defaults) == bindings)
        let copy = try Library.openPreferred(defaults)
        try check(try copy.load(id) == pending && copy.history(id) == source.history(id))
        try check(try copy.load(id, version: first) == source.load(id, version: first))
        try check(try copy.folders() == source.folders() && copy.list().first?.folder == nested)
        for ref in pending.refs {
            try check(try Data(contentsOf: copy.assets.url(ref)) == Data(contentsOf: source.assets.url(ref)))
        }
        studio.newProject()
        studio.performShortcut(.bubble)
        guard await studio.save() else { throw StudioError(studio.warning ?? "测试保存失败") }
        await studio.home()
        try check(try source.list().count == 1 && copy.list().count == 2)
        let old = try copy.location(for: source.root)
        try check(old.existing)
        let reopened = try copy.preparedLibrary(at: old)
        try check(try reopened.list().count == 1 && copy.list().count == 2)
        let busy = root.appendingPathComponent("occupied", isDirectory: true)
        try fm.createDirectory(at: busy, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: busy.appendingPathComponent("other"))
        try check(try copy.location(for: busy).root.lastPathComponent == "漫格项目库")
        defaults.set(root.appendingPathComponent("offline").path, forKey: Library.locationKey)
        try rejected { _ = try Library.openPreferred(defaults) }
        try check(!fm.fileExists(atPath: root.appendingPathComponent("offline").path))
        print("✓ Shortcut persistence and conflicts, project library copy, history, new writes, offline storage")
    }
}

extension Checks {
    @MainActor static func libraryConcurrency(_ root: URL) async throws {
        let folder = root.appendingPathComponent("connection-pool", isDirectory: true)
        let db = try Library(root: folder)
        let local = try folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal
        if local == true { try check(db.usesWAL, "本地项目库未启用 WAL") }

        var art = Artwork()
        art.layers = [Element(.bubble(Balloon()), at: art.rect.center)]
        let book = Publication(pages: [PublicationPage(art), PublicationPage(art)])
        let source = Project(name: "并发测试")
        let thumbnail = Data([57, 109, 95, 15])
        let version = try db.save(source, publication: book, thumbnail: thumbnail, kind: "manual")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<12 {
                group.addTask {
                    for round in 0..<12 {
                        if index.isMultiple(of: 4) {
                            try db.rename(source.id, "任务 \(index)-\(round)")
                        } else {
                            try check(try db.load(source.id) == book)
                            try check(try db.thumbnail(version) == thumbnail)
                            try check(try db.history(source.id).map(\.id) == [version])
                            try check(try db.catalog().0.first?.pageCount == 2)
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
        try db.checkpoint()
        let wal = folder.appendingPathComponent("library.sqlite3-wal")
        try check((try? wal.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 == 0, "WAL 未截断")
        let archive = root.appendingPathComponent("checkpoint-only", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: folder.appendingPathComponent("library.sqlite3"),
                                        to: archive.appendingPathComponent("library.sqlite3"))
        let reopened = try Library(root: archive)
        try check(try reopened.load(source.id) == book)

        let domain = "manga.session." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = Studio(library: db, preferences: defaults)
        await first.waitForCatalog()
        try check(first.projects.count == 1 && first.interruptedProject == nil)
        first.open(first.projects[0])
        try await settled(first)
        try check(first.editing && first.pageCount == 2)
        first.goToPage(1)
        // Simulate an interrupted process. Removing the ordinary navigation
        // preference proves the recovery marker independently contains page ID.
        defaults.removeObject(forKey: "current-page." + source.id)
        let other = Studio(library: reopened, preferences: defaults)
        await other.waitForCatalog()
        try check(other.interruptedProject == nil, "不同项目库不能共享恢复提示")
        let resumed = Studio(library: db, preferences: defaults)
        await resumed.waitForCatalog()
        await resumed.presentIntroductionIfNeeded()
        try check(resumed.introduction == nil && resumed.interruptedProject?.id == source.id && !resumed.editing && resumed.sheet == nil)
        resumed.resumeInterruptedProject()
        try await settled(resumed)
        try check(resumed.currentPage.id == book.pages[1].id && !resumed.dirty && resumed.warning == nil)
        await resumed.home()
        let afterHome = Studio(library: db, preferences: defaults)
        await afterHome.waitForCatalog()
        try check(afterHome.interruptedProject == nil)
        afterHome.showSettings()
        await afterHome.presentIntroductionIfNeeded()
        try check(afterHome.sheet?.id == "settings" && afterHome.introduction == nil)
        afterHome.sheet = nil
        await afterHome.presentIntroductionIfNeeded()
        try check(afterHome.introduction?.step == .starters)
        afterHome.markIntroductionShown()
        afterHome.introduction = nil
        afterHome.open(afterHome.projects[0])
        try await settled(afterHome)
        let closed = await afterHome.finishShutdown()
        try check(closed)
        let afterQuit = Studio(library: db, preferences: defaults)
        await afterQuit.waitForCatalog()
        await afterQuit.presentIntroductionIfNeeded()
        try check(afterQuit.interruptedProject == nil && afterQuit.introduction == nil)
        afterQuit.perform { try $0.rename(source.id, "后台重命名") }
        try await settled(afterQuit)
        try check(afterQuit.projects.first?.name == "后台重命名")
        let original = afterQuit.projects[0]
        afterQuit.perform { _ = try $0.duplicate(original) }
        try await settled(afterQuit)
        try check(afterQuit.projects.count == 2)
        let copy = afterQuit.projects.first { $0.id != source.id }!
        afterQuit.perform { try $0.delete(copy.id) }
        try await settled(afterQuit)
        try check(afterQuit.projects.count == 1 && afterQuit.warning == nil)
        print("✓ WAL 并发读写、截断后单库备份、后台管理、跨库隔离与异常会话恢复")
    }

    @MainActor static func transactionValidation(_ root: URL) async throws {
        let db = try Library(root: root.appendingPathComponent("async-structure"))
        let model = Studio(library: db)
        var original = Artwork()
        original.pageTitle = "测试"
        let book = Publication(pages: [PublicationPage(original), PublicationPage(original)])
        model.enter(Project(), book, .init())
        let page = model.currentPage.id
        model.duplicatePage(page)
        try check(model.busy != nil && model.publication == book, "校验完成前不得提交")
        model.cancelWork()
        try await Task.sleep(for: .milliseconds(40))
        try check(model.publication == book && !model.canUndo && model.busy == nil)
        model.renamePage(page, to: "过期的重命名")
        model.doc.pageTitle = "后续修改"
        try await settled(model)
        try check(model.currentPage.title == "后续修改" && !model.canUndo && model.warning != nil)
        model.warning = nil
        model.renamePage(page, to: String(repeating: "A", count: Portable.maxManifest + 1))
        try await settled(model)
        try check(model.currentPage.title == "后续修改" && !model.canUndo && model.warning != nil)
        print("✓ JSON 后台校验取消、过期结果与 16 MiB 上限拒绝不改变历史")
    }
}
