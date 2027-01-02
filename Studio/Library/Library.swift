import Foundation
import SQLite3
import ImageIO
#if DEBUG
    import os
#endif

struct Project: Identifiable, Equatable {
    var id = UUID().uuidString
    var name = "未命名项目"
    var folder: Int64?
    var modified = Date()
    var version: Int64 = 0
    var pageCount = 1
}
struct Folder: Identifiable, Equatable {
    let id: Int64
    let name: String
    let parent: Int64?
    var ancestors: [Int64] = []
    var path = ""
    var hasChildren = false

    // Compute paths and indentation once per library refresh. Sidebar and
    // "Move to" use the same ordering, including folders with identical names.
    static func outline(_ folders: [Folder]) throws -> [Folder] {
        let groups = Dictionary(grouping: folders, by: \.parent)
        var stack = Array((groups[nil] ?? []).reversed())
        var result = [Folder]()
        while var folder = stack.popLast() {
            let children = groups[folder.id] ?? []
            folder.hasChildren = !children.isEmpty
            folder.path += folder.name
            result.append(folder)
            for var child in children.reversed() {
                child.ancestors = folder.ancestors + [folder.id]
                child.path = folder.path + " › "
                stack.append(child)
            }
        }
        guard result.count == folders.count else { throw StudioError("项目库中的文件夹层级无效。") }
        return result
    }
}
struct Revision: Identifiable, Equatable {
    var id: Int64
    var saved: Date
    var kind: String
    var pageCount = 1
    var title: String {
        ["manual": "手动保存", "auto": "自动保存", "restore": "恢复版本", "copy": "副本", "import": "导入工程"][kind] ?? kind
    }
}

private enum SQL {
    case string(String)
    case int(Int64)
    case double(Double)
    case data(Data)
    case null
    static func number(_ x: Int64?) -> Self { x.map { .int($0) } ?? .null }
}
private struct Row {
    let s: OpaquePointer
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
    func optionalInt(_ i: Int32) -> Int64? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : int(i) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
    func string(_ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
    func data(_ i: Int32) -> Data {
        guard let p = sqlite3_column_blob(s, i) else { return Data() }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(s, i)))
    }
}
private final class Database {
    let handle: OpaquePointer
    init(_ path: URL, readOnly: Bool = false) throws {
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(path.path, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw StudioError("无法打开项目库 \(path.path)")
        }
        handle = db
        #if DEBUG
            Library.opens.withLock { $0 += 1 }
        #endif
        sqlite3_busy_timeout(db, 5000)
        try exec("PRAGMA foreign_keys=ON")
    }
    deinit { sqlite3_close(handle) }
    var last: Int64 { sqlite3_last_insert_rowid(handle) }
    var error: StudioError { StudioError("项目库错误 · " + String(cString: sqlite3_errmsg(handle))) }
    func exec(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }
    func rows<T>(_ sql: String, _ args: [SQL] = [], _ read: (Row) throws -> T) throws -> [T] {
        var ptr: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &ptr, nil) == SQLITE_OK, let ptr else { throw error }
        defer { sqlite3_finalize(ptr) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, arg) in args.enumerated() {
            let i = Int32(offset + 1)
            let status: Int32
            switch arg {
            case .string(let s): status = sqlite3_bind_text(ptr, i, s, -1, copy)
            case .int(let n): status = sqlite3_bind_int64(ptr, i, n)
            case .double(let d): status = sqlite3_bind_double(ptr, i, d)
            case .data(let d):
                status = d.withUnsafeBytes { sqlite3_bind_blob(ptr, i, $0.baseAddress, Int32($0.count), copy) }
            case .null: status = sqlite3_bind_null(ptr, i)
            }
            guard status == SQLITE_OK else { throw error }
        }
        var result = [T]()
        while true {
            switch sqlite3_step(ptr) {
            case SQLITE_ROW: result.append(try read(Row(s: ptr)))
            case SQLITE_DONE: return result
            default: throw error
            }
        }
    }
    func run(_ sql: String, _ args: [SQL] = []) throws { _ = try rows(sql, args) { _ in () } }
    func transaction<T>(_ f: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let value = try f()
            try exec("COMMIT")
            return value
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }
}

// A borrower owns its connection until every row has been copied and the
// statement has been finalized. Opening an extra reader never holds the pool lock.
private final class LibraryReaders {
    private let file: URL
    private let condition = NSCondition()
    private var idle = [Database]()
    private var total = 0
    private let limit = 3

