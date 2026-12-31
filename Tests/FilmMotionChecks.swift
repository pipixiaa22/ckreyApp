import AVFoundation
import Metal
import Foundation

enum MotionFixture {
    // The same 4K artwork and 48 lines as the original 60-second benchmark.
    // Each page retains every target ID but assigns its lines to four panels.
    static func animate(_ original: Publication, store: AssetStore, root: URL) throws -> Publication {
        let file = root.appendingPathComponent("motion-\(original.pages.count).json")
        if FileManager.default.fileExists(atPath: file.path) { return try Publication.decode(Data(contentsOf: file)) }
        var book = original
        guard var draft = original.film else { throw StudioError("缺少视频样稿") }
        for i in book.pages.indices {
            var art = book.pages[i].artwork
            var grid = Page(manga: true)
            grid.seed = 172 + i
            grid.layout.panel_count = 4
            grid.rebuild()
            for j in grid.panels.indices {
                grid.panels[j].image = art.base?.media.image
                grid.panels[j].seed = i * 8 + j
                guard j < draft.scenes[i].cues.count,
                      let id = draft.scenes[i].cues[j].target?.layer,
                      let index = art.layers.firstIndex(where: { $0.id == id }) else { continue }
                art.layers[index].pose.pos = grid.panels[j].rect.center
                art.layers[index].pose.scale = min(0.48, grid.panels[j].rect.width / 1450)
                draft.scenes[i].cues[j].entrance = .pop
                if j == 1 { draft.scenes[i].cues[j].karaoke = .coral }
            }
            art.base = nil
            art.updatePage(grid)
            book.pages[i].artwork = art
            draft.scenes[i].camera = .panelTour
        }
        let a = root.appendingPathComponent("sound-a.wav")
        let b = root.appendingPathComponent("sound-b.wav")
        try FilmFixture.pulse(a, seconds: 0.41)
        try FilmFixture.pulse(b, seconds: 0.33, hz: 44100)
        draft.effects = [
            FilmEffect(clip: FilmClip(try FilmAudio.ingest(a, into: store), from: 48), offset: 23040, gain: 0.55),
            FilmEffect(clip: FilmClip(try FilmAudio.ingest(b, into: store)), cue: draft.scenes[0].cues[0].id,
                       offset: -4800, gain: 0.65),
        ]
        book.film = draft
        try book.encoded().write(to: file, options: .atomic)
        return book
    }
}

