import AppKit
import Foundation

extension Checks {
    static func smartStorage(_ dir: URL) async throws {
        let fm = FileManager.default
        let root = dir.appendingPathComponent("smart")
        let lib = try Library(root: root)
        let a = Project(name: "原稿"), b = Project(name: "共享图片")
        let size = CGSize(width: 540, height: 384)
        func fixture(_ offset: Int) throws -> Data {
            let image = try Raster.make(size) { c in
                let bytes = c.data!.assumingMemoryBound(to: UInt8.self)
                for y in 0..<c.height {
                    for x in 0..<c.width {
                        let i = y * c.bytesPerRow + x * 4
                        bytes[i] = UInt8((x * y + offset) % 43)
                        bytes[i+1] = UInt8(y % 180)
                        bytes[i+2] = UInt8(x % 180)
                        bytes[i+3] = (x + y) % 7 == 0 ? 200 : 255
                    }
                }
            }
            return try image.encoded()
        }
        func artwork(_ ref: AssetRef, _ title: String) -> Artwork {
            var art = Artwork()
            art.pageTitle = title
            art.base = Element(.media(Media(size: size, image: ref)), z: -1)
            art.fitMedia()
            return art
        }
        let png = try fixture(0), other = try fixture(1)
        let ref = try lib.assets.putPNG(png), old = try lib.assets.putPNG(other)
        let raw = try lib.assets.url(ref), historyPath = try lib.assets.url(old)
        let originalPixels = try Raster.load(raw).encoded()
        let originalHistory = try Raster.load(historyPath).encoded()
        let thumb = Data(repeating: 38, count: 32123)
        let original = artwork(ref, "本页")
        let date = Date(timeIntervalSinceNow: -40 * 86400)
        let first = try lib.save(a, publication: Publication(artwork(old, "旧图")), thumbnail: thumb, kind: "manual", now: date)
        let second = try lib.save(a, publication: Publication(original), thumbnail: thumb, kind: "auto", now: date)
        _ = try lib.save(b, publication: Publication(original), thumbnail: thumb, kind: "manual", now: date)
        var auto = StorageRules(scope: .automatic)
        auto.recent[a.id] = Date().timeIntervalSince1970
        try check(try lib.optimize(auto).saved == 0, "最近打开的项目和共享图片应受保护")
        var manual = StorageRules(scope: .project(a.id), history: false)
        try check(try lib.optimize(manual).saved == 0)
        manual.history = true
        let preview = try lib.optimize(manual, previewOnly: true)
        try check(preview.images == 1 && preview.thumbnails == thumb.count && preview.failed == 0)
        try check(try Data(contentsOf: historyPath) == other && lib.storageIndex().projects.allSatisfy { $0.saved == 0 })
        let cancellation = Task.detached {
            try lib.optimize(StorageRules(scope: .all)) { done, _ in
                if done == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await cancellation.value
            throw StudioError("取消不应完成优化")
        } catch is CancellationError {}
        try check(try Data(contentsOf: historyPath) == other && Data(contentsOf: raw) == png)
        let collision = historyPath.appendingPathExtension(CompactPNG.suffix)
        try Data([9, 2, 4]).write(to: collision)
        try check(try lib.optimize(manual).failed == 1 && Data(contentsOf: historyPath) == other)
        try check(try Data(contentsOf: collision) == Data([9, 2, 4]))
        try fm.removeItem(at: collision)
        let done = try lib.optimize(manual)
        try check(done.pixels == preview.pixels && done.failed == 0 && fm.fileExists(atPath: raw.path))
        try check(!fm.fileExists(atPath: historyPath.path))
        try check(try lib.thumbnail(first) == thumb && lib.thumbnail(second) == thumb)
        let next = try lib.save(a, publication: Publication(artwork(ref, "改名")), thumbnail: Data([2,3]),
                                kind: "auto", previousAuto: second, now: date.addingTimeInterval(1))
        try check(try next == second && lib.thumbnail(first) == thumb && lib.thumbnail(second) == Data([2,3]))
        var pinned = StorageRules(scope: .all)
        pinned.protected = [b.id]
        try check(try lib.optimize(pinned).images == 0)
        // A crash after publishing a candidate leaves both files. Prefer
        // the PNG until a new run has checked the compact file again.
        let cold = raw.appendingPathExtension(CompactPNG.suffix)
        guard let packed = try CompactPNG.pack(png, as: ref.asset) else { throw StudioError("测试图未缩小") }
        try packed.write(to: cold)
        try check(try lib.assets.url(ref) == raw)
        try check(try lib.optimize(StorageRules(scope: .automatic)).images == 1)
        try check(try lib.assets.url(ref) == cold && lib.optimize(StorageRules(scope: .all)).saved == 0)
        let reopened = try Library(root: root)
        let restored = try reopened.load(a.id, version: first)
        try check(try restored.cover.base?.ref == old && reopened.history(a.id).count == 2)
        let sources = try await MediaImport.open(restored, store: reopened.assets)
        try check(try sources[old]?.size == size && sources[old]?.encoded() == originalHistory)
        let report = try StorageReport.measure(reopened, bundle: dir.appendingPathComponent("mock"),
                                               support: dir, caches: dir)
        try check(!report.incomplete && report.unassigned == 0 && report.saved == done.pixels + Int64(png.count - packed.count))
        let destination = dir.appendingPathComponent("storage-transfer")
        let copy = try reopened.preparedLibrary(at: reopened.location(for: destination))
        try check(try copy.load(a.id, version: first).cover == restored.cover && copy.thumbnail(first) == thumb)
        let src = try await MediaImport.open(copy.load(b.id), store: copy.assets)
        try check(try src[ref]?.encoded() == originalPixels)
        let previewPage = try await PageResourceProvider(store: copy.assets)
            .resources(for: restored.pages[0], number: 1, purpose: .thumbnail)
        try check(previewPage.values[old]?.originalSize == size && previewPage[old]!.size.long <= 256)
        var book = Publication(pages: [PublicationPage(original), PublicationPage(restored.cover)])
        var inset = Balloon.make(style: "oval", canvas: original.rect)
        inset.inset = old
        book.pages[0].artwork.layers = [Element(.bubble(inset), at: original.rect.center)]
        var page = Page(manga: true)
        page.rebuild()
        page.panels[0].image = ref
        book.pages[1].artwork.updatePage(page)
        let output = dir.appendingPathComponent("smart.sbe")
        try Portable(name: a.name, publication: book).write(output, from: copy.assets)
        let dest = try AssetStore(dir.appendingPathComponent("legacy-png"))
        let portable = try Portable.read(output, into: dest).publication
        try check(portable.pages.count == 2 && portable.refs.count == 2)
        for item in portable.refs {
            let data = try Data(contentsOf: dest.url(item))
            try check(data.starts(with: [137,80,78,71]) && CompactPNG.name(data) == item.asset)
        }
        for i in book.pages.indices {
            let before = try await PageResourceProvider(store: copy.assets).renderer(book.pages[i], number:i+1, playhead:nil, preview:false)
            let after = try await PageResourceProvider(store: dest).renderer(portable.pages[i], number:i+1, playhead:nil, preview:false)
            try check(try before.image().encoded() == after.image().encoded())
        }
        var corrupt = packed
        corrupt[corrupt.count - 1] ^= 1
        try corrupt.write(to: cold, options: .atomic)
        try check((try? Raster.load(cold)) == nil)
        try packed.write(to: cold, options: .atomic)
        try reopened.delete(a.id)
        try check(fm.fileExists(atPath: cold.path))
        try reopened.delete(b.id)
        try check(!fm.fileExists(atPath: cold.path))
        print("✓ 智能存储 · 无损像素、预估、冷热保护、共享、版本预览、异常中断、校验、复制、分格和气泡 .sbe 导出及回收")
    }
}
