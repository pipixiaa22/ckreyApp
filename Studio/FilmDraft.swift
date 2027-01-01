import CoreGraphics
import Foundation

/// Everything on the timeline is measured in stereo sample frames, not device
/// clock ticks or video frames. Rounding only happens at import and display.
enum FilmClock {
    static let rate = 48_000
    static let fps = 30
    static let frame = rate / fps
    static let limit = rate * 60 * 60 * 12
    static func samples(_ seconds: Double) -> Int {
        guard seconds.isFinite else { return 0 }
        return Int((max(-43200, min(43200, seconds)) * Double(rate)).rounded())
    }
    static func seconds(_ samples: Int) -> Double { Double(samples) / Double(rate) }
    static func time(_ samples: Int) -> String {
        let s = max(0, samples) / 480
        return String(format: "%02d:%02d.%02d", s / 6000, s / 100 % 60, s % 100)
    }
    static func frameIndex(_ samples: Int) -> Int { (max(0, samples) + frame - 1) / frame }
}

enum FilmRatio: String, Codable, CaseIterable {
    case portrait = "竖屏 9∶16"
    case landscape = "横屏 16∶9"
    case original = "跟随首页"
    func size(_ first: CGSize, edge: Int = 1920) -> CGSize {
        let aspect: CGFloat
        switch self {
        case .portrait: aspect = 9 / 16
        case .landscape: aspect = 16 / 9
        case .original: aspect = first.width / max(first.height, 1)
        }
        func even(_ x: CGFloat) -> CGFloat { max(2, (x / 2).rounded() * 2) }
        let long = CGFloat(edge)
        return aspect > 1
            ? CGSize(width: long, height: even(long / aspect))
            : CGSize(width: even(long * aspect), height: long)
    }
}

enum FilmTransition: String, Codable, CaseIterable {
    case dissolve = "交叉叠化"
    case black = "淡黑"
    case cut = "硬切"
}

enum FilmDisplay: String, Codable, CaseIterable {
    case letters = "逐字"
    case sentence = "整句"
    case always = "常驻"
}

struct FilmVoice: Codable, Equatable {
    var id: String
    var name: String
    var model: String
    var stability = 0.5
    var similarity = 0.75
    var speed: Double?
    var style: Double?
    var speakerBoost: Bool?
    var usesTags: Bool { model == "eleven_v3" || model == "eleven_v4" }
    var valid: Bool {
        !id.isEmpty && !model.isEmpty && (0...1).contains(stability) && (0...1).contains(similarity)
            && (0.7...1.2).contains(speed ?? 1) && (0...1).contains(style ?? 0)
    }

    mutating func use(_ value: SpeechModel) {
        model = value.id
        if !value.supportsSpeed { speed = nil }
        if !value.supportsSpeed || value.can_use_style != true { style = nil }
        if !value.supportsSpeed || value.can_use_speaker_boost != true { speakerBoost = nil }
        if model == "eleven_v3" { stability = (stability * 2).rounded() / 2 }
    }
}

struct FilmRole: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var voice: FilmVoice?
}

struct FilmSource: Codable, Equatable, Identifiable {
    var id: AssetRef { ref }
    var ref: AssetRef
    var name: String
    var length: Int
    var valid: Bool { ref.valid && ref.isAudio && (1...FilmClock.limit).contains(length) }
}

struct FilmClip: Codable, Equatable, Identifiable {
    var id = UUID()
    var source: FilmSource
    var lower: Int
    var upper: Int
    /// First source-text offset covered by this clip, measured in UTF-16.
    var textStart: Int
    init(_ source: FilmSource, from: Int = 0, to: Int? = nil, textStart: Int = 0) {
        self.source = source
        lower = from
        upper = to ?? source.length
        self.textStart = textStart
    }
    var length: Int { upper - lower }
    var valid: Bool {
        source.valid && lower >= 0 && upper > lower && upper <= source.length && (0...1_000_000).contains(textStart)
    }
}

/// Relative time for a complete, displayed grapheme. Negative offsets are
/// allowed in the inspector but never in a saved anchor.
struct FilmMark: Codable, Equatable {
    var offset: Int
    var sample: Int
}

