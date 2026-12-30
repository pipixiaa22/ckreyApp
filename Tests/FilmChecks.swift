import AVFoundation
import CoreGraphics
import Foundation

enum FilmFixture {
    // Short test transients provide positions that can be located objectively
    // in a decoded AAC stream without access to a network voice account.
    static func pulse(_ url: URL, seconds: Double, hz: Double = 48000, channels: Int = 2, bed: Bool = false) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: hz, channels: AVAudioChannelCount(channels))!
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: hz,
                AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16,
            ])
        let length = Int((hz * seconds).rounded())
        let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)!
        for at in stride(from: 0, to: length, by: 8192) {
            let count = min(length - at, 8192)
            block.frameLength = AVAudioFrameCount(count)
            for i in 0..<count {
                let n = at + i
                let high = n < 2400 || abs(n - Int(hz * 0.31)) < 200 || abs(n - Int(hz * 0.72)) < 200
                let v: Float = bed ? 0.08 : (high ? Float(0.4 * sin(Double(n) * 0.11)) : 0)
                for c in 0..<channels { block.floatChannelData![c][i] = v }
            }
            try file.write(from: block)
        }
    }
    static func page(number: Int, words: [String], store: AssetStore, fourK: Bool = false) throws -> PublicationPage {
        let size = fourK ? CGSize(width: 2160, height: 3840) : CGSize(width: 1080, height: 1920)
        let image = try StoryFixture.landscape(number % 12 + 1)
        let background = try Raster.make(size) { c in
            c.picture(
                image,
                in: CGRect(
                    center: CGPoint(x: size.width / 2, y: size.height / 2),
                    size: image.size.scaled(image.size.cover(size))))
            c.fill(CGRect(x: 0, y: size.height - 20, width: CGFloat(5 + number * 2), height: 12), color: "#ffaa99".ink)
        }
        let ref = try store.putPNG(background.encoded())
        var art = Artwork()
        art.base = Element(.media(Media(size: size, image: ref)), z: -1)
        art.fitMedia()
        let factor = size.width / 1080
        for (i, text) in words.enumerated() {
            var b = Balloon.make(style: "oval", canvas: art.rect)
            b.rect = CGRect(center: .zero, size: CGSize(width: 580 * factor, height: 265 * factor))
            b.setFont("PingFang SC", size: 52 * Int(factor), bold: true, italic: false)
            b.setText(text)
            b.tips = [CGPoint(x: 240 * factor, y: 196 * factor)]
            let pos = CGPoint(x: (i % 2 == 0 ? 342 : 735) * factor, y: CGFloat(300 + 350 * i) * factor)
            art.layers.insert(Element(.bubble(b), at: pos), at: 0)
        }
        art.reorder()
        return PublicationPage(art)
    }
    static func reference(_ root: URL, store: AssetStore) throws -> Publication {
        let a = try page(number: 1, words: ["等一下。", "怎么了？", "你听。"], store: store)
        let b = try page(number: 9, words: ["是海浪。"], store: store)
        var book = Publication(pages: [a, b])
        var draft = FilmDraft(pages: book.pages)
        let clipURL = root.appendingPathComponent("pulse.wav")
        try pulse(clipURL, seconds: 1)
        let source = try FilmAudio.ingest(clipURL, into: store)
        let roles = [FilmRole(name: "阿澄"), FilmRole(name: "小岚")]
        draft.roles = roles
        for (i, cue) in draft.cues.enumerated() {
            let stop = [48000, 38400, 33600, 38400][i]
            let segments = cue.text.enumerated().map { index, c -> FilmAlignment.Unit in
                let at = i == 0 ? [0, 14880, 34560, 35500][index] : index * 8320
                return .init(text: String(c), start: at, end: at + 500)
            }
            let ref = try FilmAlignment(units: segments).store(in: store, length: stop)
            let version = FilmTake(clips: [FilmClip(source, to: stop)], transcript: cue.text, alignment: ref)
            draft.edit(cue.id) { line in
                line.adopt(version)
                line.role = roles[i % 2].id
            }
        }
        book.film = draft
        return book
    }
}

