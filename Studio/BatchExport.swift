import Foundation

enum BatchExport {
    /// A project or page title can come from a portable document. Generate one
    /// bounded filename component even if the title contains path separators.
    static func safeName(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        let trimmed = title.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var name = ""
        for ch in trimmed {
            if name.utf8.count + ch.utf8.count > 156 { break }
            name.append(ch)
        }
        return name.isEmpty ? "漫格" : name
    }

    static func filename(_ page: PublicationPage, number: Int, count: Int, prefix: String?, format: OutputFormat) -> String {
        let digits = max(2, String(count).count)
        let index = String(format: "%0*d", digits, number)
        let ext: OutputFormat = !page.artwork.videos.isEmpty ? .movie : (format == .movie ? .png : format)
        let name = prefix.map { safeName($0) + "-" + index } ?? (index + " - " + safeName(page.title))
        return name + "." + ext.ext
    }

    static func write(
        _ publication: Publication, sources: ResourceSet, style: FrameDesign, format: OutputFormat,
        quality: CGFloat, title: String, into parent: URL, filenamePrefix: String? = nil,
        provider: PageResourceProvider? = nil, pageNumbers: [UUID: Int] = [:],
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        guard !publication.pages.isEmpty else { throw StudioError("请先选择要导出的页面。") }
        let fm = FileManager.default
        let temp = parent.appendingPathComponent(".manga-pages-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let count = publication.pages.count
        for (index, page) in publication.pages.enumerated() {
            try Task.checkCancellation()
            let art = page.artwork
            let number = pageNumbers[page.id] ?? index + 1
            do {
                let bank = try await sources.originals(for: page, number: number, provider: provider)
                let render = Renderer(doc: art, sources: bank)
                let ext: OutputFormat = !art.videos.isEmpty ? .movie : (format == .movie ? .png : format)
                let name = filename(page, number: index + 1, count: count, prefix: filenamePrefix, format: format)
                let file = temp.appendingPathComponent(name)
                if ext == .movie {
                    try await MovieExport.write(render, style: style, to: file) { fraction in
                        await progress((Double(index) + fraction) / Double(count))
                    }
                } else {
                    try autoreleasepool {
                        let data = try style.imageData(render, format: ext, quality: quality)
                        try Task.checkCancellation()
                        try data.write(to: file)
                    }
                }
            } catch is CancellationError { throw CancellationError() } catch {
                throw StudioError("输出第 \(index + 1) 张（原第 \(number) 页）失败。\n\(error.localizedDescription)")
            }
            await progress(Double(index + 1) / Double(count))
        }
        try Task.checkCancellation()
        // Publish the completed folder as a unit and leave earlier exports alone.
        let stem = safeName(title)
        var target = parent.appendingPathComponent(stem, isDirectory: true)
        var suffix = 2
        while fm.fileExists(atPath: target.path) {
            target = parent.appendingPathComponent(stem + " \(suffix)", isDirectory: true)
            suffix += 1
        }
        try fm.moveItem(at: temp, to: target)
        return target
    }
}