struct FilmTake: Codable, Equatable, Identifiable {
    var id = UUID()
    var clips: [FilmClip]
    var transcript: String
    var voice: FilmVoice?
    var requestKey: String?
    var alignment: AssetRef?
    var createdAt: Date?
    var systemVoice: String?
    var length: Int { clips.reduce(0) { $0 + $1.length } }
    var refs: Set<AssetRef> {
        var result = Set(clips.map { $0.source.ref })
        if let alignment { result.insert(alignment) }
        return result
    }
    var valid: Bool {
        guard !clips.isEmpty, clips.count <= 512, clips.allSatisfy(\.valid), length <= FilmClock.limit,
            Set(clips.map(\.id)).count == clips.count, clips.first?.textStart == 0,
            zip(clips, clips.dropFirst()).allSatisfy({ $0.textStart < $1.textStart }),
            voice?.valid != false
        else { return false }
        if let alignment { return alignment.valid && alignment.isTiming }
        return true
    }
}

struct FilmMusic: Codable, Equatable {
    var clip: FilmClip
    var start = 0
    var gain = 0.32
    var fadeIn = 24_000
    var fadeOut = 48_000
    var loop = false
    var duck = true
    var valid: Bool {
        clip.valid && (0...FilmClock.limit).contains(start) && (0...2).contains(gain)
            && (0...FilmClock.limit).contains(fadeIn) && (0...FilmClock.limit).contains(fadeOut)
    }
}

struct FilmTarget: Codable, Equatable, Hashable {
    let layer: UUID?  // nil identifies the two fixed meme captions
    let lobe: Int
    let lobes: Int
    func lookup(_ art: Artwork) -> (text: String, hidden: Bool, box: CGRect)? {
        if let layer {
            guard let item = art.element(.layer(layer)), case .bubble(let b) = item.content,
                lobes == max(1, b.lobeCount), b.textBoxes.indices.contains(lobe)
            else { return nil }
            return (b.string(lobe), !item.pose.visible, b.textBoxes[lobe].applying(item.pose.transform))
        }
        guard let text = art.meme, text.indices.contains(lobe), art.memeRects.indices.contains(lobe) else { return nil }
        return (text[lobe], false, art.memeRects[lobe])
    }
}

struct FilmCue: Codable, Identifiable, Equatable {
    var id = UUID()
    var target: FilmTarget?  // no target = voiceover
    var text: String
    var pronunciation: String?
    var role: UUID?
    var voice: FilmVoice?
    var display = FilmDisplay.letters
    var entrance: FilmEntrance?
    var karaoke: FilmKaraoke?
    var silent = false
    var silentDuration: Int?
    var gap: Int?
    func pause(first: Bool) -> Int { gap ?? (first ? 0 : 9600) }
    var fadeOut = false
    var gain = 1.0
    var takes: [FilmTake] = []
    var chosen: UUID?
    var anchors: [FilmMark] = []
    var offset = 0
    var continuous: UUID?
    var trailingSilence = 0
    var needsReview = false
    var reading: String { pronunciation?.isEmpty == false ? pronunciation! : text }
    var take: FilmTake? { takes.first { $0.id == chosen } }
    var active: FilmTake? { silent ? nil : take }
    var estimatedLength: Int {
        let count = text.lazy.filter { !$0.isWhitespace && !$0.isPunctuation }.count
        return silentDuration ?? max(48_000, min(count, 3600) * 9600)
    }
    var duration: Int { active?.length ?? estimatedLength }
    var pending: Bool { !silent && take == nil }
    var stale: Bool { !silent && (needsReview || (take != nil && take?.transcript != reading)) }
    var state: String {
        if silent { return "静默" }
        if stale { return "待更新" }
        if let take {
            if take.systemVoice != nil { return "系统试配" }
            return take.voice == nil ? "录音" : "已生成"
        }
        return "待配音"
    }
    var valid: Bool {
        guard (0...2).contains(gain), (0...FilmClock.limit).contains(gap ?? 0),
            (0...FilmClock.limit).contains(trailingSilence),
            (1...FilmClock.limit).contains(silentDuration ?? 1),
            (-FilmClock.limit...FilmClock.limit).contains(offset), text.utf16.count <= 1_000_000,
            voice?.valid != false, takes.allSatisfy(\.valid), Set(takes.map(\.id)).count == takes.count,
            chosen == nil || take != nil, anchors.count <= 100_000
        else { return false }
        if let target, !(1...3).contains(target.lobes) || !(0..<target.lobes).contains(target.lobe) { return false }
        let boundaries = anchors.isEmpty ? Set<Int>() : text.graphemeBoundaries
        let length = text.utf16.count
        var previous = FilmMark(offset: -1, sample: -1)
        for anchor in anchors {
            guard anchor.offset > previous.offset, anchor.sample >= previous.sample, anchor.sample >= 0,
                anchor.sample <= FilmClock.limit, anchor.offset < length, boundaries.contains(anchor.offset)
            else { return false }
            previous = anchor
        }
        return true
    }
    mutating func adopt(_ version: FilmTake) {
        if let i = takes.firstIndex(where: { $0.id == version.id }) {
            takes[i] = version
        } else {
            takes.append(version)
        }
        if chosen != version.id {
            anchors.removeAll()
            offset = 0
            continuous = nil
        }
        chosen = version.id
        needsReview = false
        silent = false
    }
}

