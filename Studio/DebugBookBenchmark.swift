#if DEBUG
    import AppKit

    // Enabled only in isolated UI tests. Build with Release optimisation and
    // SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG for the two versions under test.
    extension DebugTour {
        static func bookBenchmark(_ scenario: String, _ window: NSWindow, _ studio: Studio) async throws {
            let root = studio.library.root
            let fm = FileManager.default
            if scenario == "prepare" {
                let folder = URL(
                    fileURLWithPath: ProcessInfo.processInfo.environment["MANGA_BENCH_PHOTOS"]
                        ?? "/Library/Application Support/com.apple.idleassetsd/snapshots")
                let photos = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    .filter { imageExtensions.contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
                guard photos.count >= 31 else { throw StudioError("基准需要 31 张不同照片") }
                let store = try AssetStore(root.appendingPathComponent("fixtures"))
                let size = CGSize(width: 3840, height: 2160)
                for kind in ["solid", "photo"] {
                    var pages = [PublicationPage]()
                    for i in 0..<31 {
                        try autoreleasepool {
                            let image = try Raster.make(size) { context in
                                let box = CGRect(origin: .zero, size: size)
                                if kind == "photo" {
                                    let photo = try Raster.load(photos[i])
                                    context.picture(
                                        photo,
                                        in: CGRect(center: box.center, size: photo.size.scaled(photo.size.cover(size))))
                                } else {
                                    context.fill(box, color: String(format: "#%06x", (i + 1) * 927731 % 0xffffff).ink)
                                }
                            }
                            let input = try MediaImport.prepare(image, name: "\(kind)-\(i).png", store: store)
                            pages.append(PublicationPage(input))
                        }
                    }
                    let book = Publication(pages: pages)
                    guard book.refs.count == 31 else { throw StudioError("样本重复") }
                    try book.encoded().write(to: root.appendingPathComponent(kind + ".json"))
                }
                return
            }
            let solid = scenario.hasPrefix("solid")
            let url = root.appendingPathComponent((solid ? "solid" : "photo") + ".json")
            var book = try Publication.decode(Data(contentsOf: url))
            if scenario == "solid3" { book.pages.removeLast(28) }
            if scenario == "mixed31" {
                for i in book.pages.indices {
                    book.pages[i].artwork.base?.media.adjustments = Adjustments(
                        contrast: 12, saturation: 20, exposure: 2)
                    var mask = MaskEffect()
                    mask.frame = book.pages[i].artwork.rect
                    mask.rect = CGRect(center: .zero, size: CGSize(width: 750, height: 460))
                    mask.mode = i.isMultiple(of: 2) ? "blur" : "pixelate"
                    book.pages[i].artwork.layers = [Element(.redaction(mask), at: mask.frame.center)]
                }
            }
            let item = Project(name: scenario)
            try studio.library.save(item, publication: book, thumbnail: Data(), kind: "manual")
            studio.loadCatalog()
            await studio.waitForCatalog()
            try await Task.sleep(for: .milliseconds(600))
            func peak() -> Double {
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                return Double(usage.ru_maxrss) / 1_048_576
            }
            @MainActor func presented(_ index: Int) async throws -> Double {
                let start = CACurrentMediaTime()
                if studio.editing { studio.goToPage(index) } else { studio.open(item) }
                repeat {
                    try await Task.sleep(for: .milliseconds(3))
                    if let message = studio.warning { throw StudioError(message) }
                    if CACurrentMediaTime() - start > 45 { throw StudioError("等待画面超时") }
                } while studio.busy != nil || studio.canvas?.window == nil || studio.pageIndex != index
                    || studio.sources[book.pages[index].artwork.base?.ref] == nil
                window.displayIfNeeded()
                CATransaction.flush()
                guard studio.currentPage == book.pages[index] else { throw StudioError("显示页错误") }
                return (CACurrentMediaTime() - start) * 1000
            }
            let first = try await presented(0)
            try await Task.sleep(for: .milliseconds(500))
            var times = [Double]()
            let route = Array(1..<book.pages.count) + Array((0..<book.pages.count - 1).reversed())
            for _ in 0..<(book.pages.count == 3 ? 6 : 1) {
                for i in route {
                    times.append(try await presented(i))
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            let browsing = peak()
            let saveStart = CACurrentMediaTime()
            guard await studio.save() else { throw StudioError(studio.warning ?? "保存失败") }
            let save = (CACurrentMediaTime() - saveStart) * 1000
            let start = CACurrentMediaTime()
            let out = try await BatchExport.write(
                book, sources: studio.sources, style: .init(), format: .png,
                quality: 1, title: "output", into: root, provider: studio.provider
            ) { _ in }
            let elapsed = CACurrentMediaTime() - start
            let total = peak()
            let files = try fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
            guard files.count == book.pages.count else { throw StudioError("输出数量错误") }
            for file in files {
                try autoreleasepool {
                    guard try Raster.load(file).size == book.cover.rect.size else { throw StudioError("输出尺寸错误") }
                }
            }
            try fm.removeItem(at: out)
            await studio.home()
            try await Task.sleep(for: .milliseconds(350))
            guard !studio.editing, try studio.library.load(item.id) == book else { throw StudioError("关闭或回读失败") }
            let p95 = times.sorted()[Int(ceil(Double(times.count) * 0.95)) - 1]
            let fields = [browsing, first, p95, save, elapsed, total].map { String(format: "%.3f", $0) }
            let row = [scenario] + fields + [times.map { String(format: "%.3f", $0) }.joined(separator: " ")]
            try Data(row.joined(separator: ",").utf8).write(to: root.appendingPathComponent("metrics.csv"))

            // Optional follow-up in the same process. Current resident memory
            // after close is distinct from the high-water marks above.
            if let text = ProcessInfo.processInfo.environment["MANGA_BENCH_CLOSE_LOOPS"],
                let cycles = Int(text), cycles > 0
            {
                var rows = [
                    "cycle,scenario,after_open_MiB,after_browsing_MiB,after_close_MiB,active_resources,active_frames"
                ]
                for cycle in 1...cycles {
                    _ = try await presented(0)
                    let open = try residentMiB()
                    for i in route {
                        _ = try await presented(i)
                        try await Task.sleep(for: .milliseconds(35))
                    }
                    let browsed = try residentMiB()
                    await studio.home()
                    try await Task.sleep(for: .milliseconds(600))
                    window.displayIfNeeded()
                    CATransaction.flush()
                    let closed = try residentMiB()
                    guard !studio.editing, studio.sources.values.isEmpty, studio.player.frames.isEmpty,
                        try studio.library.load(item.id) == book
                    else { throw StudioError("返回后仍有活动画面或工程异常") }
                    let samples = [open, browsed, closed].map { String(format: "%.3f", $0) }
                    rows.append(
                        ([String(cycle), scenario] + samples + [
                            String(studio.sources.values.count), String(studio.player.frames.count),
                        ]).joined(separator: ","))
                    try rows.joined(separator: "\n").write(
                        to: root.appendingPathComponent("lifetime.csv"),
                        atomically: true, encoding: .utf8)
                }
            }
        }

        private static func residentMiB() throws -> Double {
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { raw in
                raw.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { ptr in
                    task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), ptr, &count)
                }
            }
            guard status == KERN_SUCCESS else { throw StudioError("无法读取内存占用") }
            return Double(info.resident_size) / 1_048_576
        }
    }
#endif
