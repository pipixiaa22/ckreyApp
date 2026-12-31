import CoreGraphics
import Foundation

enum PublicationFormat: String {
    case pdf, cbz
}

/// Both formats use the exact same flattened pages as local image export.
/// In particular a PDF reader cannot recover the source behind a redaction.
struct PublicationExport {
    let format: PublicationFormat
    var images = OutputFormat.png
    var quality: CGFloat = 0.94
    var includeMetadata = true

    private func info(title: String, count: Int) -> Data {
        let root = XMLElement(name: "ComicInfo")
        root.addChild(XMLElement(name: "Title", stringValue: title))
        root.addChild(XMLElement(name: "PageCount", stringValue: String(count)))
        let info = XMLDocument(rootElement: root)
        info.characterEncoding = "UTF-8"
        info.version = "1.0"
        return info.xmlData(options: [.nodePrettyPrint])
    }

    func write(_ pages: [PublicationPage], numbers: [UUID: Int], provider: PageResourceProvider,
               style: FrameDesign, destination: ExportDestination, replace: Bool, active: ResourceSet = .init(),
               progress: @escaping @Sendable (Double) async -> Void = { _ in }) async throws -> URL {
        guard let first = pages.first, pages.allSatisfy({ $0.artwork.videos.isEmpty }), images != .movie else {
            throw StudioError("PDF 和 CBZ 仅支持静态页面，请重新选页。")
        }
        try Task.checkCancellation()
        let target = destination.bookURL(format)
        let temp = destination.folder.appendingPathComponent(".manga-book-\(UUID())." + format.rawValue)
        defer { try? FileManager.default.removeItem(at: temp) }
        let pdf: CGContext?
        let zip: ZIPWriter?
        switch format {
        case .pdf:
            var box = CGRect(origin: .zero, size: style.outputSize(first.artwork.rect.size))
            let meta = [kCGPDFContextTitle: destination.stem, kCGPDFContextCreator: "漫格"] as CFDictionary
            guard let writer = CGContext(temp as CFURL, mediaBox: &box, meta) else {
                throw StudioError("无法创建 PDF 文件。")
            }
            pdf = writer
            zip = nil
        case .cbz:
            zip = try ZIPWriter(temp)
            pdf = nil
        }
        let digits = max(3, String(pages.count).count)
        if pages.count > 4 { provider.store.decoded.trimIdleOriginals() }
        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            let number = numbers[page.id] ?? index + 1
            do {
                let bank = try await active.originals(for: page, number: number, provider: provider)
                try Task.checkCancellation()
                try autoreleasepool {
                    try bank.requireOriginals(for: page.artwork)
                    var render = Renderer(doc: page.artwork, sources: bank)
                    render.cacheEffects = false
                    if let pdf {
                        let image = try style.render(render)
                        var box = CGRect(origin: .zero, size: image.size)
                        let bounds = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
                        pdf.beginPDFPage([kCGPDFContextMediaBox: bounds] as CFDictionary)
                        pdf.interpolationQuality = .none
                        pdf.draw(image, in: box)
                        pdf.endPDFPage()
                    } else if let zip {
                        let name = String(format: "%0*d", digits, index + 1) + "." + images.ext
                        let data = try style.imageData(render, format: images, quality: quality)
                        try zip.add(name, data: data)
                    }
                }
            } catch is CancellationError { throw CancellationError() } catch {
                throw StudioError("输出第 \(index + 1) 张（原第 \(number) 页）失败。\n\(error.localizedDescription)")
            }
            await progress(Double(index + 1) / Double(pages.count))
        }
        try Task.checkCancellation()
        if let pdf {
            pdf.closePDF()
            guard let document = CGPDFDocument(temp as CFURL), document.numberOfPages == pages.count,
                  pages.indices.allSatisfy({ index in
                      document.page(at: index + 1)?.getBoxRect(.mediaBox).size == style.outputSize(pages[index].artwork.rect.size)
                  }) else { throw StudioError("PDF 页数或页面尺寸不完整，请检查磁盘空间。") }
        }
        if let zip {
            if includeMetadata { try zip.add("ComicInfo.xml", data: info(title: destination.stem, count: pages.count)) }
            try zip.close()
        }
        return try destination.publish(temp, to: target, replace: replace)
    }
}
