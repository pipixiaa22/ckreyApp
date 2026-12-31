import AVFoundation
import CoreGraphics
import Foundation

extension Checks {
    static func filmAdvanced(_ root: URL, _ book: Publication, store: AssetStore) async throws {
        let draft = book.film!
        let source = draft.cues.first!.active!.clips[0].source
        let words = ["等一下。", "怎么了？", "你听。", "是海浪。"]
        let spoken = words.joined(separator: "\n")
        var units = [FilmAlignment.Unit]()
        for (i, c) in spoken.enumerated() {
            units.append(.init(text: String(c), start: i * 2000, end: i * 2000 + 1500))
        }
        let table = FilmAlignment(units: units)
        let cuts = try FilmRecording.boundaries(draft.cues, alignment: table, length: source.length)
        try check(cuts == [10000, 20000, 28000], "自动分句 \(cuts)")
        let chunks = try FilmRecording.split(
            FilmClip(source), cues: draft.cues, cuts: cuts, alignment: table, store: store)
        var joined = draft
        for line in chunks { joined.edit(line.id) { $0 = line } }
        let whole = try FilmPlan(book: book, draft: joined, store: store)
        try check(whole.duration == 24000 + 9600 + source.length + 28800)
        try check(whole.sounds.map(\.start) == ([0] + cuts).map { $0 + 33600 })
        try check(whole.shots[0].transitionDuration > 0 && whole.shots[0].transitionDuration < 14400)
        let out = try FilmMixer(whole, store: store).read(at: 33600, count: source.length)
        let direct = try FilmAudioReader(store.url(source.ref)).read(at: 0, count: source.length)
        try check(out == direct, "跨页分段重复或丢失采样")
        let intervals = [FilmClip(source, from: 1000, to: 7500), FilmClip(source, from: 14880, to: 30000)]
        let pcm = FilmClipSamples(intervals, store: store)
        let expected = intervals.flatMap { Array(direct[2 * $0.lower..<2 * $0.upper]) }
        let across = try await pcm.samples(at: 6100, count: 1600)
        try check(across == Array(expected[12200..<15400]))
        let peaks = try await pcm.waveform()
        let cached = try await pcm.samples(at: 0, count: expected.count / 2)
        try check(cached == expected && peaks.count == 1200 && peaks.max() == expected.map(abs).max())
        let long = FilmClipSamples(Array(repeating: FilmClip(source), count: 45), store: store)
        let tail = try await long.samples(at: 44 * source.length + 234, count: 400)
        try check(tail == Array(direct[468..<1268]))
        let manual = try FilmRecording.split(
            FilmClip(source), cues: draft.cues, cuts: cuts, alignment: nil, store: store)
        for line in manual { joined.edit(line.id) { $0 = line } }
        try check(try FilmPlan(book: book, draft: joined, store: store).shots[0].transitionDuration == 0)
        try check(
            (try? FilmRecording.split(
                FilmClip(source), cues: draft.cues, cuts: [7, 7, 6], alignment: nil, store: store)) == nil)
        var cue = draft.cues[0]
        try FilmRecording.append(FilmClip(source, from: 1400, to: 16000), at: 1, to: &cue)
        try check(cue.active?.clips.count == 2 && cue.takes.count == 2)
        let first = cue.active!.clips[0]
        let replaced = try FilmRecording.replace(source, in: cue.active!, index: 1)
        try check(replaced.clips[0] == first && replaced.clips[1].textStart == 1)
        let trimmed = try FilmRecording.trim(draft.cues[0].take!, clip: 0, range: 3000..<42000, store: store)
        let trimmedTable = try FilmAlignment.read(trimmed.alignment!, store: store, length: trimmed.length)
        try check(trimmedTable.units[0].start == 11880)
        let currency = FilmCue(target: nil, text: "请付￥12！ 👨‍👩‍👧‍👦")
        let normalized = "请付十二元！ 👨‍👩‍👧‍👦"
        let marks = Array(normalized).enumerated().map { i, c in
            FilmAlignment.Unit(text: String(c), start: i * 1200, end: i * 1200 + 1000)
        }
        let timed = FilmTextTiming(cue: currency, alignment: .init(units: marks))
        try check(timed.marks.map(\.sample) == [0, 1200, 2400, 2400, 2400, 2400, 2400, 8400])
        try check(timed.uncertain.isEmpty)
        var emoji = FilmCue(target: FilmTarget(layer: UUID(), lobe: 0, lobes: 1), text: "👨‍👩‍👧‍👦好")
        emoji.anchors = [.init(offset: 1, sample: 0)]
        try check(!emoji.valid)
        let family = FilmTextTiming.letters(emoji.text)
        emoji.anchors = [.init(offset: 0, sample: 1200), .init(offset: family[1].offset, sample: 3600)]
        try check(emoji.valid)
        try check(FilmTextTiming(cue: emoji, alignment: nil).marks == emoji.anchors)
        emoji.offset = -2000
        try check(FilmTextTiming(cue: emoji, alignment: nil).clipped)
        emoji.target = nil
        try check(!FilmTextTiming(cue: emoji, alignment: nil).clipped, "纯旁白不显示文字，不受显字偏移影响")
        var invalid = draft
        invalid.scenes[0].cues[0].target = invalid.scenes[0].cues[1].target
        try check((try? invalid.validate()) == nil)
        var orphan = book
        orphan.pages.removeLast()
        let disabled = try FilmPlan(book: orphan, draft: draft, store: store)
        try check(!disabled.blockers.isEmpty && disabled.sounds.count == 3)
        var changed = book
        changed.pages[0].artwork.layers[2].bubble.setText("改稿")
        var revised = draft
        revised.reconcile(with: changed)
        try check(revised.cues[0].stale && revised.cues[0].take == draft.cues[0].take)
        try check(try !FilmPlan(book: changed, draft: revised, store: store).blockers.isEmpty)
        let one = book.singlePage(book.pages.last!, withVoice: true)
        try check(one.film?.cues.count == 1 && one.film?.music == nil && one.refs.count == 3)
        try check(try Publication.decode(one.encoded()) == one)
        let single = book.singlePage(book.pages.last!, withVoice: false)
        try check(single.film == nil && single.refs == book.pages.last!.artwork.refs)
        var broken = try JSONSerialization.jsonObject(with: book.encoded()) as! [String: Any]
        broken["format"] = 3
        try check((try? Publication.decode(JSONSerialization.data(withJSONObject: broken))) == nil)
        let lib = try Library(root: root.appendingPathComponent("history-v4"))
        for ref in book.refs { _ = try lib.assets.put(store.url(ref), expected: ref) }
        let project = Project(name: "迁移")
        let original = try lib.save(project, publication: book.comicOnly(), thumbnail: Data(), kind: "auto")
        let movie = try lib.save(project, publication: book, thumbnail: Data(), kind: "auto", previousAuto: original)
        try check(try original != movie && (lib.load(project.id, version: original)).film == nil)
        _ = try lib.save(project, publication: book.comicOnly(), thumbnail: Data(), kind: "manual")
        try lib.collect()
        try check(
            try lib.load(project.id, version: movie) == book && lib.assets.url(source.ref).checkResourceIsReachable())
        print("✓ 连续与跨页录音、裁剪、替换、多段发言、货币与组合字、草稿失效、单页副本、升级和历史引用")
        try await filmFrameCache(root, seeded(book, round: 0), store: store)
        try await previewResources(book, store: store)
        try await filmCancellation(root, book, store: store)
        try await filmDelivery(root, book, store: store)
    }