struct FilmScene: Codable, Equatable, Identifiable {
    var id = UUID()
    var page: UUID
    var cues: [FilmCue] = []
    var lead = 24_000
    var tail = 28_800
    var emptyDuration = 96_000
    var transition = FilmTransition.dissolve
    var transitionLength = 14_400
    var fill = false
    var panX = 0.0
    var panY = 0.0
    var stillTime: Int?
    var ordered = false
    var camera: FilmCamera?

    init(_ page: PublicationPage) {
        self.page = page.id
        cues = Self.targets(page.artwork, includeLabels: false)
        ordered = cues.count < 2
    }

    static func targets(_ art: Artwork, includeLabels: Bool) -> [FilmCue] {
        var result = [FilmCue]()
        for item in art.layers.reversed() where item.pose.visible {
            guard case .bubble(let b) = item.content, includeLabels || b.tailed else { continue }
            let count = max(1, b.lobeCount)
            for index in 0..<count {
                let text = b.string(index)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result.append(FilmCue(target: FilmTarget(layer: item.id, lobe: index, lobes: count), text: text))
                }
            }
        }
        if includeLabels {
            for (index, text) in (art.meme ?? []).enumerated() where !text.isEmpty {
                result.append(FilmCue(target: FilmTarget(layer: nil, lobe: index, lobes: 2), text: text))
            }
        }
        return result
    }

    func contentRect(_ art: Artwork, size: CGSize) -> CGRect {
        let scale = fill ? art.rect.size.cover(size) : art.rect.size.fit(size)
        let scaled = art.rect.size.scaled(scale)
        let delta = CGPoint(x: (size.width - scaled.width) * 0.5, y: (size.height - scaled.height) * 0.5)
        return CGRect(
            x: delta.x * (1 + (fill ? panX : 0)), y: delta.y * (1 + (fill ? panY : 0)),
            width: scaled.width, height: scaled.height)
    }
    func map(_ box: CGRect, art: Artwork, size: CGSize) -> CGRect {
        let rect = contentRect(art, size: size)
        return box.offsetBy(dx: -art.rect.minX, dy: -art.rect.minY)
            .applying(.init(scaleX: rect.width / art.rect.width, y: rect.height / art.rect.height))
            .offsetBy(dx: rect.minX, dy: rect.minY)
    }
    var valid: Bool {
        let spans = [lead, tail, emptyDuration, transitionLength, stillTime ?? 0]
        return spans.allSatisfy { (0...FilmClock.limit).contains($0) } && emptyDuration >= FilmClock.frame
            && camera?.valid != false && (-1...1).contains(panX) && (-1...1).contains(panY)
            && cues.allSatisfy(\.valid) && Set(cues.compactMap(\.target)).count == cues.compactMap(\.target).count
    }
}

struct FilmDraft: Codable, Equatable, Identifiable {
    var id = UUID()
    var scenes: [FilmScene]
    var roles: [FilmRole] = []
    var music: FilmMusic?
    var effects: [FilmEffect]?
    var inbox: [FilmSource] = []
    var ratio = FilmRatio.portrait
    var boxFade = 9600
    var bitrate = 8_000_000
    var outputEdge: Int?

