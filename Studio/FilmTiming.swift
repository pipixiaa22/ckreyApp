import Foundation

/// Returned times are retained separately from the user's editable anchors.
/// Stored times are relative to the decoded, trimmed take (not the whole book).
struct FilmAlignment: Codable, Equatable {
    struct Unit: Codable, Equatable {
        var text: String
        var start: Int
        var end: Int
        var loss: Double?
        var confidence: Double?
        var review: Bool?
    }
    var units: [Unit]
    var words: [Unit] = []
    var loss: Double?
    var normalized: Bool = false
    var onDevice: Bool?

    func validate(length: Int) throws {
        guard !units.isEmpty, units.count <= 500_000, words.count <= 500_000 else {
            throw StudioError("配音没有可用的时间标记。")
        }
        for list in [units, words] {
            var previous = 0
            for token in list {
                guard !token.text.isEmpty, token.start >= previous, token.end >= token.start,
                    token.end <= length + 4800, token.loss?.isFinite != false,
                    token.confidence.map({ (0...1).contains($0) }) != false
                else {
                    throw StudioError("时间标记超出录音或次序异常。请手动校准。")
                }
                previous = token.start
            }
        }
    }
    func store(in assets: AssetStore, length: Int) throws -> AssetRef {
        try validate(length: length)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var bytes = try encoder.encode(self)
        guard bytes.count <= 32 * 1024 * 1024 else { throw StudioError("时间表太长，请分段对齐。") }
        return try assets.ingest(ext: "timing") {
            defer { bytes = Data() }
            return bytes
        }
    }
    static func read(_ ref: AssetRef, store: AssetStore, length: Int) throws -> FilmAlignment {
        let url = try store.url(ref)
        guard ref.isTiming, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size <= 32 * 1024 * 1024
        else { throw StudioError("配音时间表无效。") }
        let result = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        try result.validate(length: length)
        return result
    }

    func slice(_ range: Range<Int>) -> FilmAlignment {
        func cut(_ list: [Unit]) -> [Unit] {
            list.compactMap { unit in
                guard range.contains(unit.start) else { return nil }
                return Unit(
                    text: unit.text, start: unit.start - range.lowerBound,
                    end: min(range.upperBound, unit.end) - range.lowerBound, loss: unit.loss,
                    confidence: unit.confidence, review: unit.review)
            }
        }
        return .init(units: cut(units), words: cut(words), loss: loss, normalized: normalized, onDevice: onDevice)
    }
}

struct FilmTextTiming {
    struct Letter {
        let offset: Int
        let value: Character
        let key: String
    }
    let marks: [FilmMark]
    let uncertain: [Int]
    let clipped: Bool

    // Ambiguous readings deserve review even at high ASR confidence.
    private static func risky(_ c: Character) -> Bool {
        c.isNumber || "¥￥$£€%％〇两十百千万亿啪砰咚嘭哐哗咔嚓轰喵汪嗖嗡叮咣铛咯噗嘀嘟哒咻嘶噼咕咩嗷呜哼呃嗯".contains(c)
    }

