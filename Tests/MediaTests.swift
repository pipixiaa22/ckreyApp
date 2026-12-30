import AVFoundation
import AppKit
import Foundation
import UniformTypeIdentifiers

extension Checks {
    static func imageChecks(_ root: URL) throws {
        let image = try Raster.make(.init(width: 180, height: 120)) { c in
            c.fill(CGRect(x: 0, y: 0, width: 180, height: 120), color: "#733366cc".ink)
            c.fill(CGRect(x: 0, y: 0, width: 40, height: 50), color: "#ee3322".ink)
        }
        for type: UTType in [.png, .jpeg, .bmp, .gif, .tiff] {
            let destination = root.appendingPathComponent("input." + (type.preferredFilenameExtension ?? "image"))
            try image.encoded(type).write(to: destination)
            let loaded = try Raster.load(destination)
            try check(loaded.size == image.size, "ImageIO " + type.identifier)
        }
        let turned = try image.turned(1)
        try check(turned.width == 120 && turned.height == 180)
        let rep = NSBitmapImageRep(cgImage: turned)
        try check((rep.colorAt(x: 110, y: 10)?.redComponent ?? 0) > 0.8)
        let url = root.appendingPathComponent("transparent.webp")
        try WebP.encode(image).write(to: url)
        let webp = try Raster.load(url)
        try check(webp.size == image.size)
        let pixel = NSBitmapImageRep(cgImage: webp).colorAt(x: 100, y: 80)
        try check(abs((pixel?.alphaComponent ?? 0) - 115 / 255) < 0.02)
        let filtered = Filters.shared.image(
            image, key: nil, recipe: Adjustments(darken: 55, blur: 32, saturation: -100))
        let color = NSBitmapImageRep(cgImage: filtered).colorAt(x: 10, y: 10)
        try check((color?.redComponent ?? 1) < 0.46)
        try check(abs((color?.redComponent ?? 1) - (color?.blueComponent ?? 0)) < 0.02)
        var d = Artwork()
        d.rect = CGRect(origin: .zero, size: image.size)
        var b = Balloon.make(style: "caption", canvas: d.rect)
        b.text = "测试"
        d.layers = [Element(.bubble(b), at: d.rect.center)]
        var text = Balloon.make(style: "text", canvas: d.rect)
        text.layoutOptions = nil  // Exercise the original Qt fit_display path.
        text.setText("今天在公园里，遇到一位好久没有见面的老朋友。")
        Lettering.reflow(&text, canvas: d.rect)
        try check(text.rect.height > 10 && text.rect.height <= d.rect.height * 0.92)
        text.fit_mode = true
        Lettering.reflow(&text, canvas: d.rect)
        try check(!text.fit_display.isEmpty && text.fit_display.map(\.text).joined() == text.text)
        let renderer = Renderer(doc: d, sources: .init())
        for i in 0...5 {
            var design = FrameDesign(style: i)
            design.caption = "一张照片"
            design.twoTone = true
            for keep in [true, false] {
                design.keepSize = keep
                let frame = try design.render(renderer)
                try check(frame.size == design.outputSize(image.size))
                try check(!keep || frame.size == image.size)
            }
        }
        print("✓ Crop rotation, WebP alpha, grayscale, Gaussian blur and six export frames")
    }
    static func video(_ root: URL) async throws {
        let url = root.appendingPathComponent("test.mp4")
        guard FileManager.default.fileExists(atPath: url.path) else {
            print("Video fixture unavailable")
            return
        }
        let library = try Library(root: root.appendingPathComponent("video"))
        for ext in movieExtensions where ext != "mp4" {
            let file = root.appendingPathComponent("test." + ext)
            if !FileManager.default.fileExists(atPath: file.path) { continue }
            let decoded = try await MediaImport.load(file, into: library.assets)
            guard let original = decoded.media.video else { throw StudioError("missing original " + ext) }
            try check(original.asset.hasSuffix("." + ext))
            try check(try Data(contentsOf: file) == Data(contentsOf: library.assets.url(original)))
            try check(decoded.source.image.width == 320 && decoded.source.image.height == 180)
            print("✓ \(ext) decode and byte-preserving storage")
        }
        let item = try await MediaImport.load(url, into: library.assets)
        guard let info = item.source.movie, let ref = item.media.video else {
            throw StudioError("missing movie metadata")
        }
        try check(info.count == 48 && abs(info.fps - 24) < 0.01)
        var bank = ResourceSet()
        bank.values[ref] = item.source
        var edits = item.media
        edits.trim = [3, 44]
        edits.cuts = [[10, 13], [12, 16], [22, 24]]
        edits.reverse = true
        edits.speed = 50
        let timeline = Timeline(edits, info)
        try check(timeline.count == 32 && timeline.source(0) == 44 && timeline.source(31) == 3)
        try check(timeline.source(20) == 21 && timeline.source(25) == 9)
        var doc = Artwork()
        doc.base = Element(.media(edits))
        doc.fitMedia()
        var b = Balloon.make(style: "info", canvas: doc.rect)
        b.layoutOptions = nil  // This archive is also read by the original Qt editor.
        b.text = "原生验证"
        doc.layers = [Element(.bubble(b), at: doc.rect.center, z: 110)]
        let file = root.appendingPathComponent("roundtrip/video.sbe")
        try Portable(name: "视频", document: doc).write(file, from: library.assets)
        let archive = try Portable.read(file, into: library.assets)
        try check(doc == archive.publication.cover)
        let reopened = try await MediaImport.open(archive.publication, store: library.assets)
        try check(reopened.movie(ref)?.count == 48)
        for test in ["reverse", "muted", "dual", "normal", "overlay"] {
            var d = doc
            if test == "muted" { d.base?.media.muted = true }
            if test == "normal" { d.base?.media.reverse = false }
            if test == "dual" {
                d.dual = Dual()
                d.dual?.right = Element(.media(item.media))
                d.fitMedia()
            }
            if test == "overlay" {
                var overlay = item.media
                overlay.size = overlay.size.scaled(0.35)
                d.layers.append(Element(.media(overlay), at: CGPoint(x: 10, y: 10)))
            }
            let output = root.appendingPathComponent(test + ".mp4")
            let start = Date()
            try await MovieExport.write(Renderer(doc: d, sources: bank), style: .init(), to: output) { _ in }
            let result = AVURLAsset(url: output)
            let seconds = try await result.load(.duration).seconds
            let audio = try await result.loadTracks(withMediaType: .audio)
            let video = try await result.loadTracks(withMediaType: .video)
            try check(!video.isEmpty && audio.isEmpty == (test == "muted"), test)
            try check(abs(seconds - timeline.duration) < 0.11, test)
            let size = try await video[0].load(.naturalSize)
            try check(size == d.rect.size, test)
            print(
                "✓ \(test) · \(size) · \(seconds)s, \(audio.count) audio track · \(Date().timeIntervalSince(start))s encoding"
            )
        }
    }
}