extension Checks {
    static func filmChecks(_ root: URL) async throws {
        let store = try AssetStore(root.appendingPathComponent("film-assets"))
        let book = try FilmFixture.reference(root, store: store)
        guard var draft = book.film else { throw StudioError("未生成草稿") }
        let plan = try FilmPlan(book: book, draft: draft, store: store)
        try check(plan.frames == 210 && plan.duration == 336000)
        let line = plan.shots[0].lines[0]
        let stamps = line.timing.marks.map { FilmClock.frameIndex(line.start + $0.sample) }
        try check(stamps == [21, 31, 43, 43], "首字帧 \(stamps)")
        try check(FilmInk(line: line, at: 20 * 1600).hidden)
        try check(FilmInk(line: line, at: 21 * 1600).alpha(0) == 0.5)
        try check(FilmInk(line: line, at: 30 * 1600).alpha(1) == 0)
        try check(plan.shots[0].end == 220800 && plan.shots[0].next == 235200)
        try check(plan.shots[1].lines[0].start == 268800)
        try check(book.wireFormat == 4 && book.comicOnly().wireFormat < 4)
        try check(try Publication.decode(book.encoded()) == book)
        let archive = root.appendingPathComponent("Film.sbe")
        try Portable(name: "潮声", publication: book).write(archive, from: store)
        let restored = try AssetStore(root.appendingPathComponent("film-offline"))
        let offline = try Portable.read(archive, into: restored).publication
        try check(offline == book && offline.refs.count == 7)
        let url = root.appendingPathComponent("seven.mp4")
        let result = try await FilmExport.write(plan, store: restored, to: url)
        try check(result.frames == 210 && result.surfaces < 100)
        print("✓ Film 7s 210 frames, \(result.surfaces) rendered, hardware \(result.hardware), Metal \(result.metal), \(result.elapsed)s")
        let readback = try FilmAudioReader(url)
        let samples = try readback.read(at: 0, count: 60000)
        let first = samples.firstIndex(where: { abs($0) > 0.1 }).map { $0 / 2 } ?? -1
        try check(abs(first - line.start) <= FilmClock.frame, "AAC 解码首音脉冲 \(first)")
        let frames = FilmFrames(plan: plan, store: store, preview: false)
        let f0 = try await frames.image(at: 0)
        let f1 = try await frames.image(at: 6400)
        try check(f0 === f1)
        let fully = try await frames.image(at: 210000)
        try fully.encoded().write(to: root.appendingPathComponent("film-full.png"))
        try f0.encoded().write(to: root.appendingPathComponent("film-first.png"))
        let reference = try await PageResourceProvider(store: store).renderer(
            book.pages[0], number: 1, playhead: nil, preview: false)
        try check(try reference.image().encoded() == fully.encoded(), "页尾漫画绘制对照")
        let short = root.appendingPathComponent("mono.wav")
        try FilmFixture.pulse(short, seconds: 1, hz: 44100, channels: 1)
        let mono = try FilmAudio.ingest(short, into: store)
        let clipped = FilmClip(mono, from: 4800, to: 28800)
        let cropped = root.appendingPathComponent("clip.wav")
        try FilmAudio.writeWAV([clipped], from: store, to: cropped)
        try check(try FilmAudioReader(cropped).length == 24000)
        let music = root.appendingPathComponent("bed.wav")
        try FilmFixture.pulse(music, seconds: 0.8, bed: true)
        draft.music = FilmMusic(
            clip: FilmClip(try FilmAudio.ingest(music, into: store)), gain: 1, fadeIn: 0, fadeOut: 0, loop: true)
        let mixer = FilmMixer(try FilmPlan(book: book, draft: draft, store: store), store: store)
        let baseline = try mixer.read(at: 4800, count: 2)[0]
        let lowered = try mixer.read(at: 42000, count: 2)[0]
        try check(abs(baseline - 0.08) < 0.001 && abs(lowered / baseline - FilmMixer.floor) < 0.001)
        var hidden = book
        hidden.pages[0].artwork.layers[2].pose.visible = false
        try check(try FilmPlan(book: hidden, draft: draft, store: store).sounds.count == 3)
        var invalid = draft
        invalid.scenes[0].cues[0].takes[0].clips[0].lower = -1
        try check((try? invalid.validate()) == nil)
        try check(!mono.ref.isMovie && !mono.ref.isImage && !Media(image: mono.ref).valid)
        print("✓ Film v4 offline archive, marks, timing, role binding, mono resampling, ducking, invisible layers")
        try await filmMetalFrames(book, store: store)
        try await filmSpeech(root)
        try await filmAdvanced(root, book, store: store)
    }
}