    static func letters(_ text: String) -> [Letter] {
        var offset = 0
        return text.map { c in
            defer { offset += c.utf16.count }
            let key =
                c.isPunctuation || c.isWhitespace
                ? ""
                : String(c).folding(
                    options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "zh_CN"))
            return Letter(offset: offset, value: c, key: key)
        }
    }

    /// Linear, bounded-lookahead alignment. Exact passages keep their measured
    /// times even if a name or a numeral elsewhere was read differently.
    static func match(_ source: [Letter], to timing: FilmAlignment) -> ([Int: Int], [Int]) {
        let input = source.filter { !$0.key.isEmpty }
        var spoken = [(key: String, sample: Int, review: Bool)]()
        // A provider can split an emoji or combining sequence across entries.
        // Rejoin before grapheme segmentation and map the start back to the unit.
        let joined = timing.units.map(\.text).joined()
        var cursor = 0
        var end = timing.units.first?.text.utf16.count ?? 0
        for letter in letters(joined) where !letter.key.isEmpty {
            while letter.offset >= end && cursor + 1 < timing.units.count {
                cursor += 1
                end += timing.units[cursor].text.utf16.count
            }
            let word = timing.units[cursor]
            let review = word.review == true || (word.confidence.map { $0 < 0.65 } ?? false)
            spoken.append((letter.key, word.start, review))
        }
        var i = 0
        var j = 0
        var result = [Int: Int]()
        var uncertain = [Int]()
        while i < input.count && j < spoken.count {
            if input[i].key == spoken[j].key {
                result[input[i].offset] = spoken[j].sample
                if spoken[j].review || (timing.onDevice == true && Self.risky(input[i].value)) {
                    uncertain.append(input[i].offset)
                }
                i += 1
                j += 1
                continue
            }
            var next: (Int, Int)?
            for distance in 1...24 {
                for a in 0...distance where i + a < input.count && j + distance - a < spoken.count {
                    if input[i + a].key == spoken[j + distance - a].key {
                        next = (a, distance - a)
                        break
                    }
                }
                if next != nil { break }
            }
            let (di, dj) = next ?? (input.count - i, spoken.count - j)
            let part = input[i..<(i + di)]
            let digits =
                dj > 0 && !part.isEmpty
                && part.allSatisfy { $0.value.isNumber || "¥￥$£€%％".contains($0.value) }
                && spoken[j..<(j + dj)].allSatisfy { token in
                    token.key.allSatisfy { $0.isNumber || "零两〇点十百千万亿块元角分美金人民币年月日号负".contains($0) }
                }
            for (n, letter) in part.enumerated() {
                // Keep a normalized number together. For an unrecognized
                // phrase, spread estimates over the measured word interval.
                if dj > 0 {
                    let start = spoken[j].sample
                    if timing.onDevice == true && !digits && di > 1 {
                        let end = j + dj < spoken.count ? spoken[j + dj].sample : timing.units.last?.end ?? start
                        result[letter.offset] = start + max(0, end - start) * n / di
                    } else {
                        result[letter.offset] = start
                    }
                }
                if !digits || dj == 0 || timing.onDevice == true { uncertain.append(letter.offset) }
            }
            if di == 0 && i < input.count { uncertain.append(input[i].offset) }
            i += di
            j += dj
        }
        uncertain.append(contentsOf: input.dropFirst(i).map(\.offset))
        if j < spoken.count, let last = input.last { uncertain.append(last.offset) }
        return (result, uncertain)
    }

    init(cue: FilmCue, alignment: FilmAlignment?) {
        let source = Self.letters(cue.text)
        let meaningful = source.filter { !$0.key.isEmpty }
        let length = cue.duration
        var (times, issues) = alignment.map { Self.match(source, to: $0) } ?? ([:], [])
        if cue.active != nil, alignment == nil, cue.display == .letters {
            issues = meaningful.map(\.offset)
        }
        var anchors = [Int: Int]()
        // Switching to a silent take must not invalidate its saved
        // recording-specific marks or carry a stale trim into the preview.
        let usingMarks = !(cue.silent && cue.take != nil)
        if usingMarks { for item in cue.anchors { anchors[item.offset] = item.sample } }
        if let take = cue.active, take.clips.count > 1 {
            var t = 0
            for clip in take.clips {
                if anchors[clip.textStart] == nil { anchors[clip.textStart] = t }
                t += clip.length
            }
        }
        // A tapped interval retimes that region only. Preserve original timing
        // between measured words elsewhere; distribute unmeasured gaps evenly.
        var keys = meaningful.enumerated().compactMap { index, letter in
            anchors[letter.offset].map { (index, $0) }
        }
        if let first = keys.first, first.0 != 0 { keys.insert((0, 0), at: 0) }
        if !keys.isEmpty { keys.append((meaningful.count, length)) }
        for (a, b) in zip(keys, keys.dropFirst()) where b.0 > a.0 {
            let start = times[meaningful[a.0].offset] ?? 0
            let stop = b.0 < meaningful.count ? times[meaningful[b.0].offset] ?? start : length
            for n in a.0..<b.0 {
                let key = meaningful[n].offset
                let factor: Double
                if let t = times[key], stop > start {
                    factor = max(0, min(1, Double(t - start) / Double(stop - start)))
                } else {
                    factor = Double(n - a.0) / Double(b.0 - a.0)
                }
                times[key] = a.1 + Int(Double(b.1 - a.1) * factor)
            }
        }
        var index = 0
        while index < meaningful.count {
            if times[meaningful[index].offset] != nil {
                index += 1
                continue
            }
            let first = index
            while index < meaningful.count && times[meaningful[index].offset] == nil { index += 1 }
            let l = first == 0 ? 0 : first - 1
            let t0 = times[meaningful[l].offset] ?? 0
            let t1 = index < meaningful.count ? times[meaningful[index].offset] ?? length : length
            for n in first..<index {
                times[meaningful[n].offset] = t0 + (t1 - t0) * (n - l) / max(1, index - l)
            }
        }
        var previous = meaningful.first.flatMap { times[$0.offset] } ?? 0
        var outside = false
        var values = [FilmMark]()
        for letter in source {
            if let value = anchors[letter.offset] ?? times[letter.offset] { previous = max(previous, value) }
            let sample = previous + (usingMarks ? cue.offset : 0)
            if sample < 0 || sample >= length { outside = true }
            values.append(FilmMark(offset: letter.offset, sample: max(0, min(length - 1, sample))))
        }
        marks = cue.display == .sentence ? values.first.map { [$0] } ?? [] : values
        uncertain = cue.display == .letters ? issues.filter { anchors[$0] == nil } : []
        clipped = outside && cue.display != .always && cue.target != nil
    }
}