    init(_ file: URL) { self.file = file }

    private func borrow() throws -> Database {
        condition.lock()
        while idle.isEmpty && total == limit { condition.wait() }
        if let db = idle.popLast() {
            condition.unlock()
            return db
        }
        total += 1
        condition.unlock()
        do { return try Database(file, readOnly: true) }
        catch {
            condition.withLock {
                total -= 1
                condition.signal()
            }
            throw error
        }
    }
    func read<T>(_ body: (Database) throws -> T) throws -> T {
        let db = try borrow()
        defer {
            condition.withLock {
                idle.append(db)
                condition.signal()
            }
        }
        return try body(db)
    }
    func rows<T>(_ sql: String, _ args: [SQL] = [], _ body: (Row) throws -> T) throws -> [T] {
        try read { try $0.rows(sql, args, body) }
    }
}

// Writers (including backup, checkpoint and garbage collection) share one
// lock. The old Qt store is never passed through the writable initializer.
final class Library: @unchecked Sendable {
    #if DEBUG
        fileprivate static let opens = OSAllocatedUnfairLock(initialState: 0)
        static var openCount: Int { opens.withLock { $0 } }
    #endif
    let root: URL
    let assets: AssetStore
    private let file: URL
    private let writers = NSLock()
    private let writer: Database
    private let readers: LibraryReaders
    let usesWAL: Bool
    static var standardRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MangaStudio/Projects", isDirectory: true)
    }
    static var legacyRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Long Weekend Labs/Speech Bubble Editor/Projects", isDirectory: true)
    }
    init(root: URL = Library.standardRoot) throws {
        self.root = root
        file = root.appendingPathComponent("library.sqlite3")
        assets = try AssetStore(root.appendingPathComponent("assets", isDirectory: true))
        let db = try Database(file)
        writer = db
        readers = LibraryReaders(file)
        let local = (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
        if local {
            usesWAL = try db.rows("PRAGMA journal_mode=WAL") { $0.string(0) }.first == "wal"
            if usesWAL { try db.exec("PRAGMA synchronous=NORMAL") }
        } else {
            // A removable library may have been copied from a local volume.
            // Do not rely on shared-memory locking on a network file system.
            let mode = try db.rows("PRAGMA journal_mode") { $0.string(0) }.first
            if mode == "wal" { try db.exec("PRAGMA journal_mode=DELETE") }
            usesWAL = false
        }
        try db.exec(
            """
            CREATE TABLE IF NOT EXISTS folders(id INTEGER PRIMARY KEY,name TEXT NOT NULL,
                parent INTEGER REFERENCES folders(id) ON DELETE RESTRICT);
            CREATE TABLE IF NOT EXISTS projects(id TEXT PRIMARY KEY,name TEXT NOT NULL,modified REAL NOT NULL,
                folder INTEGER REFERENCES folders ON DELETE SET NULL);
            CREATE TABLE IF NOT EXISTS versions(id INTEGER PRIMARY KEY AUTOINCREMENT,
                project TEXT NOT NULL REFERENCES projects ON DELETE CASCADE,created REAL NOT NULL,
                saved REAL NOT NULL,kind TEXT NOT NULL,document TEXT NOT NULL,thumbnail BLOB NOT NULL);
            CREATE INDEX IF NOT EXISTS project_history ON versions(project,id);
            CREATE TABLE IF NOT EXISTS files(version INTEGER REFERENCES versions ON DELETE CASCADE,
                name TEXT NOT NULL,PRIMARY KEY(version,name));
            CREATE INDEX IF NOT EXISTS file_usage ON files(name);
            CREATE TABLE IF NOT EXISTS retired(name TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS shared_previews(
                version INTEGER PRIMARY KEY REFERENCES versions(id) ON DELETE CASCADE,
                source INTEGER NOT NULL REFERENCES versions(id), bytes INTEGER NOT NULL);
            CREATE INDEX IF NOT EXISTS preview_source ON shared_previews(source);
            CREATE TRIGGER IF NOT EXISTS keep_preview_on_delete BEFORE DELETE ON versions BEGIN
                UPDATE versions SET thumbnail=OLD.thumbnail WHERE id IN
                    (SELECT version FROM shared_previews WHERE source=OLD.id);
                DELETE FROM shared_previews WHERE source=OLD.id OR version=OLD.id;
            END;
            CREATE TRIGGER IF NOT EXISTS keep_preview_on_update BEFORE UPDATE OF thumbnail ON versions BEGIN
                UPDATE versions SET thumbnail=OLD.thumbnail WHERE id IN
                    (SELECT version FROM shared_previews WHERE source=OLD.id);
                DELETE FROM shared_previews WHERE source=OLD.id OR version=OLD.id;
            END;
            CREATE TRIGGER IF NOT EXISTS track_retired AFTER DELETE ON files BEGIN
                INSERT OR IGNORE INTO retired(name) VALUES(OLD.name);
            END;
            CREATE TABLE IF NOT EXISTS migrated(source TEXT NOT NULL,project TEXT NOT NULL REFERENCES projects ON DELETE CASCADE,
                PRIMARY KEY(source));
            """)
        try prepareFolders(db)
    }

    // Earlier libraries used a table-wide UNIQUE(name). Rebuild that table
    // without letting SQLite's ON DELETE SET NULL unfile existing projects.
    private func prepareFolders(_ db: Database) throws {
        try db.exec("PRAGMA foreign_keys=OFF")
        defer { try? db.exec("PRAGMA foreign_keys=ON") }
        try db.transaction {
            let columns = try db.rows("PRAGMA table_info(folders)") { $0.string(1) }
            if !columns.contains("parent") {
                try db.exec("""
                    CREATE TABLE folders_new(id INTEGER PRIMARY KEY,name TEXT NOT NULL,
                        parent INTEGER REFERENCES folders(id) ON DELETE RESTRICT);
                    INSERT INTO folders_new(id,name) SELECT id,name FROM folders;
                    DROP TABLE folders;
                    ALTER TABLE folders_new RENAME TO folders;
                    """)
                let broken = try db.rows("PRAGMA foreign_key_check(projects)") { $0.string(0) }
                guard broken.isEmpty else { throw StudioError("文件夹升级失败，原项目归属已保留。") }
            }
            try db.exec("""
                CREATE UNIQUE INDEX IF NOT EXISTS root_folder_name ON folders(name) WHERE parent IS NULL;
                CREATE UNIQUE INDEX IF NOT EXISTS child_folder_name ON folders(parent,name) WHERE parent IS NOT NULL;
                """)
        }
    }
    private func write<T>(_ body: (Database) throws -> T) throws -> T {
        try writers.withLock { try writer.transaction { try body(writer) } }
    }

    func checkpoint() throws {
        guard usesWAL else { return }
        try writers.withLock {
            guard sqlite3_wal_checkpoint_v2(writer.handle, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK
            else { throw writer.error }
        }
    }
    private func checked(_ s: String) throws -> String {
        let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.utf8.contains(0) else { throw StudioError("请输入有效的名称") }
        return text
    }
    private func projects(_ db: Database) throws -> [Project] {
        try db.rows(
            """
            SELECT p.id,p.name,p.folder,p.modified,v.id,
                CASE WHEN json_valid(v.document) THEN COALESCE(json_array_length(v.document,'$.pages'),1) ELSE 1 END
            FROM projects p JOIN versions v ON v.id=(SELECT max(id) FROM versions WHERE project=p.id)
            ORDER BY p.modified DESC,v.id DESC
            """
        ) {
            Project(
                id: $0.string(0), name: $0.string(1), folder: $0.optionalInt(2),
                modified: Date(timeIntervalSince1970: $0.double(3)), version: $0.int(4), pageCount: Int($0.int(5)))
        }
    }
    func list() throws -> [Project] { try readers.read(projects) }
    func folders() throws -> [Folder] { try readers.read(folders) }

    // Keep folder counts and project membership from the same read snapshot.
    func catalog() throws -> ([Project], [Folder]) {
        try readers.read { db in
            try db.exec("BEGIN")
            defer { try? db.exec("ROLLBACK") }
            return try (projects(db), folders(db))
        }
    }

    // Keep the read transaction short. Inspect files only after releasing it.
    func storageIndex() throws -> StorageIndex {
        try readers.read { db in
            try db.exec("BEGIN")
            defer { try? db.exec("ROLLBACK") }
            let paths = Dictionary(uniqueKeysWithValues: try folders(db).map { ($0.id, $0.path) })
            let projects = try db.rows("""
                SELECT p.id,p.name,p.folder,COUNT(v.id),
                    SUM(length(CAST(v.document AS BLOB)) + length(v.thumbnail)),
                    MAX(v.id), p.modified, COALESCE(SUM(s.bytes),0)
                FROM projects p JOIN versions v ON v.project=p.id
                LEFT JOIN shared_previews s ON v.id=s.version GROUP BY p.id ORDER BY p.id
                """) { row in
                StorageProject(id: row.string(0), name: row.string(1), folder: row.optionalInt(2).flatMap { paths[$0] },
                               versions: Int(row.int(3)), records: row.int(4), version: row.int(5),
                               modified: row.double(6), saved: row.int(7))
            }
            try Task.checkCancellation()
            let refs = try db.rows("""
                SELECT DISTINCT f.name,v.project FROM files f JOIN versions v ON f.version=v.id
                ORDER BY f.name,v.project
                """) { ($0.string(0), $0.string(1)) }
            let current = try db.rows("""
                SELECT DISTINCT name FROM files WHERE version IN (SELECT MAX(id) FROM versions GROUP BY project)
                """) { $0.string(0) }
            return StorageIndex(projects: projects, references: refs, current: Set(current))
        }
    }

    private func folders(_ db: Database) throws -> [Folder] {
        let rows = try db.rows("SELECT id,name,parent FROM folders ORDER BY name") {
            Folder(id: $0.int(0), name: $0.string(1), parent: $0.optionalInt(2))
        }
        return try Folder.outline(rows)
    }
    private func folderExists(_ db: Database, _ name: String, in parent: Int64?, except: Int64? = nil) throws -> Bool {
        try !db.rows(
            "SELECT 1 FROM folders WHERE parent IS ? AND name=? AND id IS NOT ? LIMIT 1",
            [.number(parent), .string(name), .number(except)]
        ) { $0.int(0) }.isEmpty
    }
    private func parent(of id: Int64, in db: Database) throws -> Int64? {
        let result = try db.rows("SELECT parent FROM folders WHERE id=?", [.int(id)]) { $0.optionalInt(0) }
        guard let value = result.first else { throw StudioError("文件夹已不存在。") }
        return value
    }
    func addFolder(_ name: String, parent: Int64? = nil) throws -> Int64 {
        try write { db in
            if let parent { _ = try self.parent(of: parent, in: db) }
            let name = try checked(name)
            guard try !folderExists(db, name, in: parent) else { throw StudioError("此位置已有同名文件夹。") }
            try db.run("INSERT INTO folders(name,parent) VALUES(?,?)", [.string(name), .number(parent)])
            return db.last
        }
    }
    func renameFolder(_ id: Int64, _ name: String) throws {
        try write { db in
            let name = try checked(name)
            let parent = try parent(of: id, in: db)
            guard try !folderExists(db, name, in: parent, except: id) else { throw StudioError("此位置已有同名文件夹。") }
            try db.run("UPDATE folders SET name=? WHERE id=?", [.string(name), .int(id)])
        }
    }
    func removeFolder(_ id: Int64) throws {
        try write { db in
            let parent = try parent(of: id, in: db)
            let children = try db.rows("SELECT id,name FROM folders WHERE parent=? ORDER BY id", [.int(id)]) {
                ($0.int(0), $0.string(1))
            }
            // Only remove the chosen folder. Preserve the entire child hierarchy.
            for (child, original) in children {
                var name = original, suffix = 2
                while try folderExists(db, name, in: parent) {
                    name = original + " \(suffix)"
                    suffix += 1
                }
                try db.run("UPDATE folders SET parent=?,name=? WHERE id=?", [.number(parent), .string(name), .int(child)])
            }
            try db.run("DELETE FROM folders WHERE id=?", [.int(id)])
        }
    }
    func move(_ id: String, to folder: Int64?) throws {
        try write { db in
            if let folder { _ = try parent(of: folder, in: db) }
            try db.run("UPDATE projects SET folder=? WHERE id=?", [.number(folder), .string(id)])
            guard sqlite3_changes(db.handle) == 1 else { throw StudioError("项目已不存在。") }
        }
    }
    func rename(_ id: String, _ name: String) throws {
        try write { try $0.run("UPDATE projects SET name=? WHERE id=?", [.string(try checked(name)), .string(id)]) }
    }
    func delete(_ id: String) throws {
        try write { try $0.run("DELETE FROM projects WHERE id=?", [.string(id)]) }
        try collect()
    }
    func collect() throws {
        try write { db in
            let candidates = Set(try db.rows("SELECT name FROM retired") { $0.string(0) })
                .union(assets.takeNewFiles())
            for name in candidates {
                let ref = AssetRef(name)
                guard ref.valid else { continue }
                let used = try db.rows("SELECT 1 FROM files WHERE name=? LIMIT 1", [.string(name)]) { $0.int(0) }
                if used.isEmpty {
                    let path = assets.directory.appendingPathComponent(name)
                    let paths = ref.isImage ? [path, path.appendingPathExtension(CompactPNG.suffix)] : [path]
                    for file in paths where FileManager.default.fileExists(atPath: file.path) {
                        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                        try FileManager.default.removeItem(at: file)
                    }
                    if ref.isMovie {
                        try? FileManager.default.removeItem(
                            at: root.appendingPathComponent("Transcodes").appendingPathComponent(name + ".mp4"))
                    }
                }
            }
            try db.exec("DELETE FROM retired")
        }
    }
    func history(_ id: String) throws -> [Revision] {
        try readers.rows(
            "SELECT id,saved,kind,CASE WHEN json_valid(document) THEN COALESCE(json_array_length(document,'$.pages'),1) ELSE 1 END FROM versions WHERE project=? ORDER BY id DESC",
            [.string(id)]
        ) {
            Revision(
                id: $0.int(0), saved: Date(timeIntervalSince1970: $0.double(1)), kind: $0.string(2),
                pageCount: Int($0.int(3)))
        }
    }
    func previousCover(_ project: Project) throws -> Data? {
        try readers.rows(
            Self.coverSQL + " WHERE v.project=? AND (?=0 OR v.id=?) ORDER BY v.id DESC LIMIT 1",
            [.string(project.id), .int(project.version), .int(project.version)]
        ) { $0.data(0) }.first
    }

    // Re-entering a visible row should not decode its cover again. A new
    // autosave can replace an existing version with a different modification time.
    private let thumbnails: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 160
        return cache
    }()
    private func thumbnailKey(_ version: Int64, _ date: Date) -> NSString {
        "\(version)-\(date.timeIntervalSinceReferenceDate.bitPattern)" as NSString
    }
    func cachedThumbnail(_ version: Int64, modified: Date) -> CGImage? {
        thumbnails.object(forKey: thumbnailKey(version, modified))
    }
    func decodedThumbnail(_ version: Int64, modified: Date) -> CGImage? {
        if let image = cachedThumbnail(version, modified: modified) { return image }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 768]
        guard !Task.isCancelled, let data = try? thumbnail(version),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !Task.isCancelled else { return nil }
        thumbnails.setObject(image, forKey: thumbnailKey(version, modified), cost: image.bytesPerRow * image.height)
        return image
    }
    private static let coverSQL = """
        SELECT COALESCE(original.thumbnail,v.thumbnail) FROM versions v
        LEFT JOIN shared_previews s ON s.version=v.id LEFT JOIN versions original ON original.id=s.source
        """
    func thumbnail(_ version: Int64) throws -> Data {
        try readers.rows(Self.coverSQL + " WHERE v.id=?", [.int(version)]) { $0.data(0) }.first ?? Data()
    }
    func load(_ id: String, version: Int64? = nil) throws -> Publication {
        let data = try readers.rows(
            "SELECT document FROM versions WHERE project=? AND (? IS NULL OR id=?) ORDER BY id DESC LIMIT 1",
            [.string(id), .number(version), .number(version)]
        ) { $0.data(0) }.first
        guard let data else { throw StudioError("项目版本不存在") }
        return try Publication.decode(data)
    }
    func duplicate(_ p: Project, name: String? = nil) throws -> Project {
        var copy = Project(name: name ?? (p.name + " 副本"), folder: p.folder, pageCount: p.pageCount)
        copy.version = try save(
            copy, publication: load(p.id, version: p.version), thumbnail: thumbnail(p.version), kind: "copy")
        return copy
    }
    @discardableResult
    func save(
        _ p: Project, publication: Publication, thumbnail: Data, kind: String, previousAuto: Int64? = nil,
        now: Date = Date(), unchangedRefs: Set<AssetRef> = []
    ) throws -> Int64 {
        let json = String(decoding: try publication.encoded(), as: UTF8.self)
        let time = now.timeIntervalSince1970
        let refs = publication.refs
        return try write { db in
            for ref in refs where kind != "auto" || !unchangedRefs.contains(ref) {
                guard try assets.url(ref).checkResourceIsReachable() else { throw StudioError("工程素材缺失，请检查存储位置") }
            }
            let key = SQL.string(p.id)
            try db.run(
                """
                INSERT INTO projects(id,name,folder,modified) VALUES(?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET name=excluded.name,modified=excluded.modified
                """, [key, .string(try checked(p.name)), .number(p.folder), .double(time)])
            let last = try db.rows(
                "SELECT id,created,kind,document,json_extract(document, '$.format') FROM versions WHERE project=? ORDER BY id DESC LIMIT 1",
                [key]
            ) {
                ($0.int(0), $0.double(1), $0.string(2), $0.string(3), $0.int(4))
            }.first
            if let last, kind != "restore", last.3 == json {
                if kind == "manual" {
                    try db.run("UPDATE versions SET kind='manual',saved=? WHERE id=?", [.double(time), .int(last.0)])
                }
                return last.0
            }
            let id: Int64
            if let last, kind == "auto", last.2 == "auto", previousAuto == last.0, time - last.1 < 180,
                last.4 == Int64(publication.wireFormat)
            {
                id = last.0
                try db.run("DELETE FROM files WHERE version=?", [.int(id)])
                try db.run(
                    "UPDATE versions SET saved=?,document=?,thumbnail=? WHERE id=?",
                    [.double(time), .string(json), .data(thumbnail), .int(id)])
            } else {
                try db.run(
                    "INSERT INTO versions(project,created,saved,kind,document,thumbnail) VALUES(?,?,?,?,?,?)",
                    [key, .double(time), .double(time), .string(kind), .string(json), .data(thumbnail)])
                id = db.last
                try db.run(
                    "DELETE FROM versions WHERE id IN (SELECT id FROM versions WHERE project=? ORDER BY id DESC LIMIT -1 OFFSET 31)",
                    [key])
            }
            for ref in refs { try db.run("INSERT INTO files VALUES(?,?)", [.int(id), .string(ref.asset)]) }
            return id
        }
    }

    // Only tally unimported identifiers for the opt-in migration banner.
    func legacyCount() throws -> Int {
        let source = Self.legacyRoot.appendingPathComponent("library.sqlite3")
        guard FileManager.default.fileExists(atPath: source.path) else { return 0 }
        let db = try Database(source, readOnly: true)
        let imported = Set(try readers.rows("SELECT source FROM migrated") { $0.string(0) })
        return try db.rows("SELECT id FROM projects WHERE EXISTS (SELECT 1 FROM versions WHERE project=projects.id)") {
            $0.string(0)
        }
        .filter { !imported.contains($0) }.count
    }

    // Explicit import only. The old SQLite file is opened read-only and every
    // project is validated and committed with its folders and revisions.
    func migrate(_ directory: URL) throws -> Int {
        guard directory.standardizedFileURL.path != root.standardizedFileURL.path else {
            throw StudioError("请选择旧版 Projects 目录")
        }
        let old = try Database(directory.appendingPathComponent("library.sqlite3"), readOnly: true)
        try old.exec("BEGIN")
        defer { try? old.exec("ROLLBACK") }
        let items = try projects(old)
        let folders = try old.rows("SELECT id,name FROM folders") { ($0.int(0), $0.string(1)) }
        let imported = Set(try readers.rows("SELECT source FROM migrated") { $0.string(0) })
        var total = 0
        for p in items where !imported.contains(p.id) {
            let versions = try old.rows(
                "SELECT created,saved,kind,document,thumbnail FROM versions WHERE project=? ORDER BY id",
                [.string(p.id)]
            ) {
                ($0.double(0), $0.double(1), $0.string(2), try Publication.decode($0.data(3)), $0.data(4))
            }
            for ref in Set(versions.flatMap { $0.3.refs }) {
                try Task.checkCancellation()
                let source = directory.appendingPathComponent("assets").appendingPathComponent(ref.asset)
                _ = try assets.put(source, expected: ref)
            }
            try write { db in
                let id = UUID().uuidString
                var folder: Int64?
                if let name = folders.first(where: { $0.0 == p.folder })?.1 {
                    try db.run("INSERT OR IGNORE INTO folders(name) VALUES(?)", [.string(name)])
                    folder = try db.rows("SELECT id FROM folders WHERE parent IS NULL AND name=?", [.string(name)]) {
                        $0.int(0)
                    }.first
                }
                try db.run(
                    "INSERT INTO projects(id,name,modified,folder) VALUES(?,?,?,?)",
                    [.string(id), .string(p.name), .double(p.modified.timeIntervalSince1970), .number(folder)])
                for (made, saved, kind, doc, thumb) in versions.suffix(31) {
                    try db.run(
                        "INSERT INTO versions(project,created,saved,kind,document,thumbnail) VALUES(?,?,?,?,?,?)",
                        [
                            .string(id), .double(made), .double(saved), .string(kind),
                            .string(String(decoding: try doc.encoded(), as: UTF8.self)), .data(thumb),
                        ])
                    let version = db.last
                    for ref in doc.refs {
                        try db.run("INSERT INTO files VALUES(?,?)", [.int(version), .string(ref.asset)])
                    }
                }
                try db.run("INSERT INTO migrated VALUES(?,?)", [.string(p.id), .string(id)])
            }
            total += 1
        }
        return total
    }
}

