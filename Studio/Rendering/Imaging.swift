import Accelerate
import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

extension NSColor {
    convenience init(argb: String) {
        let s = argb.hasPrefix("#") ? String(argb.dropFirst()) : argb
        let value = UInt32(s, radix: 16) ?? 0
        self.init(
            srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: s.count == 8 ? CGFloat(value >> 24) / 255 : 1)
    }
    var hex: String {
        let c = usingColorSpace(.sRGB) ?? .black
        func byte(_ v: CGFloat) -> Int { Int((v.bounded(0, 1) * 255).rounded()) }
        return String(
            format: "#%02x%02x%02x%02x", byte(c.alphaComponent), byte(c.redComponent), byte(c.greenComponent),
            byte(c.blueComponent))
    }
}
extension String {
    var ink: CGColor { NSColor(argb: self).cgColor }
}
extension CGImage {
    var size: CGSize { .init(width: width, height: height) }
    func encoded(_ type: UTType = .png, quality: CGFloat = 0.94) throws -> Data {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw StudioError("设备不支持写入 \(type.identifier)")
        }
        CGImageDestinationAddImage(output, self, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw StudioError("无法编码图片") }
        return data as Data
    }
    func writeImage(to url: URL, format: OutputFormat, quality: CGFloat) throws {
        try Task.checkCancellation()
        if format == .webp {
            try Data().write(to: url, options: .withoutOverwriting)
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            _ = try WebP.encode(self, file: file)
            return
        }
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, format.type.identifier as CFString, 1, nil)
        else { throw StudioError("无法创建图片文件") }
        CGImageDestinationAddImage(output, self, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw StudioError("无法完成图片编码，请检查磁盘空间") }
    }
    func turned(_ turns: Int) throws -> CGImage {
        let n = (turns % 4 + 4) % 4
        if n == 0 { return self }
        let output = n % 2 == 0 ? size : CGSize(width: height, height: width)
        return try Raster.make(output) { c in
            c.translateBy(x: output.width / 2, y: output.height / 2)
            c.rotate(by: CGFloat(n) * (.pi / 2))
            c.picture(self, in: CGRect(center: .zero, size: self.size))
        }
    }
}
extension CGContext {
    func saved(_ draw: () -> Void) {
        saveGState()
        draw()
        restoreGState()
    }
    // The entire editor (including export) uses top-left, positive-down document coordinates.
    func picture(_ image: CGImage, in r: CGRect, flipX: Bool = false, flipY: Bool = false) {
        saved {
            translateBy(x: flipX ? r.maxX : r.minX, y: flipY ? r.minY : r.maxY)
            scaleBy(x: flipX ? -1 : 1, y: flipY ? 1 : -1)
            draw(image, in: CGRect(origin: .zero, size: r.size))
        }
    }
    func fill(_ rect: CGRect, color: CGColor) {
        setFillColor(color)
        fill(rect)
    }
    func paint(_ path: CGPath, fill: CGColor? = nil, stroke: CGColor? = nil, width: CGFloat = 1) {
        if let fill {
            setFillColor(fill)
            addPath(path)
            fillPath()
        }
        if let stroke, width > 0 {
            setLineWidth(width)
            setStrokeColor(stroke)
            addPath(path)
            strokePath()
        }
    }
    func clip(_ path: CGPath) {
        addPath(path)
        clip()
    }
}

