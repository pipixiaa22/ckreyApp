import Foundation
import ImageIO
import CryptoKit

struct StorageRules: Sendable {
    enum Scope: Sendable { case automatic, all, project(String) }
    let scope: Scope
    var days = 7
    var history = true
    var caches = true
    var protected = Set<String>()
    var recent = [String: Double]()
    var excluded = Set<String>()
    var now = Date()

    func eligible(_ project: StorageProject, cache: Bool = false) -> Bool {
        guard !protected.contains(project.id) else { return false }
        if case .project(let target) = scope, target != project.id { return false }
        let last = max(project.modified, recent[project.id] ?? 0)
        let age = now.timeIntervalSince1970 - last
        if cache { return caches && age >= Double(max(30, days)) * 86400 }
        if case .automatic = scope { return age >= Double(days) * 86400 }
        return true
    }
}

struct OptimizationResult: Sendable {
    var images = 0
    var skipped = 0
    var failed = 0
    var pixels: Int64 = 0
    var thumbnails: Int64 = 0
    var caches: Int64 = 0
    var saved: Int64 { pixels + thumbnails + caches }
}

extension Library {
    /// Read-only estimates run the identical codec and eligibility checks.
    /// One bounded image at a time, with no live project or undo mutations.
    func optimize(_ rules: StorageRules, previewOnly: Bool = false,
                  progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> OptimizationResult {
        let directory = assets.directory
        let fm = FileManager.default
        let access = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard access.isDirectory == true, access.isSymbolicLink != true else { throw StudioError("素材目录不可用") }
        let lock = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY)
        guard lock >= 0 else { throw StudioError("无法访问项目素材") }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw StudioError("项目库正在优化，请稍后重试。") }
        if !previewOnly {
            // Only stale work files created by this optimizer, never imports.
            for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where file.lastPathComponent.hasPrefix(".cold-") &&
                      UUID(uuidString: String(file.lastPathComponent.dropFirst(6))) != nil {
                if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { try? fm.removeItem(at: file) }
            }
        }
        let index = try storageIndex()
        let byID = Dictionary(uniqueKeysWithValues: index.projects.map { ($0.id, $0) })
        let groups = Dictionary(grouping: index.references, by: { $0.0 })
        let previews = rules.history ? index.projects.filter { $0.versions > 1 && rules.eligible($0) } : []
        let candidates = groups.keys.filter { name in
            let ref = AssetRef(name)
            guard ref.valid, !rules.excluded.contains(name),
                  ref.isImage || (ref.isMovie && rules.caches),
                  rules.history || index.current.contains(name), let owners = groups[name] else { return false }
            if ref.isImage && !fm.fileExists(atPath: directory.appendingPathComponent(name).path) { return false }
            return owners.allSatisfy { pair in
                guard let project = byID[pair.1] else { return false }
                return rules.eligible(project, cache: ref.isMovie)
            }
        }.sorted()
        let count = candidates.count + previews.count
        var result = OptimizationResult()
        for (i, name) in candidates.enumerated() {
            try Task.checkCancellation()
            progress(i, count)
            let owners = Dictionary(uniqueKeysWithValues: groups[name, default: []].compactMap { pair in
                byID[pair.1].map { ($0.id, $0.modified) }
            })
            do {
                try autoreleasepool {
                    if AssetRef(name).isMovie {
                        result.caches += try removeProxy(name, owners: owners, previewOnly: previewOnly)
                    } else if let delta = try optimizeImage(name, owners: owners, previewOnly: previewOnly, directoryFD: lock) {
                        result.pixels += delta
                        result.images += 1
                    } else {
                        result.skipped += 1
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.failed += 1 }
        }
        for (i, project) in previews.enumerated() {
            try Task.checkCancellation()
            progress(candidates.count + i, count)
            result.thumbnails += try sharePreviews(project, previewOnly: previewOnly)
        }
        if result.thumbnails > 0 && !previewOnly { try compactPreviewPages() }
        progress(count, count)
        return result
    }

    private func optimizeImage(_ name: String, owners: [String: Double], previewOnly: Bool, directoryFD: Int32) throws -> Int64? {
        let path = try assets.url(AssetRef(name))
        guard path.pathExtension != CompactPNG.suffix else { return nil }
        let info = try path.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let bytes = info.fileSize,
              bytes > 4096, bytes <= CompactPNG.limit else { return nil }
        let original = try Data(contentsOf: path)
        guard let compact = try CompactPNG.pack(original, as: name) else { return nil }
        let delta = Int64(original.count - compact.count)
        if previewOnly { return delta }
        try Task.checkCancellation()
        let temporary = assets.directory.appendingPathComponent(".cold-" + UUID().uuidString)
        try compact.write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        try handle.synchronize()
        try handle.close()
        let record = try CompactPNG.read(temporary, expected: name)
        let check = try record.png(portable: false)
        guard let image = CGImageSourceCreateWithData(check as CFData, nil),
              CGImageSourceCreateImageAtIndex(image, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete else { throw StudioError("还原素材失败") }
        guard try Data(contentsOf: path) == original else { throw CancellationError() }
        try commitStorageChange(name, owners: owners) {
            let fresh = URL(fileURLWithPath: path.path)
            let attrs = try fresh.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey])
            guard attrs.fileSize == bytes, attrs.contentModificationDate == info.contentModificationDate,
                  attrs.isSymbolicLink != true else { throw CancellationError() }
            let destination = path.appendingPathExtension(CompactPNG.suffix)
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                // Interrupted between publishing the verified copy and unlinking
                // the original. Never overwrite an unknown or damaged file.
                let existing = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard existing.isSymbolicLink != true, existing.isRegularFile == true, existing.fileSize == compact.count,
                      try Data(contentsOf: destination) == compact else { throw StudioError("已存在不同的压缩素材") }
            } else {
                try fm.moveItem(at: temporary, to: destination)
            }
            // Make the new directory entry durable before releasing the PNG.
            guard fsync(directoryFD) == 0 else { throw StudioError("无法同步素材目录，已保留原图。") }
            try fm.removeItem(at: path)
        }
        return delta
    }

    private func removeProxy(_ name: String, owners: [String: Double], previewOnly: Bool) throws -> Int64 {
        let dir = root.appendingPathComponent("Transcodes")
        let cache = dir.appendingPathComponent(name + ".mp4")
        let original = assets.directory.appendingPathComponent(name)
        let fm = FileManager.default
        guard fm.fileExists(atPath: cache.path),
              try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              MediaImport.transcoder != nil else { return 0 }
        let source = try original.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard source.isRegularFile == true, source.isSymbolicLink != true else { return 0 }
        let info = try cache.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let bytes = info.fileSize else { return 0 }
        let input = try FileHandle(forReadingFrom: original)
        defer { try? input.close() }
        var digest = SHA256()
        while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            digest.update(data: data)
        }
        guard name.hasPrefix(digest.finalize().map { String(format: "%02x", $0) }.joined()) else {
            throw StudioError("视频原件校验失败，已保留转码缓存。")
        }
        if !previewOnly {
            try commitStorageChange(name, owners: owners) {
                guard fm.isReadableFile(atPath: original.path) else { throw CancellationError() }
                try fm.removeItem(at: cache)
            }
        }
        return Int64(bytes)
    }
}
