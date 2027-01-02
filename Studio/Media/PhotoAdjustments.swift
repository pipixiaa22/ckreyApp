import AppKit
import Metal
import QuartzCore
import CoreImage
import Accelerate
import Foundation

struct InputLevels: Codable, Hashable {
    enum Handle: String, CaseIterable { case black = "黑场", mid = "中间调", white = "白场" }

    var black = 0, mid = 128, white = 255
    var valid: Bool { black >= 0 && black < mid && mid < white && white <= 255 }
    var power: Double {
        if mid == (black + white + 1) / 2 { return 1 }
        let position = Double(mid - black) / Double(white - black)
        return (log(0.5) / log(position)).bounded(0.1, 10)
    }

    subscript(_ handle: Handle) -> Int {
        switch handle {
        case .black: black
        case .mid: mid
        case .white: white
        }
    }

    // Moving an endpoint preserves the relative position of the gray handle.
    // One code value on either side always remains available for gamma.
    func moving(_ handle: Handle, to newValue: Int) -> Self {
        var next = self
        switch handle {
        case .black: next.black = newValue.bounded(0, white - 2)
        case .white: next.white = newValue.bounded(black + 2, 255)
        case .mid:
            next.mid = newValue.bounded(black + 1, white - 1)
            return next
        }
        let position = power == 1 ? 0.5 : Double(mid - black) / Double(white - black)
        let offset = Int((position * Double(next.white - next.black)).rounded())
        next.mid = (next.black + offset).bounded(next.black + 1, next.white - 1)
        return next
    }
}

struct PhotoHistogram {
    var rgb = Array(repeating: [Int](repeating: 0, count: 256), count: 3)
    var luminance = [Int](repeating: 0, count: 256)

    init(_ image: CGImage) {
        let factor = min(1, 320 / image.size.long)
        guard let context = try? Raster.context(image.size.scaled(factor)), let data = context.data else { return }
        context.picture(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.flush()
        // The drawing context is premultiplied BGRA. With full coverage,
        // Accelerate counts the channels and computes the same rounded luma.
        var pixels = vImage_Buffer(data: data, height: vImagePixelCount(context.height),
                                   width: vImagePixelCount(context.width), rowBytes: context.bytesPerRow)
        var bins = [vImagePixelCount](repeating: 0, count: 1024)
        let status = bins.withUnsafeMutableBufferPointer { values in
            var addresses = (0..<4).map { values.baseAddress?.advanced(by: $0 * 256) }
            return vImageHistogramCalculation_ARGB8888(&pixels, &addresses, vImage_Flags(kvImageNoFlags))
        }
        if status == kvImageNoError, bins[1023] == context.width * context.height {
            var mono = [UInt8](repeating: 0, count: context.width * context.height)
            var luma = [vImagePixelCount](repeating: 0, count: 256)
            let ok = mono.withUnsafeMutableBytes { raw -> Bool in
                var gray = vImage_Buffer(data: raw.baseAddress, height: pixels.height, width: pixels.width, rowBytes: context.width)
                let matrix: [Int16] = [19, 183, 54, 0]
                return vImageMatrixMultiply_ARGB8888ToPlanar8(&pixels, &gray, matrix, 256, nil, 128, 0) == kvImageNoError
                    && vImageHistogramCalculation_Planar8(&gray, &luma, 0) == kvImageNoError
            }
            if ok {
                for i in 0..<256 {
                    for c in 0..<3 { rgb[c][i] = 255 * Int(bins[(2 - c) * 256 + i]) }
                    luminance[i] = 255 * Int(luma[i])
                }
                return
            }
        }
        // Transparent assets must retain alpha-weighted straight RGB.
        for y in 0..<context.height {
            let row = data.advanced(by: y * context.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: context.width * 4, by: 4) {
                let alpha = Int(row[x + 3])
                guard alpha > 0 else { continue }
                func channel(_ i: Int) -> Int { min(255, (Int(row[x + i]) * 255 + alpha / 2) / alpha) }
                let r = channel(2), g = channel(1), b = channel(0)
                rgb[0][r] += alpha
                rgb[1][g] += alpha
                rgb[2][b] += alpha
                luminance[(54 * r + 183 * g + 19 * b + 128) >> 8] += alpha
            }
        }
    }

    // Trim isolated extremes. The source (not the last adjusted preview)
    // determines the endpoints, so repeated auto-levels never compound.
    var automatic: InputLevels? {
        let total = luminance.reduce(0, +)
        guard total > 0 else { return nil }
        func percentile(_ fraction: Double) -> Int {
            let threshold = max(1, Int(ceil(fraction * Double(total))))
            var count = 0
            for (i, value) in luminance.enumerated() {
                count += value
                if count >= threshold { return i }
            }
            return 255
        }
        let low = percentile(0.005), high = percentile(0.995)
        guard high - low >= 8 else { return nil }
        let center = Double(low + high) / 2
        let bias = (Double(percentile(0.5)) - center) * 0.35
        return InputLevels(black: low, mid: Int((center + bias).rounded()), white: high)
    }
}

extension Adjustments {
    // Two independent chromatic axes. The inverse is used by the neutral-gray
    // sampler so its results can be refined with the same two sliders.
    var balanceGains: (CGFloat, CGFloat, CGFloat) {
        let warm = Double(temperature) / 80
        let magenta = Double(tint) / 80
        let red = exp2(warm + magenta / 3)
        let green = exp2(-2 * magenta / 3)
        let blue = exp2(-warm + magenta / 3)
        let norm = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return (red / norm, green / norm, blue / norm)
    }