// MARK: Library location

extension Library {
    static let locationKey = "studio-library-directory"

    struct Location: Equatable, Sendable {
        let root: URL
        let existing: Bool
    }

    static func openPreferred(_ defaults: UserDefaults = .standard) throws -> Library {
        guard let path = defaults.string(forKey: locationKey) else { return try Library() }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        // A disconnected volume must not silently turn into a new empty library.
        try verifyLibrary(at: root)
        return try Library(root: root)
    }

    private static func verifyLibrary(at root: URL) throws {
        let fm = FileManager.default
        let file = root.appendingPathComponent("library.sqlite3")
        guard fm.fileExists(atPath: file.path), fm.fileExists(atPath: root.appendingPathComponent("assets").path)
        else { throw StudioError("找不到项目库，请检查文件夹或外接磁盘是否可用。") }
        let tables = try Database(file, readOnly: true).rows("SELECT name FROM sqlite_master WHERE type='table'") {
            $0.string(0)
        }
        guard Set(["folders", "projects", "versions", "files", "migrated"]).isSubset(of: Set(tables)) else {
            throw StudioError("这个文件夹不包含可用的漫格项目库。旧版项目请使用「导入旧版项目库」。")
        }
    }

    func location(for selected: URL) throws -> Location {
        let fm = FileManager.default
        let current = root.standardizedFileURL.resolvingSymlinksInPath()
        var target = selected.standardizedFileURL.resolvingSymlinksInPath()
        guard target.isFileURL else { throw StudioError("请选择本机文件夹。") }
        func occupied(_ url: URL) throws -> Bool {
            guard fm.fileExists(atPath: url.path) else { return false }
            return try fm.contentsOfDirectory(atPath: url.path).contains { $0 != ".DS_Store" }
        }
        func databaseExists(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.appendingPathComponent("library.sqlite3").path)
        }
        // Never put the database and its internal files loose in a populated folder.
        if !databaseExists(target), try occupied(target) {
            target = target.appendingPathComponent("漫格项目库", isDirectory: true).resolvingSymlinksInPath()
        }
        let legacy = Self.legacyRoot.standardizedFileURL.resolvingSymlinksInPath()
        guard !target.pathComponents.starts(with: legacy.pathComponents),
            target == current || !target.pathComponents.starts(with: current.pathComponents) else {
            throw StudioError("请选择当前项目库和旧版项目库以外的文件夹。")
        }
        if databaseExists(target) {
            try Self.verifyLibrary(at: target)
            return Location(root: target, existing: true)
        }
        guard try !occupied(target) else { throw StudioError("目标文件夹已有其他内容，请新建一个空文件夹。") }
        return Location(root: target, existing: false)
    }

    // Snapshot the database (including WAL pages) and copy only assets referenced
    // by its versions. Publish the database last. The source remains untouched.
    func preparedLibrary(at location: Location) throws -> Library {
        let destination = location.root
        guard try self.location(for: destination) == location else {
            throw StudioError("目标位置已发生变化，请重新选择文件夹。")
        }
        try checkpoint()
        if location.existing { return try Library(root: destination) }
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let stage = destination.appendingPathComponent(".manga-copy-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let dbFile = stage.appendingPathComponent("library.sqlite3")
        let store = try AssetStore(stage.appendingPathComponent("assets", isDirectory: true))

        writers.lock()
        defer { writers.unlock() }
        let names = try snapshotDatabase(to: dbFile)
        for name in names {
            try Task.checkCancellation()
            let ref = AssetRef(name)
            let original = try assets.url(ref)
            if original.pathExtension == CompactPNG.suffix {
                let target = store.directory.appendingPathComponent(original.lastPathComponent)
                try fm.copyItem(at: original, to: target)
                _ = try CompactPNG.read(target).png(portable: false)
            } else {
                _ = try store.put(original, expected: ref)
            }
        }
        try Task.checkCancellation()
        let targetAssets = destination.appendingPathComponent("assets", isDirectory: true)
        try fm.moveItem(at: store.directory, to: targetAssets)
        do {
            try fm.moveItem(at: dbFile, to: destination.appendingPathComponent("library.sqlite3"))
        } catch {
            try? fm.moveItem(at: targetAssets, to: store.directory)
            throw error
        }
        return try Library(root: destination)
    }

    private func snapshotDatabase(to url: URL) throws -> [String] {
        // The caller owns the writer lock across this snapshot and asset copy.
        let copy = try Database(url)
        guard let backup = sqlite3_backup_init(copy.handle, "main", writer.handle, "main") else { throw copy.error }
        let result = sqlite3_backup_step(backup, -1)
        let finished = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE, finished == SQLITE_OK else { throw copy.error }
        // The destination is published by moving the main file alone.
        try copy.exec("PRAGMA journal_mode=DELETE")
        let checks = try copy.rows("PRAGMA quick_check") { $0.string(0) }
        guard checks == ["ok"] else { throw StudioError("项目库副本未通过完整性校验。") }
        return try copy.rows("SELECT DISTINCT name FROM files") { $0.string(0) }
    }

    func rememberLocation(in preferences: UserDefaults) {
        if root.standardizedFileURL.resolvingSymlinksInPath() == Self.standardRoot.resolvingSymlinksInPath() {
            preferences.removeObject(forKey: Self.locationKey)
        } else {
            preferences.set(root.path, forKey: Self.locationKey)
        }
    }
}

