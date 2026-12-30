import CoreImage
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
