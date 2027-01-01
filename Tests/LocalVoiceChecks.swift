import AVFoundation
import Foundation
import Speech

extension Checks {
    // The player is driven by a manual render loop. Waiting for playback
    // completion before starting that loop would deadlock it.
    private static func enqueue(_ source: AVAudioPCMBuffer, on player: AVAudioPlayerNode) {
        player.scheduleBuffer(source, completionHandler: nil)
    }

    static func voiceInput(_ root: URL, verifyTap: Bool = false) async throws {
        try check(VoiceMeter(peak: 0).fraction == 0 && VoiceMeter(peak: 1.5).fraction == 1)
        try check((0.48...0.51).contains(VoiceMeter(peak: 0.03).fraction))
        let received = try AssetStore(root.appendingPathComponent("adopted"))
        for (hz, channels) in [(48000.0, 1), (44100.0, 2)] {
            let scratch = try VoiceScratch()
            let url = scratch.directory.appendingPathComponent("模拟输入.wav")
            let format = AVAudioFormat(standardFormatWithSampleRate: hz, channels: AVAudioChannelCount(channels))!
            let writer = try VoicePCMWriter(url, format: format, streaming: true)
            let engine = AVAudioEngine(), player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            let block = AVAudioFrameCount(hz / 10)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
            let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block * 10)!
            source.frameLength = source.frameCapacity
            for c in 0..<channels {
                for i in 0..<Int(source.frameLength) {
                    let t = Double(i) / hz
                    source.floatChannelData![c][i] = t < 0.3 || t >= 0.7 ? 0 : Float(0.25 * sin(t * 1880))
                }
            }
            let tapURL = scratch.directory.appendingPathComponent("audio-tap.wav")
            let tap = verifyTap ? try VoicePCMWriter(tapURL, format: format, streaming: true) : nil
            // The main mixer can upmix mono to stereo. Capture the actual
            // source bus, as the microphone path does, before mixing.
            try tap?.install(on: player)
            enqueue(source, on: player)
            try engine.start()
            player.play()
            var peak: Float = 0
            for _ in 0..<10 {
                let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block)!
                try check(try engine.renderOffline(block, to: pcm) == .success)
                writer.append(pcm)
                peak = max(peak, try writer.meter().peak)
                try await Task.sleep(for: .milliseconds(5))
            }
            if let tap {
                for _ in 0..<200 where try tap.meter().seconds < 0.999 {
                    try await Task.sleep(for: .milliseconds(5))
                }
                player.removeTap(onBus: 0)
                try tap.finish()
                let stream = try AVAudioFile(forReading: tapURL)
                try check(stream.fileFormat.sampleRate == 48000 && stream.fileFormat.channelCount == channels)
                let verified = try LocalVoiceSample.prepare(tapURL, scratch: VoiceScratch(), name: "总线.wav")
                print("audio tap", hz, channels, "frames", stream.length, "range", verified.suggested as Any)
                try check(verified.suggested != nil && abs(stream.length - 48000) < 256)
            }
            player.stop()
            engine.stop()
            try writer.finish()
            let output = try AVAudioFile(forReading: url)
            try check(output.fileFormat.sampleRate == 48000 && output.fileFormat.channelCount == channels)
            let sample = try LocalVoiceSample.prepare(url, scratch: scratch, name: "本句.wav")
            guard let range = sample.suggested else { throw StudioError("未检测到测试音频") }
            print("pcm", hz, channels, "length", sample.source.length, "range", range, "peak", peak)
            try check(abs(sample.source.length - 48000) < 256 && peak > 0.20 && peak < 0.3)
            try check(abs(range.lowerBound - 11520) <= 480 && abs(range.upperBound - 39360) <= 480)
            let take = try sample.adopt(range, transcript: "测试", into: received)
            try check(take.length == range.count && take.clips[0].source.length == range.count)
            try check(!FileManager.default.fileExists(atPath: try received.url(sample.source.ref).path))
        }
    }

    static func systemVoice(_ root: URL) async throws {
        let inventory = SystemVoice.inventory()
        guard let chosen = SystemVoice.preferred(in: inventory) else { throw LocalVoiceIssue.noVoice }
        print("system voice", chosen.label, chosen.id)
        let script = "灯塔亮了，我们回家。"
        let result = try await chosen.synthesize(script, rate: 1)
        let source = try result.store.url(result.source.ref)
        let format = try AVAudioFile(forReading: source).fileFormat
        let hz = format.sampleRate
        print("system PCM", hz, format.channelCount, result.source.length, result.suggested as Any)
        try check(hz == 48000 && result.suggested != nil && result.source.length > 3000)
        if SFSpeechRecognizer.authorizationStatus() == .authorized {
            do {
                let aligned = try await DeviceAlignmentProvider(language: chosen.language, requestPermission: false)
                    .align(source, text: script)
                print("device recognized", aligned.units.count, "characters")
            } catch { print("device speech unavailable", error.localizedDescription) }
        } else { print("device Speech requires permission · no prompt issued") }
        print("✓ 系统音色输出为本地 48 kHz，未打开麦克风")
    }
}