enum Raster {
    static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static func context(_ size: CGSize, space: CGColorSpace = rgb) throws -> CGContext {
        guard size.safe,
            let ctx = CGContext(
                data: nil, width: max(1, Int(size.width.rounded())), height: max(1, Int(size.height.rounded())),
                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            throw StudioError("画布尺寸过大，无法分配图像内存。")
        }
        ctx.translateBy(x: 0, y: CGFloat(ctx.height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        return ctx
    }
    static func make(_ size: CGSize, space: CGColorSpace = rgb, draw: (CGContext) throws -> Void) throws -> CGImage {
        let c = try context(size, space: space)
        try draw(c)
        guard let image = c.makeImage() else { throw StudioError("无法生成图片") }
        return image
    }
    static func load(_ url: URL, maximum: Int? = nil) throws -> CGImage {
        try source(url, maximum: maximum).image
    }
    static func source(_ url: URL, maximum: Int? = nil) throws -> SourceImage {
        let input: CGImageSource?
        if url.pathExtension == CompactPNG.suffix {
            let png = try CompactPNG.read(url).png(portable: false)
            input = CGImageSourceCreateWithData(png as CFData, nil)
        } else {
            input = CGImageSourceCreateWithURL(url as CFURL, nil)
        }
        guard let source = input,
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
            CGSize(width: w, height: h).safe
        else { throw StudioError("无法打开图片或图片尺寸过大 · \(url.lastPathComponent)") }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let image: CGImage?
        if orientation != 1 || (maximum ?? Int.max) < max(w, h) {
            image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximum ?? max(w, h),
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        guard let image, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw StudioError("图片解码失败 · \(url.lastPathComponent)")
        }
        let rotated = (5...8).contains(orientation)
        return SourceImage(
            image: image, pixelSize: CGSize(width: rotated ? h : w, height: rotated ? w : h),
            previewOnly: maximum != nil)
    }
}

struct MovieInfo: Equatable {
    let url: URL
    let fps: Double
    let count: Int
    var start: Double = 0
}
struct SourceImage {
    let image: CGImage
    var movie: MovieInfo?
    var pixelSize: CGSize?
    var version: String?
    var previewOnly = false
    var originalSize: CGSize { pixelSize ?? image.size }
}
struct ResourceSet {
    var values: [AssetRef: SourceImage] = [:]
    subscript(_ ref: AssetRef?) -> CGImage? {
        guard let ref else { return nil }
        return values[ref]?.image
    }
    func movie(_ ref: AssetRef?) -> MovieInfo? { ref.flatMap { values[$0]?.movie } }
    mutating func merge(_ other: ResourceSet) { values.merge(other.values) { a, _ in a } }
    func selected(_ document: Artwork) -> ResourceSet {
        let refs = document.refs
        return ResourceSet(values: values.filter { refs.contains($0.key) })
    }
}

final class Filters: @unchecked Sendable {
    static let shared = Filters()
    // Work in sRGB to match the legacy contrast and darkening curves.
    #if DEBUG
        private(set) var mainReadbacks = 0
    #endif
    private let ci = CIContext(options: [
        .workingColorSpace: Raster.rgb, .outputColorSpace: Raster.rgb, .cacheIntermediates: false,
    ])
    // Destination-owned storage prevents long export runs from accumulating
    // purgeable Core Image results. Keep the canvas context independent.
    private let exportCI = CIContext(options: [
        .memoryTarget: 64, .workingColorSpace: Raster.rgb, .outputColorSpace: Raster.rgb, .cacheIntermediates: false,
    ])
    private static let software = CIContext(options: [
        .useSoftwareRenderer: true, .workingColorSpace: Raster.rgb, .outputColorSpace: Raster.rgb,
        .cacheIntermediates: false,
    ])
    private struct Key: Hashable {
        let asset: String
        let recipe: Adjustments
        let maxEdge: Int
        let pixel, blur: CGFloat
    }
    private final class CacheKey: NSObject {
        let value: Key
        init(_ value: Key) { self.value = value }
        override var hash: Int { value.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? CacheKey)?.value == value }
    }
    private let cache = NSCache<CacheKey, CGImage>()
    init() {
        cache.totalCostLimit = 144 * 1024 * 1024
        cache.countLimit = 28
    }
    func clear() {
        cache.removeAllObjects()
        RenderCache.shared.clear()
        ci.clearCaches()
        exportCI.clearCaches()
        Self.software.clearCaches()
    }
    static func process(_ input: CIImage, extent rect: CGRect, recipe a: Adjustments,
                        pixel: CGFloat = 0, blur: CGFloat = 0) -> CIImage {
        var im = a.colorCorrect(input, extent: rect)
        if a.darken > 0 {
            let d = 1 - CGFloat(a.darken) / 100
            im = im.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: d, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: d, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: d, w: 0),
                ])
        }
        let r = CGFloat(a.blur) * 0.00045 * rect.size.short + blur
        if r > 0 { im = im.clampedToExtent().applyingGaussianBlur(sigma: r).cropped(to: rect) }
        if pixel > 0 {
            im = im.clampedToExtent().applyingFilter(
                "CIPixellate", parameters: [kCIInputScaleKey: max(2, pixel)])
        }
        return im
    }

    func image(
        _ image: CGImage, key: String?, recipe a: Adjustments, maxEdge: Int = 0,
        pixel: CGFloat = 0, blur: CGFloat = 0, transient: Bool = false
    ) -> CGImage {
        let scale = maxEdge > 0 ? min(1, CGFloat(maxEdge) / image.size.long) : 1
        if scale == 1 && a == Adjustments() && pixel == 0 && blur == 0 { return image }
        let id = key.map { CacheKey(Key(asset: $0, recipe: a, maxEdge: maxEdge, pixel: pixel, blur: blur)) }
        if let id, let hit = cache.object(forKey: id) { return hit }
        var im = CIImage(cgImage: image)
        if scale < 1 { im = im.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
        let rect = CGRect(
            x: 0, y: 0, width: max(1, im.extent.width.rounded()), height: max(1, im.extent.height.rounded()))
        im = Self.process(im, extent: rect, recipe: a, pixel: pixel * scale, blur: blur * scale)
        let r = CGFloat(a.blur) * 0.00045 * rect.size.short + blur * scale
        #if DEBUG
            if Thread.isMainThread { mainReadbacks += 1 }
        #endif
        if transient, let canvas = try? Raster.context(rect.size), let bytes = canvas.data {
            let output = CIRenderDestination(bitmapData: bytes, width: canvas.width, height: canvas.height,
                                             bytesPerRow: canvas.bytesPerRow, format: .BGRA8)
            output.colorSpace = Raster.rgb
            output.isFlipped = true
            if (try? exportCI.startTask(toRender: im.cropped(to: rect), to: output).waitUntilCompleted()) != nil,
               let rendered = canvas.makeImage() { return rendered }
        }
        guard let out = ci.createCGImage(im, from: rect) ?? Self.software.createCGImage(im, from: rect)
            ?? cpu(image, rect.size, a, pixel * scale, r) else {
            // A redaction must never silently expose its source on a filter failure.
            if pixel > 0 || blur > 0 {
                return
                    (try? Raster.make(.init(width: 1, height: 1)) {
                        $0.fill(CGRect(x: 0, y: 0, width: 1, height: 1), color: "#000000".ink)
                    }) ?? image
            }
            return image
        }
        if let id { cache.setObject(out, forKey: id, cost: out.bytesPerRow * out.height) }
        return out
    }
}

