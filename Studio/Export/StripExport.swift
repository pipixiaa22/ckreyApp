import zlib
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
                style: FrameDesign, format: OutputFormat, preview: Bool, active: ResourceSet = .init(),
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
            let proxy = min(1600, max(256, Int(layout.frames[i].size.long * scale)))
            let bank = try await provider.resources(for: page, number: number, purpose: preview ? .strip(proxy) : .output,
                                                    cache: preview, active: active)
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
               active: ResourceSet = .init(), progress: @escaping @Sendable (Double) async -> Void) async throws -> URL {
        if format == .png || format == .webp {
            return try await stream(pages, numbers: numbers, provider: provider, style: style, format: format,
                                    destination: destination, replace: replace, active: active, progress: progress)
        }
        let image = try await render(pages, numbers: numbers, provider: provider, style: style,
                                     format: format, preview: false, active: active, progress: progress)
        let temp = destination.folder.appendingPathComponent(".manga-strip-\(UUID()).jpg")
        defer { try? FileManager.default.removeItem(at: temp) }
        try image.writeImage(to: temp, format: format, quality: quality)
        return try destination.publish(temp, to: destination.file(format), replace: replace)
    }
}

private extension StripOptions {
    func stream(_ pages: [PublicationPage], numbers: [UUID: Int], provider: PageResourceProvider,
                style: FrameDesign, format: OutputFormat, destination: ExportDestination, replace: Bool,
                active: ResourceSet, progress: @escaping @Sendable (Double) async -> Void) async throws -> URL {
        let layout = try layout(pages, style: style, format: format)
        let w = Int(layout.size.width), h = Int(layout.size.height)
        let temp = destination.folder.appendingPathComponent(".manga-strip-\(UUID()).\(format.ext)")
        try Data().write(to: temp, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = try FileHandle(forWritingTo: temp)
        defer { try? file.close() }
        let webp = format == .webp ? try WebP.Writer(w, h, alpha: background.ink.alpha < 1, file: file) : nil
        let png = format == .png ? try StripPNG(w, h, file: file) : nil
        for (i, page) in pages.enumerated() {
            try Task.checkCancellation()
            let bank = try await active.originals(for: page, number: numbers[page.id] ?? i + 1, provider: provider)
            let box = layout.frames[i]
            let rows = Int(box.height) + (i + 1 < pages.count ? gap : 0)
            // Keep ordinary pages intact. Very tall pages overlap bands so
            // image interpolation and antialiasing have real neighbouring rows.
            let step = max(1, 12_582_912 / w / 64) * 64
            var render = Renderer(doc: page.artwork, sources: bank)
            render.cacheEffects = false
            for start in stride(from: 0, to: rows, by: step) {
                try Task.checkCancellation()
                try autoreleasepool {
                    let count = min(rows - start, step)
                    let top = min(32, start)
                    let bottom = min(32, rows - start - count)
                    // Preserve the original full-height device transform.
                    // Quartz can round antialiased edges differently if the
                    // context height changes. Only dirty rows are committed
                    // in this demand-paged virtual mapping, then unmapped.
                    let stride = (w * 4 + 63) & ~63
                    let length = stride * h
                    guard let storage = mmap(nil, length, PROT_READ | PROT_WRITE,
                                             MAP_PRIVATE | MAP_ANON, -1, 0), storage != MAP_FAILED else {
                        throw StudioError("无法预留长图空间")
                    }
                    defer { munmap(storage, length) }
                    guard let canvas = CGContext(data: storage, width: w, height: h, bitsPerComponent: 8,
                        bytesPerRow: stride, space: Raster.rgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                    else { throw StudioError("无法绘制长图") }
                    canvas.translateBy(x: 0, y: CGFloat(h))
                    canvas.scaleBy(x: 1, y: -1)
                    canvas.interpolationQuality = .high
                    canvas.setLineJoin(.round)
                    canvas.setLineCap(.round)
                    let offset = Int(box.minY) + start
                    let band = CGRect(x: 0, y: offset - top, width: w, height: count + top + bottom)
                    canvas.clip(to: band)
                    canvas.fill(band, color: background.ink)
                    canvas.translateBy(x: 0, y: box.minY)
                    canvas.clip(to: CGRect(origin: .zero, size: box.size))
                    if CGFloat(start) < box.height {
                        style.drawPage(render, in: canvas, size: box.size, preview: false)
                    }
                    canvas.flush()
                    guard let bytes = canvas.data?.assumingMemoryBound(to: UInt8.self) else {
                        throw StudioError("无法读取长图像素")
                    }
                    for row in 0..<count {
                        if row.isMultiple(of: 32) { try Task.checkCancellation() }
                        let pixel = bytes + (row + offset) * canvas.bytesPerRow
                        try webp?.append(pixel)
                        try png?.append(pixel)
                    }
                }
            }
            await progress(Double(i + 1) / Double(pages.count + 1))
        }
        try webp?.finish()
        try png?.finish()
        try file.close()
        return try destination.publish(temp, to: destination.file(format), replace: replace)
    }
}

/// One zlib stream across all IDAT chunks. Rows are converted from the
/// editor's premultiplied BGRA to straight sRGB RGBA before Sub filtering.
private final class StripPNG {
    private let file: FileHandle
    private let width: Int
    private var row: [UInt8]
    private let state = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    private var compressed = [UInt8](repeating: 0, count: 262144)
    private var initialized = false

    init(_ width: Int, _ height: Int, file: FileHandle) throws {
        self.file = file
        self.width = width
        row = [UInt8](repeating: 0, count: width * 4 + 1)
        state.initialize(to: z_stream())
        guard deflateInit_(state, Z_BEST_SPEED, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw StudioError("无法启动 PNG 压缩") }
        initialized = true
        try file.write(contentsOf: Data([137,80,78,71,13,10,26,10]))
        var header = Self.number(width)
        header.append(Self.number(height))
        header.append(contentsOf: [8, 6, 0, 0, 0])
        try chunk("IHDR", header)
        try chunk("sRGB", Data([0]))
    }
    deinit {
        if initialized { deflateEnd(state) }
        state.deinitialize(count: 1)
        state.deallocate()
    }
    private static func number(_ value: Int) -> Data {
        var n = UInt32(value).bigEndian
        return withUnsafeBytes(of: &n) { Data($0) }
    }
    private func chunk(_ type: String, _ bytes: Data) throws {
        var payload = Data(type.utf8)
        payload.append(bytes)
        let crc = payload.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count)) }
        try file.write(contentsOf: Self.number(bytes.count))
        try file.write(contentsOf: payload)
        try file.write(contentsOf: Self.number(Int(crc)))
    }
    func append(_ input: UnsafePointer<UInt8>) throws {
        row[0] = 1
        var r: UInt8 = 0, g: UInt8 = 0, b: UInt8 = 0, a: UInt8 = 0
        for i in stride(from: 0, to: width * 4, by: 4) {
            let alpha = input[i + 3]
            func channel(_ n: Int) -> UInt8 {
                if alpha == 255 { return input[i + n] }
                return UInt8(clamping: (Int(input[i + n]) * 255 + Int(alpha) / 2) / max(1, Int(alpha)))
            }
            let red = channel(2), green = channel(1), blue = channel(0)
            row[i + 1] = red &- r
            row[i + 2] = green &- g
            row[i + 3] = blue &- b
            row[i + 4] = alpha &- a
            r = red; g = green; b = blue; a = alpha
        }
        try row.withUnsafeMutableBufferPointer { source in
            state.pointee.next_in = source.baseAddress
            state.pointee.avail_in = UInt32(source.count)
            try compress(Z_NO_FLUSH)
        }
    }
    private func compress(_ flush: Int32) throws {
        repeat {
            let offset = Int(state.pointee.total_out) % compressed.count
            let status = compressed.withUnsafeMutableBufferPointer { out in
                state.pointee.next_out = out.baseAddress! + offset
                state.pointee.avail_out = UInt32(out.count - offset)
                return deflate(state, flush)
            }
            guard status == Z_OK || status == Z_STREAM_END else { throw StudioError("PNG 压缩失败") }
            let written = compressed.count - Int(state.pointee.avail_out)
            if written == compressed.count || (status == Z_STREAM_END && written > 0) {
                try chunk("IDAT", Data(compressed.prefix(written)))
            }
            if status == Z_STREAM_END { break }
        } while state.pointee.avail_in > 0 || flush == Z_FINISH
    }
    func finish() throws {
        state.pointee.next_in = nil
        state.pointee.avail_in = 0
        try compress(Z_FINISH)
        try chunk("IEND", Data())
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