    init(pages: [PublicationPage]) { scenes = pages.map(FilmScene.init) }
    var cues: [FilmCue] { scenes.flatMap(\.cues) }
    var refs: Set<AssetRef> {
        var result = Set(inbox.map(\.ref))
        if let music { result.insert(music.clip.source.ref) }
        for effect in effects ?? [] { result.insert(effect.clip.source.ref) }
        for cue in cues { for take in cue.takes { result.formUnion(take.refs) } }
        return result
    }
    func role(_ cue: FilmCue) -> FilmRole? { roles.first { $0.id == cue.role } }
    func voice(_ cue: FilmCue) -> FilmVoice? { cue.voice ?? role(cue)?.voice }
    func location(_ id: UUID) -> (scene: Int, cue: Int)? {
        for (s, scene) in scenes.enumerated() {
            if let c = scene.cues.firstIndex(where: { $0.id == id }) { return (s, c) }
        }
        return nil
    }
    mutating func edit(_ id: UUID, change: (inout FilmCue) -> Void) {
        guard let (s, c) = location(id) else { return }
        change(&scenes[s].cues[c])
    }
    mutating func reconcile(with book: Publication) {
        let pages = Dictionary(uniqueKeysWithValues: book.pages.map { ($0.id, $0.artwork) })
        for i in scenes.indices {
            guard let art = pages[scenes[i].page] else { continue }
            for j in scenes[i].cues.indices {
                var cue = scenes[i].cues[j]
                guard let target = cue.target, let actual = target.lookup(art), actual.text != cue.text else {
                    continue
                }
                let previousReading = cue.reading
                cue.text = actual.text
                cue.anchors.removeAll()
                if cue.take != nil && cue.reading != previousReading { cue.needsReview = true }
                scenes[i].cues[j] = cue
            }
        }
    }
    func validate() throws {
        let roleIDs = Set(roles.map(\.id))
        let lines = cues
        let lineIDs = Set(lines.map(\.id))
        let effects = self.effects ?? []
        guard effects.count <= 4096, Set(effects.map(\.id)).count == effects.count,
            effects.allSatisfy({ $0.valid && ($0.cue.map(lineIDs.contains) ?? true) }),
            !scenes.isEmpty, scenes.count <= 4096, lines.count <= 50_000,
            (0...480_000).contains(boxFade), (1_000_000...64_000_000).contains(bitrate),
            [1280, 1920, 3840].contains(outputEdge ?? 1920),
            Set(scenes.map(\.id)).count == scenes.count, Set(scenes.map(\.page)).count == scenes.count,
            lineIDs.count == lines.count, roleIDs.count == roles.count,
            roles.allSatisfy({ !$0.name.isEmpty && $0.voice?.valid != false }),
            lines.allSatisfy({ $0.role == nil || roleIDs.contains($0.role!) }),
            scenes.allSatisfy(\.valid), inbox.allSatisfy(\.valid), music?.valid != false
        else { throw StudioError("视频草稿包含重复标识、无效的声音或时间范围。") }
    }
}

extension Publication {
    func comicOnly() -> Publication { Publication(pages: pages) }

    /// Export exactly one scene. Never implicitly include the project-wide
    /// music, the other pages' audio candidates or unassigned recordings.
    func singlePage(_ page: PublicationPage, withVoice: Bool) -> Publication {
        var copy = Publication(pages: [page])
        if withVoice, var film, var scene = film.scenes.first(where: { $0.page == page.id }) {
            scene.cues = scene.cues.filter { $0.target == nil || $0.target?.lookup(page.artwork)?.hidden == false }
            for i in scene.cues.indices {
                scene.cues[i].takes = scene.cues[i].take.map { [$0] } ?? []
                scene.cues[i].continuous = nil
            }
            film.scenes = [scene]
            film.roles.removeAll { role in !scene.cues.contains { $0.role == role.id } }
            film.music = nil
            let cueIDs = Set(scene.cues.map(\.id))
            let retained = film.effects?.filter { $0.cue.map(cueIDs.contains) == true } ?? []
            film.effects = retained.isEmpty ? nil : retained
            film.inbox = []
            copy.film = film
        }
        return copy
    }
}