    mutating func neutralize(red: Double, green: Double, blue: Double) {
        let r = max(1.0 / 255, red), g = max(1.0 / 255, green), b = max(1.0 / 255, blue)
        temperature = Int((40 * log2(b / r)).rounded()).bounded(-100, 100)
        tint = Int((80 * log2(g / sqrt(r * b))).rounded()).bounded(-100, 100)
    }

    func colorCorrect(_ input: CIImage, extent: CGRect) -> CIImage {
        var image = input
        if temperature != 0 || tint != 0 {
            let (r, g, b) = balanceGains
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
            ])
        }
        if exposure != 0 {
            // The shared context uses sRGB for legacy documents. EV is defined
            // in linear light, so a stop must double light, not sRGB code values.
            image = image.applyingFilter("CISRGBToneCurveToLinear")
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: Double(exposure) / 10])
                .applyingFilter("CILinearToSRGBToneCurve")
        }
        if levels != InputLevels() {
            let scale = 255 / CGFloat(levels.white - levels.black)
            let offset = -CGFloat(levels.black) * scale / 255
            image = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0),
                "inputBiasVector": CIVector(x: offset, y: offset, z: offset, w: 0),
            ]).applyingFilter("CIColorClamp")
            if levels.power != 1 {
                image = image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": levels.power])
            }
        }
        if highlights != 0 || shadows != 0 {
            image = image.clampedToExtent().applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 - CGFloat(highlights) / 100,
                "inputShadowAmount": CGFloat(shadows) / 100,
                kCIInputRadiusKey: max(1, extent.size.short * 0.004),
            ]).cropped(to: extent)
        }
        if contrast != 0 || saturation != 0 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1 + CGFloat(saturation) / 100,
                kCIInputContrastKey: 1 + CGFloat(contrast) / 100,
            ]).applyingFilter("CIColorClamp")
        }
        if sepia != 0 {
            image = image.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: CGFloat(sepia) / 100])
        }
        if sharpness > 0 {
            image = image.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: max(1, extent.size.short * 0.0015),
                kCIInputIntensityKey: CGFloat(sharpness) / 55,
            ]).cropped(to: extent)
        } else if sharpness < 0 {
            let sigma = max(1, extent.size.short * 0.0025) * CGFloat(-sharpness) / 100
            image = image.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent)
        }
        return image
    }
}