// MARK: Smart storage transactions

extension Library {
    /// Expensive encoding and verification happen before acquiring the writer.
    /// Recheck every owner (including historical references) at publication.
    func commitStorageChange(_ name: String, owners: [String: Double], change: () throws -> Void) throws {
        try write { db in
            let live = try db.rows("""
                SELECT DISTINCT p.id,p.modified FROM files f JOIN versions v ON v.id=f.version
                JOIN projects p ON p.id=v.project WHERE f.name=?
                """, [.string(name)]) { ($0.string(0), $0.double(1)) }
            guard !live.isEmpty, Dictionary(uniqueKeysWithValues: live) == owners else { throw CancellationError() }
            try Task.checkCancellation()
            try change()
        }
    }

    /// Keep the newest copy inline. Before a source is replaced by auto-save
    /// or pruned, the triggers restore its dependants within that transaction.
    func sharePreviews(_ project: StorageProject, previewOnly: Bool) throws -> Int64 {
        func scan(_ db: Database) throws -> Int64 {
            let stamps = try db.rows("SELECT modified FROM projects WHERE id=?", [.string(project.id)]) { $0.double(0) }
            guard stamps.first == project.modified else { throw CancellationError() }
            let versions = try db.rows("""
                SELECT v.id,COALESCE(original.thumbnail,v.thumbnail),s.source FROM versions v
                LEFT JOIN shared_previews s ON s.version=v.id LEFT JOIN versions original ON original.id=s.source
                WHERE v.project=? ORDER BY v.id DESC
                """, [.string(project.id)]) { ($0.int(0), $0.data(1), $0.optionalInt(2)) }
            var copies = [Data: Int64]()
            var saved: Int64 = 0
            for (version, image, oldSource) in versions where !image.isEmpty {
                try Task.checkCancellation()
                guard let source = copies[image] else { copies[image] = version; continue }
                guard source != oldSource else { continue }
                if oldSource == nil { saved += Int64(image.count) }
                if !previewOnly {
                    try db.run("UPDATE versions SET thumbnail=X'' WHERE id=?", [.int(version)])
                    try db.run("INSERT INTO shared_previews(version,source,bytes) VALUES(?,?,?)",
                               [.int(version), .int(source), .int(Int64(image.count))])
                }
            }
            return saved
        }
        return try previewOnly ? readers.read(scan) : write(scan)
    }

    func compactPreviewPages() throws {
        try writers.withLock {
            try Task.checkCancellation()
            guard let free = try writer.rows("PRAGMA freelist_count", [], { $0.int(0) }).first, free > 0 else { return }
            let capacity = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
            let allocated = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            // VACUUM needs a complete temporary database. On a full disk the
            // freed SQLite pages can be reused by future saves instead.
            guard capacity > allocated * 3 + 64 * 1024 * 1024 else { return }
            try writer.exec("VACUUM")
        }
        try checkpoint()
    }
}