/// One immutable compilation drives preview, scrubbing, export and the audio
/// mixer. All ranges are half-open. A cut between continuous clips never adds
/// a pause to the original recording.
struct FilmPlan {
    struct Line {
        let cue: FilmCue
        let pause: Int
        let box: Int
        let start: Int
        let end: Int
        let timing: FilmTextTiming
    }
    struct Shot {
        let scene: FilmScene
        let page: PublicationPage
        let number: Int
        let start: Int
        let end: Int
        let next: Int
        let lines: [Line]
        var motion: FilmCameraPath?
        var transitionDuration: Int { next - end }
        var duration: Int { next - start }
    }
    struct Sound {
        let clip: FilmClip
        let gain: Double
        let start: Int
        var end: Int { start + clip.length }
    }
    struct Effect: Identifiable {
        let id: UUID
        let start: Int
        let end: Int
        let sound: Sound
    }
    let effects: [Effect]
    let shots: [Shot]
    let sounds: [Sound]
    let music: FilmMusic?
    let fonts: FontInventory
    var bitrate: Int
    let size: CGSize
    let duration: Int
    let blockers: [String]
    let notes: [String]
    var frames: Int { FilmClock.frameIndex(duration) }
    var encodedLength: Int { frames * FilmClock.frame }
    var hasSound: Bool { !sounds.isEmpty || !effects.isEmpty || music != nil }
    var estimatedBytes: Int64 { Int64((Double(bitrate) + (hasSound ? 192000 : 0)) * FilmClock.seconds(duration) / 8) }

