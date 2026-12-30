import AppKit

extension Checks {
    static func renderedText(_ root: URL) async throws {
        let url = root.appendingPathComponent("test.mp4")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let lib = try Library(root: root.appendingPathComponent("motion-text"))
        let asset = try await MediaImport.load(url, into: lib.assets)
        var page = PublicationPage(asset)
        page.artwork.base?.media.trim = [2, 8]
        var b = Balloon.make(style: "oval", canvas: page.artwork.rect)
        b.rect = CGRect(center: .zero, size: CGSize(width: 172, height: 112))
        b.fill = "#fffffff7"
        b.border_width = 2
        b.setText("上岸前\n等一下！")
        b.setFont("PingFang SC", size: 18, bold: false, italic: false)
        b.layoutOptions?.direction = .verticalRL
        b.styleText(NSRange(location: 4, length: 3), lobe: 0) {
            $0.color = "#ffb81e3a"; $0.bold = true
        }
        b.text_outline_width = 1
        b.outline = "#ffffe1a9"
        b.tips = [CGPoint(x: 111, y: 86)]
        b.tail_width = 24
        b.setTailShape("bezier")
        b.tailCurves?[0] = TailCurve(s1: 0.28, b1: 0.51, s2: 0.74, b2: 0.22)
        let item = Element(.bubble(b), at: CGPoint(x: 148, y: 77))
        page.artwork.layers.append(item)
        let provider = PageResourceProvider(store: lib.assets)
        let render = try await provider.renderer(page, number: 1, playhead: nil, preview: false)
        let design = FrameDesign()
        let reference = try design.render(render)
        func compare(_ image: CGImage, tolerance: Double, name: String) throws {
            try check(image.size == reference.size)
            let a = try Raster.context(image.size), b = try Raster.context(image.size)
            let box = CGRect(origin: .zero, size: image.size)
            a.picture(reference, in: box)
            b.picture(image, in: box)
            a.flush()
            b.flush()
            let lhs = a.data!.assumingMemoryBound(to: UInt8.self)
            let rhs = b.data!.assumingMemoryBound(to: UInt8.self)
            var error = 0
            for y in 0..<image.height {
                for x in 0..<image.width {
                    for channel in 0..<3 {
                        let offset = 4 * x + channel
                        error += abs(Int(lhs[y * a.bytesPerRow + offset]) - Int(rhs[y * b.bytesPerRow + offset]))
                    }
                }
            }
            let mean = Double(error) / Double(image.width * image.height * 3)
            try check(mean <= tolerance, "\(name) 导出像素误差 \(mean)")
            print(String(format: "✓ %@ · curved vertical text, RGB mean absolute error %.3f / 255", name, mean))
        }
        for format in [OutputFormat.png, .jpeg, .webp] {
            let file = root.appendingPathComponent("curve-text." + format.ext)
            try design.imageData(render, format: format, quality: 0.97).write(to: file)
            try compare(Raster.load(file), tolerance: format == .jpeg ? 15 : 0.01, name: format.rawValue)
        }
        let video = root.appendingPathComponent("curve-text.mp4")
        try await MovieExport.write(render, style: design, to: video) { _ in }
        let output = try await MediaImport.movie(video)
        let frame = try await MovieDecoder(output.movie!, concurrentClips: 1).image(0, reverse: false)
        try frame.encoded().write(to: root.appendingPathComponent("curve-video-frame.png"))
        try compare(frame, tolerance: 16, name: "MP4")
        let thumbnail = try await provider.resources(for: page, number: 1, purpose: .thumbnail)
        let preview = try Renderer(doc: page.artwork, sources: thumbnail, previewEdge: 256).image(maxEdge: 184)
        try check(preview.size.long == 184)
    }
}