extension Checks {
    static func motionChecks(_ folder: URL) async throws {
        let root = folder.appendingPathComponent("motion-checks", isDirectory: true)
        let store = try AssetStore(root.appendingPathComponent("assets"))
        let original = try FilmFixture.reference(root, store: store)
        let old = String(decoding: try original.encoded(), as: UTF8.self)
        for name in ["camera", "entrance", "karaoke", "effects"] {
            try check(!old.contains("\"\(name)\":"), "静态旧稿写入了 \(name)")
        }
        var book = try MotionFixture.animate(original, store: store, root: root)
        var draft = book.film!
        let firstID = draft.scenes[0].cues[0].id
        let lastBox = CGRect(x: 0.40, y: 0.35, width: 0.5, height: 0.45)
        draft.scenes[1].camera = .kenBurns(startRect: FilmCamera.full, endRect: lastBox, easing: .smooth)
        draft.scenes[1].cues[0].entrance = .slideUp
        let mask = MaskEffect(rect: CGRect(x: -168, y: -75, width: 336, height: 150), mode: "pixelate")
        book.pages[0].artwork.layers.insert(Element(.redaction(mask), at: .init(x: 690, y: 780)), at: 0)
        book.pages[0].artwork.reorder()
        book.film = draft
        let animated = try book.encoded()
        try check(try Publication.decode(animated) == book)
        var invalid = draft
        invalid.scenes[0].camera = .kenBurns(startRect: .zero, endRect: lastBox, easing: .smooth)
        try check((try? invalid.validate()) == nil)
        invalid = draft
        invalid.effects![0].gain = 3
        try check((try? invalid.validate()) == nil)
        invalid = draft
        invalid.effects![0].cue = UUID()
        try check((try? invalid.validate()) == nil)
        let plan = try FilmPlan(book: book, draft: draft, store: store, edge: 640)
        try check(plan.blockers.isEmpty && plan.shots.count == 2 && plan.effects.count == 2)
        let a = plan.shots[0], b = plan.shots[1]
        guard let path = a.motion, let zoom = b.motion else { throw StudioError("未编译运镜") }
        try check(path.stops.count == 5 && a.lines.count == 3, "三个发言分格和一个无声分格")
        let view = CGRect(origin: .zero, size: plan.size).padded(0.01)
        for line in a.lines {
            let box = line.cue.target!.lookup(a.page.artwork)!.box
            try check(view.contains(a.map(box, at: line.start, size: plan.size)), "推镜裁掉对白")
        }
        let head = a.lines[0]
        try check(path.projection(at: head.start, size: plan.size).frame.width >
                  path.projection(at: a.start, size: plan.size).frame.width, "运镜没有推近")
        let start = zoom.projection(at: b.start, size: plan.size).frame
        let end = zoom.projection(at: b.end - 1, size: plan.size).frame
        let middle = zoom.projection(at: (b.start + b.end) / 2, size: plan.size).frame
        try check(end.width > middle.width && middle.width > start.width && end.minX < start.minX)
        let larger = zoom.projection(at: (b.start + b.end) / 2, size: plan.size.scaled(3)).frame
        try check(abs(larger.width - 3 * middle.width) < 0.001 && abs(larger.minX - 3 * middle.minX) < 0.001)
        let pop = [head.box, head.box + 3 * FilmClock.frame, head.start].map { FilmInk(line: head, at: $0).scale }
        try check(abs(pop[0] - 0.88) < 0.0001 && abs(pop[1] - 1.03) < 0.0001 && pop[2] == 1)
        let slide = b.lines[0]
        try check(FilmInk(line: slide, at: slide.box).slide > 0 && FilmInk(line: slide, at: slide.start).slide == 0)
        let line = a.lines[1]
        let ink = FilmInk(line: line, at: line.start + 9000)
        try check(ink.tint(0) == FilmKaraoke.coral.read && ink.tint(1) == FilmKaraoke.coral.current && ink.tint(2) == nil)
        try check(FilmInk(line: line, at: line.end).tint(2) == FilmKaraoke.coral.read)

        try glyphAlignment(FilmInk(line: line, at: line.end))

        let refs = Set(draft.effects!.map { $0.clip.source.ref })
        try check(refs.count == 2 && refs.isSubset(of: book.refs) && book.comicOnly().refs.isDisjoint(with: refs))
        let single = book.singlePage(book.pages[0], withVoice: true)
        try check(single.film?.effects?.count == 1 && single.film?.effects?.first?.cue == firstID)
        let url = root.appendingPathComponent("多格动效.sbe")
        try Portable(name: "多格动效", publication: book).write(url, from: store)
        let offline = try AssetStore(root.appendingPathComponent("reopened"))
        let reopened = try Portable.read(url, into: offline).publication
        try check(reopened == book && reopened.wireFormat == 4)
        for ref in refs {
            try check(try Data(contentsOf: store.url(ref)) == Data(contentsOf: offline.url(ref)))
        }
        let restored = try FilmPlan(book: reopened, draft: reopened.film!, store: offline, edge: 640)
        try check(restored.effects[1].start == head.start - 4800 && restored.effects[0].start == 23040)
        try motionAudio(reopened, store: offline)
        let movie = root.appendingPathComponent("重开后成片.mp4")
        let stats = try await FilmExport.write(restored, store: offline, to: movie)
        try check(stats.frames == plan.frames)
        if MTLCreateSystemDefaultDevice() != nil {
            try check(stats.metal, "运镜意外回退到软件路径")
            try await FilmBench.quality(movie, plan: restored, store: offline)
        }
        try await compareMotion(movie, plan: restored, store: offline)
        print("✓ v4 运镜与动效、对白和无声分格、双音效、遮挡、独立归档离线重开与成片")
    }

    private static func glyphAlignment(_ ink: FilmInk) throws {
        let size = CGSize(width: 520, height: 540)
        var balloon = Balloon.make(style: "oval", canvas: CGRect(origin: .zero, size: size))
        balloon.rect = CGRect(x: 24, y: 25, width: 470, height: 490)
        balloon.setFont("PingFang SC", size: 42, bold: true, italic: false)
        balloon.setText("灯亮以前，\n不要回头！")
        balloon.text_halo = false
        balloon.text_outline_width = 0
        balloon.text_color = "#ff171717"
        for mode in 0...2 {
            if mode == 0 { balloon.layoutOptions = nil }
            else {
                balloon.enableLayout()
                if mode == 2 { balloon.layoutOptions?.direction = .verticalRL }
            }
            let plain = try Raster.make(size) { Lettering.draw(balloon, in: $0) }
            let tinted = try Raster.make(size) { Lettering.draw(balloon, in: $0, reveal: [0: ink]) }
            guard let a = plain.dataProvider?.data, let b = tinted.dataProvider?.data,
                  let x = CFDataGetBytePtr(a), let y = CFDataGetBytePtr(b) else { throw StudioError("读取着色失败") }
            var colored = 0, shifted = 0
            for i in 0..<plain.height {
                for j in 0..<plain.width {
                    let left = x + i * plain.bytesPerRow + j * 4
                    let right = y + i * tinted.bytesPerRow + j * 4
                    if abs(Int(left[3]) - Int(right[3])) > 1 { shifted += 1 }
                    if right[3] > 200 && abs(Int(left[0]) - Int(right[0])) > 40 { colored += 1 }
                }
            }
            print("karaoke", mode, "shifted", shifted, "colored", colored)
            try check(shifted == 0 && colored > 50, "高亮应只改颜色，不得偏移或改变笔画")
        }
    }

