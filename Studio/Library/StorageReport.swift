import Foundation

struct StorageProject: Identifiable, Sendable {
    let id: String
    let name: String
    let folder: String?
    let versions: Int
    let records: Int64
    let version: Int64
    let modified: Double
    var saved: Int64
    var compactImages = 0
    var owned: Int64 = 0
    var shared: Int64 = 0
    var translation: Int64 = 0
    var missing = 0
    var total: Int64 { records + owned + shared + translation }
}

struct StorageIndex {
    var projects: [StorageProject]
    let references: [(String, String)]
    let current: Set<String>
}

/// Logical file lengths, not APFS allocation. Only count known locations:
/// a user can keep other documents and exported files next to a library.
struct StorageReport: Sendable {
    let projects: [StorageProject]
    let app: Int64
    let documents: Int64
    let databaseOther: Int64
    let unassigned: Int64
    let extras: Int64
    let incomplete: Bool
    var other: Int64 { databaseOther + unassigned + extras }
    var saved: Int64 { projects.reduce(0) { $0 + $1.saved } }
    var total: Int64 { app + documents + other }

    static func measure(_ library: Library, bundle: URL = Bundle.main.bundleURL,
                        support: URL = .applicationSupportDirectory, caches: URL = .cachesDirectory) throws -> Self {
        let index = try library.storageIndex()
        var projects = index.projects
        let byID = Dictionary(uniqueKeysWithValues: projects.indices.map { (projects[$0].id, $0) })
        let fm = FileManager.default
        var incomplete = false
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey]
        func bytes(_ url: URL) -> Int64 {
            do {
                let info = try url.resourceValues(forKeys: keys)
                guard info.isRegularFile == true, info.isSymbolicLink != true else { return 0 }
                return Int64(info.fileSize ?? 0)
            } catch {
                if (error as? CocoaError)?.code != .fileReadNoSuchFile { incomplete = true }
                return 0
            }
        }
        func files(_ dir: URL, recursive: Bool = false, visit: (String, Int64) -> Void) throws {
            guard fm.fileExists(atPath: dir.path) else { return }
            let info = try dir.resourceValues(forKeys: keys)
            guard info.isDirectory == true, info.isSymbolicLink != true else { incomplete = true; return }
            guard let iterator = fm.enumerator(at: dir, includingPropertiesForKeys: Array(keys),
                options: recursive ? [] : [.skipsSubdirectoryDescendants],
                errorHandler: { _, _ in incomplete = true; return true }) else { incomplete = true; return }
            for case let url as URL in iterator {
                try Task.checkCancellation()
                let size = bytes(url)
                if size > 0 { visit(url.lastPathComponent, size) }
            }
        }
        func tree(_ url: URL) throws -> Int64 {
            var sum: Int64 = 0
            try files(url, recursive: true) { _, size in sum += size }
            return sum
        }
        var assets = [String: Int64](), transcodes = [String: Int64]()
        try files(library.assets.directory) { assets[$0] = $1 }
        try files(library.root.appendingPathComponent("Transcodes")) { transcodes[$0] = $1 }
        let groups = Dictionary(grouping: index.references, by: { $0.0 })
        for (name, refs) in groups {
            try Task.checkCancellation()
            let owners = refs.compactMap { byID[$0.1] }
            guard !owners.isEmpty else { continue }
            var file = assets.removeValue(forKey: name)
            let compact = name + "." + CompactPNG.suffix
            var saved: Int64 = 0
            if file == nil, let size = assets.removeValue(forKey: compact) {
                file = size
                if let length = try? CompactPNG.originalSize(library.assets.directory.appendingPathComponent(compact)),
                   length > size { saved = length - size } else { incomplete = true }
            }
            let size = (file ?? 0) + (transcodes.removeValue(forKey: name + ".mp4") ?? 0)
            // SQL orders the distinct owners by ID. Assign the remaining bytes
            // deterministically so displayed project totals add up exactly.
            let (part, rest) = size.quotientAndRemainder(dividingBy: Int64(owners.count))
            for (n, owner) in owners.enumerated() {
                if saved > 0 {
                    let (portion, remainder) = saved.quotientAndRemainder(dividingBy: Int64(owners.count))
                    projects[owner].saved += portion + (Int64(n) < remainder ? 1 : 0)
                    projects[owner].compactImages += 1
                }
                if file == nil { projects[owner].missing += 1; incomplete = true }
                if owners.count == 1 { projects[owner].owned += size }
                else { projects[owner].shared += part + (Int64(n) < rest ? 1 : 0) }
            }
        }
        for i in projects.indices {
            try Task.checkCancellation()
            let draft = EnglishStore(project: projects[i].id, library: library.root, base: support)
            projects[i].translation = bytes(draft.file)
        }
        let db = ["", "-wal", "-shm", "-journal"].reduce(Int64(0)) {
            $0 + bytes(library.root.appendingPathComponent("library.sqlite3" + $1))
        }
        let records = projects.reduce(Int64(0)) { $0 + $1.records }
        let app = try tree(bundle)
        let extras = try tree(caches.appendingPathComponent("MangaStudio"))
            + tree(support.appendingPathComponent("MangaStudio/BrowserExtension"))
        let remaining = assets.values.reduce(0, +) + transcodes.values.reduce(0, +)
        let documents = projects.reduce(Int64(0)) { $0 + $1.total }
        projects.sort { $0.total == $1.total ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.total > $1.total }
        return Self(projects: projects, app: app, documents: documents, databaseOther: max(0, db - records),
                    unassigned: remaining, extras: extras, incomplete: incomplete || db < records)
    }
}