private actor LocalAlignmentProbe: SpeechAlignmentProvider {
    var requested: URL?
    var frames = 0
    let delay: Bool
    init(delay: Bool = false) { self.delay = delay }
    func align(_ file: URL, text: String) async throws -> FilmAlignment {
        requested = file
        frames = try FilmAudioReader(file).length
        if delay { try await Task.sleep(for: .seconds(5)) }
        return try DeviceAlignmentProvider.map([
            .init(text: "灯", start: 480, end: 2600, confidence: 0.96),
            .init(text: "塔", start: 2880, end: 4800, confidence: 0.42),
            .init(text: "十二", start: 5200, end: 10000, confidence: 0.95),
            .init(text: "号", start: 10800, end: 13900, confidence: 0.97),
            .init(text: "砰", start: 16000, end: 19100, confidence: 0.94),
        ], script: text, length: frames)
    }
}

private actor CancelledInput: VoiceInput {
    var scratch: URL?
    var stopped = false
    func start(_ file: URL) async throws {
        scratch = file
        try Data("temporary".utf8).write(to: file)
    }
    func meter() throws -> VoiceMeter { .init(seconds: 0.1, peak: 0.5) }
    func finish() throws { stopped = true }
    func cancel() { stopped = true }
}

extension Checks {
    static func localAlignmentChecks(_ root: URL) async throws {
        let store = try AssetStore(root.appendingPathComponent("local-time"))
        let url = root.appendingPathComponent("time-input.wav")
        try FilmFixture.pulse(url, seconds: 1.3)
        try await MainActor.run {
            let request = DeviceAlignmentProvider.request(for: url, phrases: ["灯塔亮了"])
            try check(request.url == url && request.requiresOnDeviceRecognition)
            try check(!request.shouldReportPartialResults && request.taskHint == .dictation
                      && request.contextualStrings == ["灯塔亮了"])
        }
        let long = root.appendingPathComponent("long-input.wav")
        try FilmFixture.pulse(long, seconds: 45.5)
        var sections = [URL]()
        let padding = FilmClock.rate / 2
        let joined = try await DeviceAlignmentProvider.alignSections(long, text: "甲乙") { part, hints in
            sections.append(part)
            let leading = sections.count == 1
            let reader = try FilmAudioReader(part)
            let length = reader.length - 2 * padding
            try check(part != long && hints.isEmpty && length == (leading ? 45 * FilmClock.rate : FilmClock.rate / 2))
            try check(try reader.read(at: 0, count: padding).allSatisfy { $0 == 0 })
            try check(try reader.read(at: padding + length, count: padding).allSatisfy { $0 == 0 })
            return [.init(text: "前空白", start: 0, end: padding, confidence: 1),
                    .init(text: leading ? "甲" : "乙", start: padding + 960, end: padding + length + 1, confidence: 0.91),
                    .init(text: "后空白", start: padding + length, end: reader.length, confidence: 1)]
        }
        try check(sections.count == 2 && sections.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        try check(joined.words.map(\.start) == [960, 45 * FilmClock.rate + 960])
        try check(joined.words.last?.end == FilmClock.samples(45.5))
        print("✓ 系统请求仅限本机，45.5 秒录音分窗重定位、边界裁剪及临时文件清理")
        var calls = 0
        let corrected = try await DeviceAlignmentProvider.alignSections(url, text: "灯塔亮了，我们回家。") { part, phrases in
            calls += 1
            try check(try FilmAudioReader(part).length == FilmClock.samples(2.3))
            let tail = RecognizedWord(text: "我们回家", start: padding + 30000, end: padding + 62000, confidence: 0.95)
            if phrases.isEmpty { return [tail] }
            try check(phrases == ["灯塔亮了", "我们回家"])
            return [.init(text: "灯塔亮了", start: padding - 3000, end: padding + 28000, confidence: 0.87), tail]
        }
        try check(calls == 2 && corrected.words.map(\.start) == [0, 30000])
        try check(try FilmAudioReader(url).length == FilmClock.samples(1.3))
        let unchanged = try await DeviceAlignmentProvider.alignSections(url, text: "灯塔亮了") { _, hints in
            [.init(text: hints.isEmpty ? "灯塔亮" : "无关词", start: padding + 80, end: padding + 6000, confidence: 0.9)]
        }
        try check(unchanged.words.first?.text == "灯塔亮")
        let exact = try await DeviceAlignmentProvider.alignSections(url, text: "灯塔") { _, hints in
            try check(hints.isEmpty)
            return [.init(text: "灯", start: padding, end: padding + 800, confidence: 0.82),
                    .init(text: "塔", start: padding + 923, end: padding + 1620, confidence: 0.86)]
        }
        try check(exact.words.map(\.start) == [0, 923])
        print("✓ 识别专用首尾留白、回填原时钟、短句提示仅在改善匹配时采用")
        let source = try FilmAudio.ingest(url, into: store)
        let clips = [FilmClip(source, from: 1200, to: 30000)]
        let service = LocalAlignmentProbe()
        let script = "灯塔十二号，砰！"
        let timing = try await FilmRecording.align(clips, transcript: script, service: service, store: store)
        let captured = await service.frames
        let request = await service.requested
        try check(captured == 28800 && request != nil && !FileManager.default.fileExists(atPath: request!.path))
        try check(timing.onDevice == true && timing.words.count == 5)
        let ref = try timing.store(in: store, length: captured)
        try check(try FilmAlignment.read(ref, store: store, length: captured) == timing)
        var cue = FilmCue(text: "灯塔12号，砰！", pronunciation: script)
        cue.adopt(FilmTake(clips: clips, transcript: script, alignment: ref))
        let mapped = FilmTextTiming(cue: cue, alignment: timing)
        try check(mapped.marks.first?.sample == 480 && mapped.marks[1].sample == 2880)
        try check(Set(mapped.uncertain).isSuperset(of: [1, 2, 3, 6]) && !mapped.uncertain.contains(0))
        try check(zip(mapped.marks, mapped.marks.dropFirst()).allSatisfy { $0.sample <= $1.sample })
        cue.anchors = [FilmMark(offset: 1, sample: 3456)]
        let edited = FilmTextTiming(cue: cue, alignment: timing)
        try check(!edited.uncertain.contains(1) && edited.marks[1].sample == 3456)
        let clipped = timing.slice(2400..<15000)
        try check(clipped.onDevice == true && clipped.units.first?.confidence == 0.42)
        let lines = [FilmCue(text: "灯塔"), FilmCue(text: "十二号，砰！")]
        let cuts = try FilmRecording.boundaries(lines, alignment: timing, length: captured)
        try check(cuts == [5200])
        let parts = try FilmRecording.split(clips[0], cues: lines, cuts: cuts, alignment: timing, store: store)
        try check(parts[0].take?.length == 5200 && parts[1].take?.length == 23600)
        let ambiguous = try DeviceAlignmentProvider.map([
            .init(text: "甲乙丙", start: 50, end: 10000, confidence: 0.8)
        ], script: "风吹过", length: 10240)
        try check(ambiguous.units.allSatisfy { $0.review == true })
        try check(ambiguous.units.last!.start > ambiguous.units.first!.start)
        let tiny = try DeviceAlignmentProvider.map([
            .init(text: "👩‍🚀风", start: 0, end: 1600, confidence: 0.91)
        ], script: "👩‍🚀风", length: 1600)
        try check(tiny.units.count == 2)
        let slow = LocalAlignmentProbe(delay: true)
        let task = Task { try await FilmRecording.align(clips, transcript: script, service: slow, store: store) }
        for _ in 0..<300 {
            if await slow.requested != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        do { _ = try await task.value; throw StudioError("取消未生效") } catch is CancellationError {}
        let abandoned = await slow.requested
        try check(abandoned != nil && !FileManager.default.fileExists(atPath: abandoned!.path))
        try check(LocalVoiceIssue.speechDenied.settings?.absoluteString.contains("SpeechRecognition") == true)
        try check(LocalVoiceIssue.microphoneDenied.settings?.absoluteString.contains("Microphone") == true)
        let disabled = NSError(domain: "kLSRErrorDomain", code: 201)
        let wrapped = NSError(domain: "kAFAssistantErrorDomain", code: 1101,
                              userInfo: [NSUnderlyingErrorKey: disabled])
        let errors: [(NSError, LocalVoiceIssue)] = [
            (disabled, .dictationDisabled), (wrapped, .dictationDisabled),
            (NSError(domain: "kLSRErrorDomain", code: 102), .languageMissing),
            (NSError(domain: "kAFAssistantErrorDomain", code: 1101), .recognitionInterrupted),
            (NSError(domain: "kAFAssistantErrorDomain", code: 1107), .recognitionInterrupted),
            (NSError(domain: "kAFAssistantErrorDomain", code: 1110), .noSpeech),
            (NSError(domain: "kAFAssistantErrorDomain", code: 1700), .speechDenied),
            (NSError(domain: "unknown", code: 201), .recognitionUnavailable),
        ]
        for (error, expected) in errors {
            try check(DeviceAlignmentProvider.recognitionError(error) as? LocalVoiceIssue == expected)
        }
        try check(DeviceAlignmentProvider.recognitionError(NSError(domain: "kLSRErrorDomain", code: 301)) is CancellationError)
        try check(LocalVoiceIssue.dictationDisabled.settings?.absoluteString.contains("Keyboard-Settings") == true)
        try check(LocalVoiceIssue.languageMissing.settings == LocalVoiceIssue.dictationDisabled.settings)
        let retained = try VoiceScratch()
        let temporary = retained.directory.appendingPathComponent("held.wav")
        try Data("held until exit".utf8).write(to: temporary)
        let sibling = root.appendingPathComponent("manga-voice-unrelated")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)
        try withExtendedLifetime(retained) {
            VoiceScratch.removeOnTermination()
            VoiceScratch.removeOnTermination()
            try check(!FileManager.default.fileExists(atPath: retained.directory.path))
            try check(FileManager.default.fileExists(atPath: sibling.path))
        }
        print("✓ 退出清理仍被引用的临时录音，重复调用安全且不扫描其他目录")
        print("✓ 识别授权与听写开关独立，未安装语言、服务中断、空音频及取消分别处理")
        print("✓ 本机词标与三文映射、低置信度/数字/拟声词、手动点优先、分句和取消清理")
    }

    @MainActor static func localVoiceTransactions(_ root: URL, render: Bool) async throws {
        let lib = try Library(root: root.appendingPathComponent("local-voice-flow"))
        let store = lib.assets
        var book = try FilmFixture.reference(root, store: store)
        var original = book.film!
        let existing = original.cues[0], silent = original.cues[3]
        for id in original.cues[1...2].map(\.id) {
            original.edit(id) { $0.chosen = nil; $0.takes = [] }
        }
        original.edit(silent.id) { $0.silent = true }
        book.film = original
        let studio = Studio(library: lib)
        studio.enter(Project(name: "离线配音"), book, try await MediaImport.open(book, store: store))
        studio.startFilm()
        guard let work = studio.filmSession else { throw StudioError("找不到离线配音工作台") }
        let input = CancelledInput()
        let session = LocalVoiceSession(work, cue: existing, mode: .microphone, input: input)
        session.start()
        for _ in 0..<200 where session.phase != .recording { try await Task.sleep(for: .milliseconds(5)) }
        try check(session.phase == .recording)
        session.cancel()
        for _ in 0..<200 where session.busy { try await Task.sleep(for: .milliseconds(5)) }
        let stopped = await input.stopped, temp = await input.scratch
        try check(stopped && !work.localVoiceBusy && studio.publication == book && !session.applied)
        try check(temp != nil && !FileManager.default.fileExists(atPath: temp!.path))
        session.close()
        var stale = existing
        stale.pronunciation = "已变更"
        do {
            try work.adoptLocal([(stale, existing.take!)], name: "不应覆盖")
            throw StudioError("过期录音覆盖了当前稿")
        } catch LocalVoiceIssue.expired {}
        try check(studio.publication == book)
        let chord = KeyChord("r", [.command, .shift])
        try check(Shortcuts().action(for: chord) == .recordLine)
        var preferences = Shortcuts()
        try preferences.set(nil, for: .recordLine)
        let domain = "voice.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        preferences.store(in: defaults)
        try check(Shortcuts(preferences: defaults)[.recordLine] == nil)
        try preferences.set(chord, for: .home)
        preferences.store(in: defaults)
        defaults.removeObject(forKey: "studio-shortcuts-v1-record")
        let loaded = Shortcuts(preferences: defaults)
        try check(loaded[.home] == chord && loaded[.recordLine] == nil)
        if render {
            let draft = LocalVoiceSession(work, cue: existing, mode: .system)
            await draft.loadVoices()
            guard draft.voice != nil else { throw LocalVoiceIssue.noVoice }
            draft.generate()
            for _ in 0..<6000 where draft.busy { try await Task.sleep(for: .milliseconds(10)) }
            guard let trial = draft.sample else { throw StudioError("未生成本句试配 " + draft.message) }
            let span = 10..<(trial.source.length - 5)
            draft.trim(span)
            let preview = draft.sampleID
            draft.changeMode(.microphone)
            try check(draft.sample == nil && draft.preview == nil)
            draft.changeMode(.system)
            try check(draft.selected == span && draft.preview?.id == preview && studio.publication == book)
            try check(draft.pending.count == 2)
            work.checked = [existing.id, original.cues[1].id, silent.id]
            try check(draft.pending.map(\.id) == [original.cues[1].id])
            work.checked.removeAll()
            draft.fillPending()
            for _ in 0..<6000 where draft.busy { try await Task.sleep(for: .milliseconds(10)) }
            guard draft.applied else { throw StudioError("系统试配未完成 " + draft.message) }
            let filled = work.draft
            try check(filled.cues[0] == existing && filled.cues[3] == original.cues[3])
            try check(filled.cues[1...2].allSatisfy { $0.take?.systemVoice != nil && !$0.pending })
            studio.undo()
            work.sync()
            try check(studio.publication == book && work.draft == original)
            studio.undo(true)
            work.sync()
            try check(work.draft == filled)
            draft.close()
            let path = root.appendingPathComponent("local-candidates.sbe")
            let snapshot = studio.publication
            try await Task.detached {
                try Portable(name: "待核对草稿", publication: snapshot).write(path, from: store)
                let reopened = try AssetStore(root.appendingPathComponent("local-offline"))
                let independent = try Portable.read(path, into: reopened).publication
                try check(independent == snapshot)
                let plan = try FilmPlan(book: independent, draft: independent.film!, store: reopened, edge: 640)
                try check(plan.blockers.isEmpty && plan.notes.contains { $0.contains("系统试配") })
                _ = try await FilmExport.write(plan, store: reopened, to: root.appendingPathComponent("draft.mp4"))
            }.value
            print("✓ 系统试配跳过已有与静默、筛选待配音、整批一次撤销重做、独立 .sbe 重开后成片")
        }
        work.shutdown()
        print("✓ 录音中途取消清理、过期候选保护、快捷键冲突及解绑保留")
    }
}
