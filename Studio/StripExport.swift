import SwiftUI

struct StripOptions: Equatable {
    enum Width: String, CaseIterable { case first = "按首张宽", widest = "按最大宽", custom = "指定宽度" }
    var mode = Width.first
    var width = 1080
    var gap = 0
    var background = "#ffffffff"

    struct Layout {
        let size: CGSize
        let frames: [CGRect]
    }

    func layout(_ pages: [PublicationPage], style: FrameDesign, format: OutputFormat) throws -> Layout {
        guard pages.count >= 2, format != .movie, pages.allSatisfy({ $0.artwork.videos.isEmpty }) else {
            throw StudioError("请选择至少两张静态页面。")
        }
        let sizes = pages.map { style.outputSize($0.artwork.rect.size) }
        let w: CGFloat
        switch mode {
        case .first: w = sizes[0].width
        case .widest: w = sizes.map(\.width).max()!
        case .custom: w = CGFloat(width)
        }
        guard w >= 1, (0...120).contains(gap) else { throw StudioError("请输入有效宽度和 0–120 像素的页间距。") }
        var frames = [CGRect]()
        var y: CGFloat = 0
        for s in sizes {
            let h = max(1, (w * s.height / s.width).rounded())
            frames.append(CGRect(x: 0, y: y, width: w, height: h))
            y += h + CGFloat(gap)
        }
        let size = CGSize(width: w, height: y - CGFloat(gap))
        let limit: CGFloat = format == .webp ? 16384 : format == .jpeg ? 65500 : 65536
        // The lossless encoder also needs an unpremultiplied channel stream.
        guard size.safe, size.long <= limit, size.width * size.height <= (format == .webp ? 32_000_000 : 80_000_000)
        else { throw StudioError("长图超出\(format.rawValue)尺寸或内存上限，请缩小宽度或分段导出。") }
        return Layout(size: size, frames: frames)
    }

    func render(_ pages: [PublicationPage], numbers: [UUID: Int], provider: PageResourceProvider,
                style: FrameDesign, format: OutputFormat, preview: Bool,
                progress: @escaping @Sendable (Double) async -> Void = { _ in }) async throws -> CGImage {
        let layout = try layout(pages, style: style, format: format)
        let scale = preview ? min(1, 900 / layout.size.width, 8192 / layout.size.height) : 1
        try Task.checkCancellation()
        let context = try Raster.context(layout.size.scaled(scale))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height), color: background.ink)
        let transform = CGAffineTransform(scaleX: CGFloat(context.width) / layout.size.width,
                                          y: CGFloat(context.height) / layout.size.height)
        for (i, page) in pages.enumerated() {
            try Task.checkCancellation()
            let number = numbers[page.id] ?? i + 1
            let bank = try await provider.resources(for: page, number: number, purpose: preview ? .preview : .output, cache: false)
            if !preview { try bank.requireOriginals(for: page.artwork) }
            autoreleasepool {
                let r = layout.frames[i].applying(transform)
                let box = CGRect(x: 0, y: r.minY.rounded(), width: CGFloat(context.width),
                                 height: max(1, r.maxY.rounded() - r.minY.rounded()))
                context.saved {
                    context.clip(to: box)
                    context.translateBy(x: 0, y: box.minY)
                    style.drawPage(Renderer(doc: page.artwork, sources: bank), in: context, size: box.size, preview: preview)
                }
            }
            await progress(Double(i + 1) / Double(pages.count + 1))
        }
        try Task.checkCancellation()
        guard let image = context.makeImage() else { throw StudioError("长图创建失败，请减小宽度。") }
        return image
    }

    func write(_ pages: [PublicationPage], numbers: [UUID: Int], provider: PageResourceProvider, style: FrameDesign,
               format: OutputFormat, quality: CGFloat, destination: ExportDestination, replace: Bool,
               progress: @escaping @Sendable (Double) async -> Void) async throws -> URL {
        let image = try await render(pages, numbers: numbers, provider: provider, style: style,
                                     format: format, preview: false, progress: progress)
        let data = try format == .webp ? WebP.encode(image) : image.encoded(format.type, quality: quality)
        return try destination.writeImage(data, format: format, replace: replace)
    }
}

struct StripControls: View {
    @Binding var options: StripOptions
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("统一宽度", selection: $options.mode) {
                ForEach(StripOptions.Width.allCases, id: \.self) { Text($0.rawValue) }
            }
            if options.mode == .custom {
                HStack {
                    Text("宽度")
                    TextField("宽度", value: $options.width, format: .number.grouping(.never))
                        .multilineTextAlignment(.trailing).frame(width: 90)
                    Text("px")
                }
            }
            ValueRow("页间距", $options.gap, 0...120, unit: "px")
            HStack {
                Text("背景")
                Button("白色") { options.background = "#ffffffff" }
                Button("黑色") { options.background = "#ff000000" }
                Spacer()
                Text("自定义").fixedSize()
                ColorPicker("自定义", selection: $options.background.paint, supportsOpacity: false).labelsHidden()
            }
        }
    }
}