    private static func previewResources(_ book: Publication, store: AssetStore) async throws {
        let pages = (0..<16).map { PublicationPage(book.pages[$0 % 2].artwork) }
        let plan = try FilmPlan(book: Publication(pages: pages), draft: FilmDraft(pages: pages), store: store, edge: 1280)
        let frames = FilmFrames(plan: plan, store: store, preview: true)
        let first = try await frames.image(at: 0)
        await frames.waitForWarmup()
        let usage = frames.previewUsage
        try check(usage.count == 12 && usage.bytes <= 48 * 1024 * 1024, "预览缓存预算 \(usage)")
        let ref = pages[0].artwork.base!.ref!
        let key = try ResourceKey(store.url(ref), .film(1280))
        try check(store.decoded.cached(key)?.image.size.long == 1280)
        let initial = frames.metrics.snapshot.setup
        for i in [3, 2, 1, 0] { _ = try await frames.image(at: plan.shots[i].start) }
        try check(frames.metrics.snapshot.setup == initial, "跨镜头返回应复用已合成的底图")
        for shot in plan.shots {
            _ = try await frames.image(at: shot.start)
            try check(frames.previewUsage.bytes <= 48 * 1024 * 1024)
        }
        try check(frames.previewUsage.count < pages.count, "超出预算应淘汰旧镜头")
        store.decoded.handlePressure(true)
        defer { store.decoded.handlePressure(false) }
        try check(frames.previewUsage.count == 0 && frames.previewUsage.bytes == 0 && store.decoded.cached(key) == nil)
        let fresh = try await frames.image(at: 0)
        try check(try identicalPixels(first, fresh) && frames.previewUsage.count == 0)
        store.decoded.handlePressure(false)
        try await rapidSeeks(plan, store: store)
        print("✓ 1280px 代理、48 MiB 镜头缓存、压力清理、快速定位与退出")
    }