extension Artwork {
    /// Map canvas coordinates back through exactly the transforms used by
    /// Renderer. Sample the selected source, never an annotation or handle.
    func sourcePixel(at point: CGPoint, for target: Selection, size: CGSize) -> CGPoint? {
        guard rect.contains(point), size.short >= 1 else { return nil }
        let local: CGPoint
        let bounds: CGRect
        var flipX = false, flipY = false
        if case .panel(let index) = target {
            guard let page, page.panels.indices.contains(index), page.panels[index].image != nil,
                page.path(index).contains(point) else { return nil }
            bounds = page.panels[index].target(size)
            local = point
        } else {
            guard let element = element(target), case .media(let media) = element.content,
                media.image != nil, element.pose.visible, element.pose.opacity > 0 else { return nil }
            let transform = element.pose.transform
            guard abs(transform.a * transform.d - transform.b * transform.c) > 1e-12 else { return nil }
            local = point.applying(transform.inverted())
            bounds = element.localRect
            flipX = media.flip_h
            flipY = media.flip_v
        }
        guard !bounds.isEmpty, bounds.contains(local) else { return nil }
        let x = floor((local.x - bounds.minX) / bounds.width * size.width).bounded(0, size.width - 1)
        let y = floor((local.y - bounds.minY) / bounds.height * size.height).bounded(0, size.height - 1)
        return CGPoint(x: flipX ? size.width - 1 - x : x, y: flipY ? size.height - 1 - y : y)
    }
}

extension Studio {
    func beginWhiteBalance() {
        guard adjusted != nil, inspector == .photo else { return }
        canvas?.focus()
        samplingWhite = true
    }

    @discardableResult
    func sampleWhite(at point: CGPoint) -> Bool {
        guard samplingWhite, var recipe = adjusted, let image = sources[currentPanel?.image ?? current?.ref],
            let pixel = doc.sourcePixel(at: point, for: selection, size: image.size),
            let crop = image.cropping(to: CGRect(origin: pixel, size: CGSize(width: 1, height: 1))),
            let context = try? Raster.context(crop.size), let data = context.data else { return false }
        context.picture(crop, in: CGRect(origin: .zero, size: crop.size))
        context.flush()
        let rgba = data.assumingMemoryBound(to: UInt8.self)
        let alpha = Double(rgba[3])
        guard alpha >= 8, max(rgba[0], rgba[1], rgba[2]) > 0 else { return false }
        recipe.neutralize(red: Double(rgba[2]) / alpha, green: Double(rgba[1]) / alpha, blue: Double(rgba[0]) / alpha)
        samplingWhite = false
        adjust(recipe)
        return true
    }
}


/// The worker owns the private texture and Core Image context. Submit only
/// the latest recipe, never wait on the main thread for a drawable or GPU.
private final class PhotoPipeline: @unchecked Sendable {
    let device: MTLDevice
    // Configured once by the view before submission. The worker's only
    // interaction with the layer is CAMetalLayer's drawable acquisition.
    let output = CAMetalLayer()
    private let commands: MTLCommandQueue
    private let queue = DispatchQueue(label: "manga.photo.preview", qos: .userInitiated)
    private let lock = NSLock()
    private var generation = 0
    private var source: CIImage?
    private lazy var context = CIContext(mtlCommandQueue: commands, options: [
        .workingColorSpace: Raster.rgb, .outputColorSpace: Raster.rgb, .cacheIntermediates: false
    ])

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commands = commands
    }

    func invalidate() {
        lock.withLock { generation += 1 }
        queue.async { [weak self] in self?.source = nil }
    }

    func render(_ input: CGImage, _ recipe: Adjustments,
                finished: @escaping @MainActor @Sendable (Bool) -> Void) {
        let ticket = lock.withLock { generation += 1; return generation }
        queue.async { [weak self] in
            guard let self, self.lock.withLock({ self.generation == ticket }) else { return }
            autoreleasepool {
                guard let buffer = self.commands.makeCommandBuffer(), let drawable = self.output.nextDrawable() else {
                    Task { @MainActor in finished(false) }
                    return
                }
                let w = drawable.texture.width, h = drawable.texture.height
                let rect = CGRect(x: 0, y: 0, width: w, height: h)
                if self.source == nil {
                    let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                        width: w, height: h, mipmapped: false)
                    spec.storageMode = .private
                    spec.usage = [.shaderRead, .shaderWrite, .renderTarget]
                    guard let tex = self.device.makeTexture(descriptor: spec) else {
                        Task { @MainActor in finished(false) }
                        return
                    }
                    let image = CIImage(cgImage: input).transformed(by:
                        CGAffineTransform(scaleX: rect.width / input.size.width, y: rect.height / input.size.height))
                    self.context.render(image, to: tex, commandBuffer: buffer, bounds: rect, colorSpace: Raster.rgb)
                    self.source = CIImage(mtlTexture: tex, options: [.colorSpace: Raster.rgb])
                }
                guard let source = self.source else {
                    Task { @MainActor in finished(false) }
                    return
                }
                let result = Filters.process(source, extent: rect, recipe: recipe).oriented(.downMirrored)
                self.context.render(result, to: drawable.texture, commandBuffer: buffer, bounds: rect, colorSpace: Raster.rgb)
                buffer.present(drawable)
                buffer.addCompletedHandler { command in
                    let ok = command.status == .completed
                    Task { @MainActor in finished(ok) }
                }
                buffer.commit()
            }
        }
    }
}