extension Filters {
    // WindowServer-less rendering, GPU resets and machines without a Metal device.
    private func cpu(_ input: CGImage, _ size: CGSize, _ recipe: Adjustments, _ pixel: CGFloat, _ blur: CGFloat)
        -> CGImage?
    {
        let size = pixel > 0 ? size.scaled(1 / max(2, pixel)) : size
        guard let ctx = try? Raster.context(size), let raw = ctx.data else { return nil }
        ctx.picture(input, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.flush()
        let w = ctx.width
        let h = ctx.height
        if recipe.contrast != 0 || recipe.darken != 0 || recipe.saturation != 0 {
            let saturation = 1 + Double(recipe.saturation) / 100
            let contrast = 1 + Double(recipe.contrast) / 100
            let gain = 1 - Double(recipe.darken) / 100
            for y in 0..<h {
                let p = raw.advanced(by: y * ctx.bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for i in stride(from: 0, to: w * 4, by: 4) {
                    let a = Double(p[i + 3])
                    let gray = 0.114 * Double(p[i]) + 0.587 * Double(p[i + 1]) + 0.299 * Double(p[i + 2])
                    for j in i...i + 2 {
                        let value = gray + (Double(p[j]) - gray) * saturation
                        p[j] = UInt8((((value - a / 2) * contrast + a / 2).bounded(0, a) * gain).rounded())
                    }
                }
            }
        }
        if blur > 0 {
            var a = vImage_Buffer(
                data: raw, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: ctx.bytesPerRow)
            let temp = UnsafeMutableRawPointer.allocate(byteCount: ctx.bytesPerRow * h, alignment: 64)
            defer { temp.deallocate() }
            var b = vImage_Buffer(data: temp, height: a.height, width: a.width, rowBytes: a.rowBytes)
            let n = UInt32(max(1, min(min(w, h) / 2, Int(blur.rounded()))) * 2 + 1)
            for _ in 0..<2 {
                guard
                    vImageBoxConvolve_ARGB8888(&a, &b, nil, 0, 0, n, n, nil, vImage_Flags(kvImageEdgeExtend))
                        == kvImageNoError,
                    vImageBoxConvolve_ARGB8888(&b, &a, nil, 0, 0, n, n, nil, vImage_Flags(kvImageEdgeExtend))
                        == kvImageNoError
                else { return nil }
            }
        }
        return ctx.makeImage()
    }
}