    func shotIndex(at sample: Int) -> Int {
        var lo = 0
        var hi = shots.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if shots[mid].next <= sample { lo = mid + 1 } else { hi = mid }
        }
        return min(lo, shots.count - 1)
    }

    init(book: Publication, draft: FilmDraft, store: AssetStore, edge: Int? = nil) throws {
        try draft.validate()
        fonts = RenderFonts.shared.snapshot
        let pages = Dictionary(uniqueKeysWithValues: book.pages.map { ($0.id, $0) })
        let numbers = book.pageNumbers
        let output = draft.ratio.size(
            pages[draft.scenes[0].page]?.artwork.rect.size ?? book.cover.rect.size,
            edge: edge ?? draft.outputEdge ?? 1920)
        var shots = [Shot]()
        var sounds = [Sound]()
        var problems = [String]()
        var notes = [String]()
        if output.width * output.height > 9_000_000 {
            problems.append("当前画幅超过编码像素上限。请选择 1,920 像素长边，或改用横屏或竖屏 4K。")
        }
        if draft.cues.contains(where: { $0.active?.systemVoice != nil }) {
            notes.append("仍有系统试配音，请在使用成片前核对音色使用权或换成正式录音。")
        }
        let active = draft.scenes.compactMap { scene -> (FilmScene, PublicationPage, [FilmCue])? in
            guard let page = pages[scene.page] else {
                problems.append("有页面已移除，请在镜头列表重新选页或撤销删除。")
                return nil
            }
            let cues = scene.cues.filter { cue in
                guard let target = cue.target else { return true }
                guard let actual = target.lookup(page.artwork), actual.text == cue.text, !actual.text.isEmpty else {
                    problems.append("「\(cue.text.prefix(12))」需要重新绑定或确认新稿。")
                    return false
                }
                if actual.hidden { notes.append("已跳过隐藏对白「\(cue.text.prefix(10))」。") }
                return !actual.hidden
            }
            return (scene, page, cues)
        }
        guard !active.isEmpty else { throw StudioError("请至少选择一页有效画面。") }
        var cursor = 0
        func linked(_ a: FilmCue?, _ b: FilmCue?) -> Bool {
            guard let a, let b, let group = a.continuous, group == b.continuous,
                let left = a.active?.clips.last, let right = b.active?.clips.first
            else { return false }
            return left.source.ref == right.source.ref && left.upper == right.lower
        }
        for (index, part) in active.enumerated() {
            try Task.checkCancellation()
            let (scene, page, cues) = part
            let number = numbers[page.id] ?? 1
            let previous = index > 0 ? active[index - 1].2.last : nil
            let following = index + 1 < active.count ? active[index + 1].2.first : nil
            let before = linked(previous, cues.first)
            let after = linked(cues.last, following)
            let first = cursor
            if !page.artwork.videos.isEmpty && scene.stillTime == nil {
                problems.append("第 \(number) 页含视频，请先确认静帧时间。")
            }
            if !scene.ordered && cues.count > 1 { notes.append("第 \(number) 页有多句对白，请检查顺序。") }
            var lines = [Line]()
            var shown = Set<UUID>()
            if cues.isEmpty { cursor += scene.emptyDuration } else if !before { cursor += scene.lead }
            for (i, cue) in cues.enumerated() {
                let prefix = "第 \(number) 页第 \(i + 1) 句"
                if cue.stale { problems.append("\(prefix)已修改，请重配、确认沿用或静默。") }
                if cue.pending { notes.append("\(prefix)待配音，将以无声效果呈现。") }
                if let target = cue.target, let value = target.lookup(page.artwork) {
                    if let layer = target.layer, let item = page.artwork.element(.layer(layer)),
                        case .bubble(let b) = item.content, !b.usesNewLayout, b.fit_mode, !b.fit_display.isEmpty
                    {
                        let original = value.text.filter { !$0.isWhitespace }
                        let fitted = b.fit_display.map(\.text).joined().filter { !$0.isWhitespace }
                        if original.lowercased() != fitted.lowercased() {
                            notes.append("\(prefix)旧版自定义断行与原文不一致，将按整句显示。")
                        }
                    }
                    if (scene.camera ?? .static) == .static, !CGRect(origin: .zero, size: output).contains(
                        scene.map(value.box, art: page.artwork, size: output))
                    {
                        notes.append("\(prefix)超出取景范围。")
                    }
                }
                let contiguous = i == 0 ? before : linked(cues[i - 1], cue)
                let gap = contiguous ? 0 : cue.pause(first: i == 0)
                cursor += gap
                let needsBody = cue.target?.layer.map { shown.insert($0).inserted } ?? (cue.target != nil)
                let fade = needsBody && cue.display != .always ? draft.boxFade : 0
                let box = contiguous ? max(first, cursor - fade) : cursor
                if !contiguous { cursor += fade }
                let start = cursor
                var alignment: FilmAlignment?
                if let take = cue.active {
                    if let ref = take.alignment {
                        do { alignment = try FilmAlignment.read(ref, store: store, length: take.length) } catch {
                            problems.append("\(prefix)的时间数据无法读取，请重新校准。")
                        }
                    }
                    for clip in take.clips {
                        sounds.append(Sound(clip: clip, gain: cue.gain, start: cursor))
                        cursor += clip.length
                    }
                } else {
                    cursor += cue.estimatedLength
                }
                let timing = FilmTextTiming(cue: cue, alignment: alignment)
                if timing.clipped { problems.append("\(prefix)字标超出录音范围，请调整偏移。") }
                if cue.target != nil && !timing.uncertain.isEmpty { notes.append("\(prefix)含估算字标，请试听校准。") }
                lines.append(Line(cue: cue, pause: gap, box: box, start: start, end: cursor, timing: timing))
                guard cursor <= FilmClock.limit else { throw StudioError("成片总时长超过 12 小时，请分段制作。") }
            }
            if !cues.isEmpty && !after { cursor += scene.tail }
            let transition = index < active.count - 1 && scene.transition != .cut ? scene.transitionLength : 0
            let end: Int
            if after {
                // Use only known trailing silence. With manual cuts there is
                // no proof of silence, so preserve the audio with a hard cut.
                let spare = cues.last?.trailingSilence ?? 0
                let allowed = min(transition, spare, (lines.last?.cue.duration ?? 1) - 1)
                end = cursor - allowed
                if allowed < transition { notes.append("第 \(number) 页连续录音，已缩短转场并保留原声。") }
            } else {
                end = cursor
                cursor += transition
            }
            guard cursor <= FilmClock.limit else { throw StudioError("时间线过长，请减少页面或停顿。") }
            var shot = Shot(scene: scene, page: page, number: number, start: first, end: end, next: cursor, lines: lines)
            shot.motion = FilmCameraPath(shot)
            if scene.camera == .panelTour && shot.motion == nil {
                notes.append("第 \(number) 页没有可用分格，已使用静态取景。")
            }
            if shot.motion != nil {
                for (i, line) in lines.enumerated() {
                    guard let box = line.cue.target?.lookup(page.artwork)?.box else { continue }
                    let bounds = CGRect(origin: .zero, size: output).padded(0.5)
                    if [line.start, line.end - 1].contains(where: { !bounds.contains(shot.map(box, at: $0, size: output)) }) {
                        notes.append("第 \(number) 页第 \(i + 1) 句运镜时可能超出取景范围。")
                    }
                }
            }
            shots.append(shot)
        }
        var scheduled = [Effect]()
        if let effects = draft.effects, !effects.isEmpty {
            let starts = Dictionary(uniqueKeysWithValues: shots.flatMap(\.lines).map { ($0.cue.id, $0.start) })
            for effect in effects {
                var start = effect.offset
                if let anchor = effect.cue {
                    guard let at = starts[anchor] else {
                        notes.append("音效「\(effect.clip.source.name)」绑定的对白未启用，已跳过。")
                        continue
                    }
                    start += at
                }
                let stop = min(cursor, start + effect.clip.length)
                guard stop > max(0, start) else {
                    notes.append("音效「\(effect.clip.source.name)」在成片范围外，已跳过。")
                    continue
                }
                var clip = effect.clip
                if start < 0 { clip.lower -= start; start = 0 }
                clip.upper = clip.lower + stop - start
                scheduled.append(Effect(id: effect.id, start: start, end: stop,
                    sound: Sound(clip: clip, gain: effect.gain, start: start)))
            }
        }
        effects = scheduled.sorted { $0.start < $1.start }
        self.shots = shots
        self.sounds = sounds
        self.notes = notes
        self.blockers = problems
        size = output
        bitrate = draft.bitrate
        duration = cursor
        music = draft.music
    }
}