/// Three planes preserve occlusion. The two static bands are built only
/// once on a worker; the middle one is displayed directly by Core Animation.
@MainActor final class PhotoPreview: NSView {
    private var metal: CAMetalLayer { pipeline.output }
    private let pipeline: PhotoPipeline
    private let input: CGImage
    private var ready = false
    private var scheduled: Adjustments?
    private var setup: Task<Void, Never>?
    private final class PressureObservation {
        var token: NSObjectProtocol?
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }
    private let pressure = PressureObservation()
    private(set) var presented = 0
    let target: Selection
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init?(canvas: StudioCanvas, target: Selection) {
        let studio = canvas.studio
        let art = studio.currentPage.artwork
        let store = studio.library.assets.decoded
        let area = canvas.artwork.intersection(canvas.bounds)
        guard !area.isEmpty, store.canPrefetch, art.videos.isEmpty, let pipeline = PhotoPipeline() else { return nil }
        self.pipeline = pipeline
        self.target = target
        let retina = canvas.window?.backingScaleFactor ?? 2
        let zoom = canvas.scale, origin = canvas.origin - area.origin
        let screen = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: zoom, y: zoom)
        let pixels = area.size.scaled(retina)
        guard pixels.width * pixels.height <= 10_000_000 else { return nil }
        let placement: CGAffineTransform
        let size: CGSize
        var lower = art
        var first = 0
        var panelPath: CGPath?
        var border: (CGColor, CGFloat)?
        var opacity: CGFloat = 1
        switch target {
        case .panel(let i):
            guard let page = art.page, page.panels.indices.contains(i), let ref = page.panels[i].image,
                  let source = studio.sources.values[ref] else { return nil }
            input = source.image
            var t = screen
            panelPath = page.path(i).copy(using: &t)
            border = (page.style.border_color.ink, zoom * (page.split ? CGFloat(page.layout.split_border) : page.style.border_width))
            let r = page.panels[i].target(source.originalSize)
            placement = screen.translatedBy(x: r.minX, y: r.minY)
            size = r.size
            if page.panels[i].crop[0] >= 0.9999 || page.style.image_background != "blur" {
                lower.page?.panels[i].image = nil
            }
        case .base, .right, .layer:
            guard var element = art.element(target), element.pose.visible, let ref = element.media.image,
                  let image = studio.sources[ref] else { return nil }
            input = image
            size = element.media.size
            opacity = element.pose.opacity
            var transform = element.pose.transform.concatenating(screen)
            if element.media.flip_h { transform = transform.translatedBy(x: size.width, y: 0).scaledBy(x: -1, y: 1) }
            if element.media.flip_v { transform = transform.translatedBy(x: 0, y: size.height).scaledBy(x: 1, y: -1) }
            placement = transform
            element.pose.visible = false
            lower.replace(element)
            if case .layer = target, let i = art.layers.firstIndex(where: { $0.id == element.id }) { first = i + 1 }
        default: return nil
        }
        super.init(frame: area)
        wantsLayer = true
        setAccessibilityElement(false)
        guard let host = layer else { return nil }
        host.masksToBounds = true
        let back = CALayer(), front = CALayer(), clip = CALayer()
        for plane in [back, clip, front] {
            plane.frame = bounds
            plane.contentsScale = retina
            host.addSublayer(plane)
        }
        if let path = panelPath, let (color, width) = border {
            let mask = CAShapeLayer()
            mask.frame = bounds
            mask.path = path
            clip.mask = mask
            let line = CAShapeLayer()
            line.frame = bounds
            line.path = path
            line.lineWidth = width * 2
            line.fillColor = nil
            line.strokeColor = color
            clip.addSublayer(line)
        }
        metal.device = pipeline.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = Raster.rgb
        metal.framebufferOnly = false
        metal.isOpaque = false
        metal.opacity = Float(opacity)
        metal.anchorPoint = .zero
        metal.position = .zero
        metal.bounds = CGRect(origin: .zero, size: size)
        metal.setAffineTransform(placement)
        let span = CGRect(origin: .zero, size: size).applying(placement).size.long
        let factor = min(1, min(4096, span * retina) / input.size.long)
        metal.drawableSize = CGSize(width: max(1, (CGFloat(input.width) * factor).rounded()),
                                    height: max(1, (CGFloat(input.height) * factor).rounded()))
        clip.insertSublayer(metal, at: 0)
        host.opacity = 0
        let bank = studio.sources
        let edge = Int((canvas.artwork.size.long * retina).bounded(512, 4096))
        let task = Task.detached(priority: .userInitiated) { [lower, first] in
            let base = Renderer(doc: lower, sources: bank, previewEdge: edge, scale: zoom * retina)
            let full = Renderer(doc: art, sources: bank, previewEdge: edge, scale: zoom * retina)
            let under = try Raster.make(pixels) { c in
                c.fill(CGRect(origin: .zero, size: pixels), color: NSColor.white.cgColor)
                c.scaleBy(x: retina, y: retina)
                c.concatenate(screen)
                base.drawBackground(c, includeCaptions: first > 0)
                for i in 0..<first where lower.layers[i].pose.visible { base.drawLayer(lower.layers[i], i, c) }
            }
            try Task.checkCancellation()
            let over = try Raster.make(pixels) { c in
                c.scaleBy(x: retina, y: retina)
                c.concatenate(screen)
                if first == 0 { full.drawMeme(c) }
                for i in first..<art.layers.count where art.layers[i].pose.visible { full.drawLayer(art.layers[i], i, c) }
            }
            return (under, over)
        }
        setup = Task { [weak self] in
            let result = try? await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard let self, !Task.isCancelled else { return }
            guard let result else {
                (self.superview as? StudioCanvas)?.discardPhoto(self)
                return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            back.contents = result.0
            front.contents = result.1
            self.ready = true
            if self.presented > 0 { self.layer?.opacity = 1 }
            CATransaction.commit()
        }
        pressure.token = NotificationCenter.default.addObserver(forName: ImageMemory.purge, object: nil, queue: .main) {
            [weak self, weak canvas] note in
            guard note.object as? ImageMemory === store else { return }
            MainActor.assumeIsolated {
                if let self { canvas?.discardPhoto(self) }
            }
        }
    }
    required init?(coder: NSCoder) { nil }

    func update(_ recipe: Adjustments) {
        guard scheduled != recipe else { return }
        scheduled = recipe
        pipeline.render(input, recipe) { [weak self] ok in
            guard let self, let canvas = self.superview as? StudioCanvas else { return }
            guard ok else { canvas.discardPhoto(self); return }
            self.presented += 1
            if self.ready && self.layer?.opacity == 0 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.layer?.opacity = 1
                CATransaction.commit()
            }
        }
    }
    func close() {
        setup?.cancel()
        pipeline.invalidate()
        removeFromSuperview()
    }
}