    @MainActor private static func rapidSeeks(_ plan: FilmPlan, store: AssetStore) async throws {
        let player = FilmPlayback()
        player.load(plan, store: store, at: 0)
        let released = { [weak frames = player.frames] in frames == nil }
        for i in 1...60 {
            player.seek(plan.shots[(i * 7) % plan.shots.count].start)
            await Task.yield()
        }
        let target = plan.shots.last!.start + 24 * FilmClock.frame
        player.seek(target)
        let reference = try await FilmFrames(plan: plan, store: store, preview: true, space: FilmFrames.videoSpace)
            .image(at: target / FilmClock.frame * FilmClock.frame)
        for _ in 0..<300 {
            if let image = player.image, try identicalPixels(image, reference) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let image = player.image else { throw StudioError("拖动后没有预览") }
        try check(try player.error == nil && player.head == target && identicalPixels(image, reference))
        player.seek(0)
        player.reset()
        for _ in 0..<100 where !released() { try await Task.sleep(for: .milliseconds(10)) }
        try check(released() && player.image == nil && player.placeholder == nil, "离开工作台后应释放预览")
    }

    // Use the same phases on every run, including endpoints, adjacent
    // representable values and different phases on overlapping outlines.
    private static func seeded(_ fixture: Publication, round: Int) -> Publication {
        var book = fixture
        let boundaries: [CGFloat] = [0, .leastNonzeroMagnitude, 6.28.nextDown, 6.28, .pi.nextUp, .pi.nextDown]
        var phase = 0
        for p in book.pages.indices {
            for i in book.pages[p].artwork.layers.indices {
                let n = round + phase
                let value = CGFloat((n * 7919 + 173) % 10007) * 6.28 / 10007
                book.pages[p].artwork.layers[i].bubble.ink_seed = n < boundaries.count ? boundaries[n] : value
                phase += 23
            }
        }
        return book
    }

    static func filmFrameStress(_ root: URL) async throws {
        let store = try AssetStore(root.appendingPathComponent("film-assets"))
        let fixture = try FilmFixture.reference(root, store: store)
        for round in 0..<20 {
            let book = seeded(fixture, round: round)
            print("filmFrameCache \(round + 1)/20 seeds \(book.pages[0].artwork.layers.map { $0.bubble.ink_seed })")
            try await filmFrameCache(root, book, store: store)
            print("pass \(round + 1)/20 · frame 93 × 4 · 46 comparisons · 0 differing pixels")
            fflush(stdout)
        }
    }

    private static func identicalPixels(_ lhs: CGImage, _ rhs: CGImage) throws -> Bool {
        guard lhs.width == rhs.width, lhs.height == rhs.height, lhs.bitmapInfo == rhs.bitmapInfo,
              lhs.bitsPerPixel == 32, rhs.bitsPerPixel == 32,
              let a = lhs.dataProvider?.data, let b = rhs.dataProvider?.data,
              let x = CFDataGetBytePtr(a), let y = CFDataGetBytePtr(b) else {
            throw StudioError("无法逐像素比较合成画面")
        }
        for row in 0..<lhs.height {
            let left = x + row * lhs.bytesPerRow, right = y + row * rhs.bytesPerRow
            if memcmp(left, right, lhs.width * 4) != 0 {
                if let i = (0..<(lhs.width * 4)).first(where: { left[$0] != right[$0] }) {
                    print("pixel (\(i / 4),\(row)) BGRA[\(i % 4)] \(left[i]) vs \(right[i])")
                }
                return false
            }
        }
        return true
    }

    /// Compare random-access snapshots against a continuing painter. In
    /// particular seek backwards over a fade, a mask and a long tail.
    static func filmFrameCache(_ root: URL, _ book: Publication, store: AssetStore) async throws {
        var book = book
        var draft = book.film!
        var page = book.pages[0].artwork
        var mask = MaskEffect()
        mask.rect = CGRect(center: .zero, size: CGSize(width: 360, height: 350))
        mask.frame = page.rect
        mask.mode = "pixelate"
        page.layers.insert(Element(.redaction(mask), at: CGPoint(x: 315, y: 230)), at: 2)
        page.layers[3].bubble.layoutOptions?.direction = .verticalRL
        page.layers[3].pose.rotation = -17
        page.layers[3].bubble.setTailShape("bezier")
        page.layers[3].bubble.shadow.enabled = true
        page.layers[3].pose.opacity = 0.85
        page.layers[1].bubble.layoutOptions = nil
        page.reorder()
        book.pages[0].artwork = page
        draft.scenes[0].cues[0].fadeOut = true
        let plan = try FilmPlan(book: book, draft: draft, store: store, edge: 640)
        let frames = FilmFrames(plan: plan, store: store, preview: false)
        var plain = book
        plain.pages[0].artwork.layers[3].bubble.shadow.enabled = false
        plain.pages[0].artwork.layers[3].pose.opacity = 1
        plain.pages[0].artwork.layers[1].bubble.layoutOptions = LayoutOptions(size: 52)
        let incremental = try FilmPlan(book: plain, draft: draft, store: store, edge: 640)
        let incrementalFrames = FilmFrames(plan: incremental, store: store, preview: false)
        for n in [0, 15, 17, 22, 32, 42, 43, 51, 54, 60, 66, 75, 79, 93, 118, 141, 148, 111, 57, 21, 18, 0] {
            let time = n * FilmClock.frame
            for (kind, timeline, source) in [("透明", plan, frames), ("局部", incremental, incrementalFrames)] {
                let image = try await source.image(at: time)
                let fresh = try await FilmFrames(plan: timeline, store: store, preview: false).image(at: time)
                if try !identicalPixels(image, fresh) || image.encoded() != fresh.encoded() {
                    try image.encoded().write(to: root.appendingPathComponent("cached.png"))
                    try fresh.encoded().write(to: root.appendingPathComponent("fresh.png"))
                    throw StudioError("\(kind)重绘与冷渲染不一致，帧 \(n)")
                }
            }
        }
        // The third balloon starts fading in across the antialiased edge of
        // the second. These outlines expose Quartz rounding at the clip edge.
        for seed in [1.041444823607691, 1.8101665876582156] {
            plain.pages[0].artwork.layers[1].bubble.ink_seed = seed
            let test = try FilmPlan(book: plain, draft: draft, store: store, edge: 640)
            let painter = FilmFrames(plan: test, store: store, preview: false)
            _ = try await painter.image(at: 79 * FilmClock.frame)
            let fade = try await painter.image(at: 93 * FilmClock.frame)
            let full = try await FilmFrames(plan: test, store: store, preview: false).image(at: 93 * FilmClock.frame)
            try check(try identicalPixels(fade, full) && fade.encoded() == full.encoded(), "相邻气泡淡入时局部重绘改变了轮廓")
        }
        let saved = try Portable.read(URL(fileURLWithPath: "Examples/望潮岬 · 十二页漫画.sbe"), into: store).publication
        var example = FilmDraft(pages: try saved.pagesForExport(ids: ExportPlan.parse("8,2,5", in: saved)))
        example.ratio = .original
        let ref = try FilmPlan(book: saved, draft: example, store: store, edge: 1200)
        let player = FilmFrames(plan: ref, store: store, preview: false)
        for shot in ref.shots {
            let first = try await player.image(at: shot.start)
            let last = try await player.image(at: shot.end - 1)
            let full = try await FilmFrames.reference(shot, store: store, size: ref.size)
            try check(
                try first.encoded() != last.encoded() && last.encoded() == full.encoded(),
                "原画与页尾比较，第 \(shot.number) 页")
        }
        print("✓ 随机定位与逐帧冷画面对照，旧排版、旋转竖排、阴影、曲线尾巴、静态遮挡和双联页尾")
    }

    static func filmCancellation(_ root: URL, _ book: Publication, store: AssetStore) async throws {
        let url = root.appendingPathComponent("previous.mp4")
        let marker = Data("keep me".utf8)
        try marker.write(to: url)
        let plan = try FilmPlan(book: book, draft: book.film!, store: store, edge: 320)
        for stage in ["准备", "渲染", "封装", "检查"] {
            let task = Task {
                try await FilmExport.write(plan, store: store, to: url) { progress in
                    if progress.phase.contains(stage) { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            do {
                _ = try await task.value
                throw StudioError("取消 \(stage) 后仍提交")
            } catch is CancellationError {}
            try check(try Data(contentsOf: url) == marker)
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter {
                $0.hasPrefix(".manga-film-")
            }
            try check(leftovers.isEmpty)
        }
        var silent = book.film!
        for line in silent.cues { silent.edit(line.id) { $0.silent = true } }
        silent.scenes[0].transition = .black
        let muted = try FilmPlan(book: book, draft: silent, store: store, edge: 480)
        let empty = root.appendingPathComponent("silent.mp4")
        let stats = try await FilmExport.write(muted, store: store, to: empty, hardware: false)
        let audio = try await AVURLAsset(url: empty).loadTracks(withMediaType: .audio)
        try check(!stats.hardware && audio.isEmpty)
        print("✓ 准备、渲染、封装及校验取消，保留同名文件，软件编码和无音轨 MP4")
    }

    @MainActor static func filmDelivery(_ root: URL, _ book: Publication, store: AssetStore) async throws {
        let fm = FileManager.default
        let parent = root.appendingPathComponent("video-send", isDirectory: true)
        let local = root.appendingPathComponent("local-final.mp4")
        let plan = try FilmPlan(book: book, draft: book.film!, store: store, edge: 320)
        let both = Set(CreatorPlatform.allCases)
        let groups = FilmDelivery.groups(plan, sites: both, local: local, rates: [:], subtitles: .init(replace: false))
        try check(groups.count == 1 && groups[0].sites.count == 2)
        let webOnly = FilmDelivery.groups(plan, sites: both, local: nil, rates: [:], subtitles: .init(replace: true))
        try check(webOnly.allSatisfy { $0.subtitles == nil })
        try check(FilmDelivery.groups(plan, sites: both, local: local, rates: [.kuaishou: 4_000_000]).count == 2)
        let localHEVC = FilmDelivery.groups(plan, sites: both, local: local, rates: [:], codec: .hevc)
        try check(localHEVC.count == 2 && localHEVC[0].codec == .hevc && localHEVC[0].sites.isEmpty
            && localHEVC[1].codec == .h264 && localHEVC[1].sites == both)
        let delivery = FilmDelivery()
        func wait() async throws {
            for _ in 0..<1200 where delivery.running { try await Task.sleep(for: .milliseconds(10)) }
            try check(!delivery.running, "传输测试超时")
        }
        var consumed = [CreatorPlatform]()
        func connect(_ channels: [FilmTransfer.Channel]) async throws {
            for channel in channels {
                consumed.append(channel.platform)
                let request =
                    "film/\(channel.platform.rawValue)/\(channel.folder.deletingLastPathComponent().lastPathComponent)/\(channel.token.uuidString)"
                _ = try FilmTransfer.claim(request, base: parent)
                try check((try? FilmTransfer.claim(request, base: parent)) == nil)
                try Data("已连接".utf8).write(to: channel.file("state"))
                let fail = channel.platform == .kuaishou && consumed.count == 2
                _ = Task {
                    for _ in 0..<1000 where !fm.fileExists(atPath: channel.file("deliver").path) {
                        try await Task.sleep(for: .milliseconds(8))
                    }
                    try Data((fail ? "模拟上传失败" : "ok").utf8).write(to: channel.file("result"), options: .atomic)
                }
            }
        }
        delivery.start(groups, revision: 42, store: store, base: parent, connect: connect)
        try await wait()
        try check(delivery.encoded == 1 && delivery.pending.count == 1 && delivery.retained == [.kuaishou])
        try check(delivery.confirmed == [.douyin] && delivery.localURL == local && delivery.revision == 42)
        let data = try Data(contentsOf: local)
        let srt = FilmSubtitles.url(beside: local)
        try check(try Data(contentsOf: srt) == FilmSubtitles.data(plan))
        let cached = delivery.pending[0].job!.movie
        try check(try Data(contentsOf: cached) == data)
        try check(!fm.fileExists(atPath: FilmSubtitles.url(beside: cached).path))
        try Data("a later save".utf8).write(to: local, options: .atomic)
        try check(try Data(contentsOf: cached) == data)
        delivery.start(delivery.pending, revision: 42, store: store, retry: true, base: parent, connect: connect)
        try await wait()
        try check(delivery.encoded == 1 && delivery.confirmed == both && consumed == [.douyin, .kuaishou, .kuaishou])
        try check(try !fm.fileExists(atPath: cached.path) && (Data(contentsOf: local)) == Data("a later save".utf8))
        let expired = try FilmTransfer(base: parent, now: Date(timeIntervalSinceNow: -100000))
        let external = root.appendingPathComponent("unrelated")
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        let symlink = parent.appendingPathComponent(UUID().uuidString)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: external)
        expired.touch()
        FilmTransfer.sweep(base: parent)
        try check(fm.fileExists(atPath: expired.folder.path))
        expired.release()
        FilmTransfer.sweep(base: parent)
        try check(!fm.fileExists(atPath: expired.folder.path) && fm.fileExists(atPath: symlink.path))
        try check((try? FilmTransfer.claim("film/douyin/../../foo", base: parent)) == nil)
        print("✓ 成片编码复用、本地独立快照、仅重传失败站点、拒绝票据重放、过期清理和符号链接保护")
    }
}
