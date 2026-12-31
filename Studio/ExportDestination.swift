import Foundation

/// A user-supplied filename must remain a single visible component inside the
/// chosen directory. A pasted image extension follows the format selector.
struct ExportDestination {
    static let folderKey = "last-export-folder"
    let folder: URL
    let stem: String

    static var defaultFolder: URL {
        let fm = FileManager.default
        if let stored = UserDefaults.standard.string(forKey: folderKey) {
            var directory: ObjCBool = false
            if fm.fileExists(atPath: stored, isDirectory: &directory), directory.boolValue {
                return URL(fileURLWithPath: stored, isDirectory: true)
            }
        }
        return fm.urls(for: .picturesDirectory, in: .userDomainMask).first ?? fm.homeDirectoryForCurrentUser
    }

    static func stem(_ input: String) throws -> String {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (value as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "webp", "mp4", "pdf", "cbz"].contains(ext) {
            value = String(value.dropLast(ext.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        guard !value.isEmpty, !value.hasPrefix("."), !value.hasSuffix("."),
            value.rangeOfCharacter(from: invalid) == nil else {
            throw StudioError("请填写有效的文件名，不能包含路径或以点开头、结尾。")
        }
        guard value.utf8.count <= 156 else { throw StudioError("文件名过长，请缩短后再导出。") }
        return value
    }

    init(name: String, directory: String) throws {
        stem = try Self.stem(name)
        let path = (directory.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard path.hasPrefix("/"), !path.utf8.contains(0),
            FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw StudioError("请先选择一个存在的导出文件夹。")
        }
        folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    func file(_ format: OutputFormat) -> URL { folder.appendingPathComponent(stem + "." + format.ext) }
    func bookURL(_ format: PublicationFormat) -> URL { folder.appendingPathComponent(stem + "." + format.rawValue) }

    func write(
        renderer: Renderer, style: FrameDesign, format: OutputFormat, quality: CGFloat, replace: Bool,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        let fm = FileManager.default
        let target = file(format)
        let temporary = folder.appendingPathComponent(".manga-export-\(UUID())." + format.ext)
        defer { try? fm.removeItem(at: temporary) }
        try Task.checkCancellation()
        if format == .movie {
            try await MovieExport.write(renderer, style: style, to: temporary, progress: progress)
        } else {
            try style.writeImage(renderer, format: format, quality: quality, to: temporary)
        }
        return try publish(temporary, to: target, replace: replace)
    }

    func writeImage(_ data: Data, format: OutputFormat, replace: Bool) throws -> URL {
        let temporary = folder.appendingPathComponent(".manga-strip-\(UUID())." + format.ext)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        try data.write(to: temporary, options: .withoutOverwriting)
        return try publish(temporary, to: file(format), replace: replace)
    }

    func publish(_ temporary: URL, to target: URL, replace: Bool) throws -> URL {
        let fm = FileManager.default
        try Task.checkCancellation()
        if replace && fm.fileExists(atPath: target.path) {
            guard try target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw StudioError("目标不是普通文件，请更改文件名。")
            }
            _ = try fm.replaceItemAt(target, withItemAt: temporary)
        } else {
            // Never overwrite a file that appeared while rendering.
            try fm.moveItem(at: temporary, to: target)
        }
        return target
    }
}