    private static func motionAudio(_ book: Publication, store: AssetStore) throws {
        var draft = book.film!
        let cue = draft.scenes[0].cues[0]
        let clip = draft.effects![0].clip
        draft.effects = [FilmEffect(clip: clip, offset: 0, gain: 2),
                         FilmEffect(clip: FilmClip(clip.source, from: clip.lower, to: 1420), offset: 0, gain: 2)]
        let loud = try FilmPlan(book: book, draft: draft, store: store, edge: 640)
        let mix = FilmMixer(loud, store: store)
        let samples = try mix.read(at: 0, count: 2400, solo: .effects)
        try check(mix.peak > 1 && mix.limited && samples.allSatisfy { abs($0) <= 0.981 })
        try check(try mix.read(at: 1700, count: 480, solo: .effects) == Array(samples[3400..<4360]))
        try check(try mix.read(at: 0, count: 2400, solo: .voice).allSatisfy { $0 == 0 })
        try check(try mix.read(at: 0, count: 2400, solo: .music).allSatisfy { $0 == 0 })
        try check(try mix.read(at: 0, count: 2400) == samples)
        draft.effects = [FilmEffect(clip: clip, cue: cue.id, offset: -34000)]
        let early = try FilmPlan(book: book, draft: draft, store: store)
        try check(early.effects.first?.start == 0 && early.effects.first?.sound.clip.lower == clip.lower + 400)
        draft.scenes[0].lead += 48000
        let moved = try FilmPlan(book: book, draft: draft, store: store)
        try check(moved.effects.first?.start == 47600)
        var silent = draft
        for id in draft.cues.map(\.id) { silent.edit(id) { $0.silent = true } }
        let onlyFX = try FilmPlan(book: book, draft: silent, store: store)
        try check(onlyFX.sounds.isEmpty && onlyFX.hasSound && !onlyFX.effects.isEmpty)
        print("✓ 音效时钟锚定、越界裁切、重叠混音与限幅、随机定位、独听及纯音效轨")
    }

    private static func compareMotion(_ url: URL, plan: FilmPlan, store: AssetStore) async throws {
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        reader.add(output)
        try check(reader.startReading())
        let preview = FilmFrames(plan: plan, store: store, preview: true, space: FilmFrames.videoSpace)
        let export = FilmFrames(plan: plan, store: store, preview: false, space: FilmFrames.videoSpace)
        var samples: Set<Int> = [0, plan.frames / 2, plan.frames - 1]
        for shot in plan.shots {
            for point in [shot.start, shot.end - 1, (shot.start + shot.end) / 2, (shot.end + shot.next) / 2] {
                samples.insert(point / FilmClock.frame)
            }
            for line in shot.lines {
                samples.insert((line.box + FilmClock.frame) / FilmClock.frame)
                samples.insert((line.start + 9000) / FilmClock.frame)
            }
        }
        var maximum = 0.0, display = 0.0
        for i in 0..<plan.frames {
            guard let sample = output.copyNextSampleBuffer(), let buffer = sample.imageBuffer else {
                throw StudioError("成片缺帧")
            }
            guard samples.contains(i) else { continue }
            let time = i * FilmClock.frame
            let a = try await export.image(at: time)
            let b = try await preview.image(at: time)
            let direct = try lumaError(a, buffer)
            let shown = try lumaError(b, buffer)
            maximum = max(maximum, direct)
            display = max(display, shown)
            if i == 0 || i == plan.frames / 2 || i == plan.frames - 1 {
                print(String(format: "motion-frame,%d,%.6f,%.6f", i, direct, shown))
            }
        }
        print(String(format: "motion MAE %d frames, export %.5f preview %.5f", samples.count, maximum, display))
        try check(maximum < 3 && display < 4, "运镜预览与解码成片不符")
    }

    private static func lumaError(_ image: CGImage, _ buffer: CVPixelBuffer) throws -> Double {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess,
              let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else {
            throw StudioError("无法读回运镜对照帧")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var error = 0.0
        for row in 0..<image.height {
            for col in 0..<image.width {
                let p = ptr + row * image.bytesPerRow + col * 4
                let y = 0.2126 * Double(p[2]) + 0.7152 * Double(p[1]) + 0.0722 * Double(p[0])
                error += abs(16 + y * 219 / 255 - Double(bytes[row * stride + col]))
            }
        }
        return error / Double(image.width * image.height)
    }
}
