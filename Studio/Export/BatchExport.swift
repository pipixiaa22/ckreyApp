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

    /// One active video at a time. Bound concurrent originals and encoded
    /// images by pixels, never by the number of pages in a publication.
    static func eachPage(_ pages: [PublicationPage], style: FrameDesign,
                         progress: @escaping @Sendable (Double) async -> Void,
                         write: @escaping @Sendable (Int, PublicationPage) async throws -> Void) async throws {
        let largest = pages.map { style.outputSize($0.artwork.rect.size) }.map { $0.width * $0.height }.max() ?? 0
        let budget = largest > 12_000_000 || pages.contains(where: { !$0.artwork.videos.isEmpty })
            ? 1 : (largest >= 6_000_000 ? 2 : 4)
        let limit = min(ProcessInfo.processInfo.activeProcessorCount, budget)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var submitted = 0
            var completed = 0
            func launch() {
                let i = submitted
                submitted += 1
                group.addTask {
                    try Task.checkCancellation()
                    try await write(i, pages[i])
                    try Task.checkCancellation()
                }
            }
            for _ in 0..<min(pages.count, limit) { launch() }
            while let _ = try await group.next() {
                completed += 1
                await progress(Double(completed) / Double(pages.count))
                try Task.checkCancellation()
                if submitted < pages.count { launch() }
            }
        }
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
        if count > 4 { provider?.store.decoded.trimIdleOriginals() }
        try await eachPage(publication.pages, style: style, progress: progress) { index, page in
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
                        try style.writeImage(render, format: ext, quality: quality, to: file)
                    }
                }
            } catch is CancellationError { throw CancellationError() } catch {
                throw StudioError("输出第 \(index + 1) 张（原第 \(number) 页）失败。\n\(error.localizedDescription)")
            }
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
