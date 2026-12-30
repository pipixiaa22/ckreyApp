import CoreGraphics
import Foundation

enum Benchmark {
    static func run(_ root: URL) throws {
        let store = try AssetStore(root.appendingPathComponent("assets"))
        let input = root.appendingPathComponent("4k.sbe")
        let doc = try Portable.read(input, into: store).publication.cover
        guard let ref = doc.base?.media.image else { throw StudioError("4K 图像缺失") }
        let image = try Raster.load(store.url(ref))
        let bank = ResourceSet(values: [ref: SourceImage(image: image)])
        let region = doc.layers[0].visualBounds.intersection(doc.rect)
        print("4K source, \(doc.layers.count) bubbles, 30 repaints · milliseconds")
        for width: CGFloat in [1280, 2560, 3840] {
            let s = width / 3840
            let ctx = try Raster.context(doc.rect.size.scaled(s))
            ctx.scaleBy(x: s, y: s)
            ctx.interpolationQuality = .medium
            let r = Renderer(doc: doc, sources: bank, scale: s)
            func repaint(_ dirty: Bool) {
                ctx.saved {
                    if dirty {
                        ctx.clip(to: region)
                        ctx.clear(region)
                        r.drawBackground(ctx)
                        for (i, e) in doc.layers.enumerated() where e.visualBounds.intersects(region) {
                            r.drawLayer(e, i, ctx)
                        }
                    } else {
                        ctx.clear(doc.rect)
                        r.draw(ctx)
                    }
                    ctx.flush()
                }
            }
            for dirty in [false, true] {
                repaint(dirty)
                var samples = [Double]()
                for _ in 0..<30 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    repaint(dirty)
                    samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                }
                samples.sort()
                print(
                    String(
                        format: "%.0fpx %@ median %.3f · p95 %.3f · max %.3f", width, dirty ? "region" : "full",
                        (samples[14] + samples[15]) / 2, samples[28], samples[29]))
            }
        }
    }
}
