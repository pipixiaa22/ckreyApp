import Foundation

private final class SpeechTestKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var key: String? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
    var credential: SpeechAccount.Credentials {
        .init(read: { self.key }, save: { self.key = $0 }, delete: { self.key = nil })
    }
}

extension Checks {
    @MainActor static func speechStudio(_ root: URL, audio: URL, json: String) async throws {
        typealias Stub = FilmMockHTTP.Response
        let keys = SpeechTestKeys()
        let file = root.appendingPathComponent("eleven-cache/catalog-test")
        let secret = "isolated-mock"
        func client(_ key: String) -> ElevenSpeech {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [FilmMockHTTP.self]
            return ElevenSpeech(key: key, configuration: cfg)
        }
        let voices = Stub(
            path: "/v2/voices",
            body: """
                {"voices":[{"voice_id":"voice-1","name":"阿澄","category":"cloned","labels":{"language":"zh"},
                "is_owner":true,"preview_url":"https://samples.example/one.mp3"},
                {"voice_id":"voice-2","name":"小岚","category":"premade","favorited_at_unix":42}],"has_more":false}
                """)
        let models = Stub(
            path: "/v1/models",
            body: """
                [{"name":"Voice changer","model_id":"other","can_do_text_to_speech":false},
                 {"name":"Eleven v3","model_id":"eleven_v3","can_do_text_to_speech":true,"maximum_text_length_per_request":100,
                  "languages":[{"language_id":"zh"}]},
                 {"name":"Eleven v4","model_id":"eleven_v4","can_do_text_to_speech":true,"maximum_text_length_per_request":100000,
                  "languages":[{"language_id":"zh-CN"}]},
                 {"name":"旧模型","model_id":"eleven_multilingual_v2","can_do_text_to_speech":true,"maximum_text_length_per_request":900,
                  "languages":[{"language_id":"zh"}],"can_use_style":true,"can_use_speaker_boost":true}]
                """)
        let adapter = SpeechAccount(url: file, keys: keys.credential, makeClient: client)
        FilmMockHTTP.script([voices, models])
        try await adapter.connect("  " + secret + "\n", remember: true)
        let data = try Data(contentsOf: file)
        try check(!data.isEmpty && data.range(of: Data(secret.utf8)) == nil && data.range(of: Data("阿澄".utf8)) == nil)
        try check(keys.key == secret && adapter.voices.count == 2 && adapter.models.count == 3)
        try check(adapter.catalog?.preferred?.id == "eleven_v4" && adapter.voices[0].matches("zh"))
        try check(adapter.voices[0].personal && !adapter.voices[1].personal && FilmMockHTTP.requests.count == 2)
        try check(FilmMockHTTP.requests.first?.url?.query?.contains("include_total_count=false") == true)
        let account = SpeechAccount(url: file, keys: keys.credential, makeClient: client)
        FilmMockHTTP.script([])
        await account.restore()
        await account.restore()
        _ = try await account.client?.voices()
        _ = try await account.client?.models()
        try check(
            account.cached && account.catalog == adapter.catalog && FilmMockHTTP.requests.isEmpty,
            "重开和跨项目不得再次读取账号")
        keys.key = "different-mock"
        let other = SpeechAccount(url: file, keys: keys.credential, makeClient: client)
        await other.restore()
        try check(other.client == nil && other.voices.isEmpty && FilmMockHTTP.requests.isEmpty, "密钥隔离")
        keys.key = secret
        let previous = account.catalog
        let changed = Stub(
            path: "/v2/voices", body: #"{"voices":[{"voice_id":"voice-3","name":"另一个"}],"has_more":false}"#)
        FilmMockHTTP.script([changed, Stub(path: "/v1/models", code: 401)])
        do {
            try await account.refresh()
            throw StudioError("部分刷新不应成功")
        } catch SpeechIssue.access {}
        try check(account.catalog == previous && FilmMockHTTP.requests.count == 2)
        try check(try Data(contentsOf: file) == data, "刷新失败不能替换旧缓存")
        FilmMockHTTP.script([changed, models])
        try await account.refresh()
        try check(!account.cached && account.voices.first?.id == "voice-3")
        try check(try Data(contentsOf: file) != data && FilmMockHTTP.requests.count == 2)
        FilmMockHTTP.script([voices, models])
        try await account.refresh()
        let live = try unwrapSpeech(account.client)
        let sound = try Data(contentsOf: audio)
        FilmMockHTTP.script([
            Stub(path: "/one.mp3", bytes: sound, preview: true),
            Stub(path: "/v1/user/subscription", body: #"{"character_count":30,"character_limit":200}"#),
            Stub(
                path: "/v1/history",
                body: """
                    {"history":[{"history_item_id":"a","date_unix":900,"voice_id":"voice-1","text":"远处的帆"}],
                    "has_more":true,"last_history_item_id":"a"}
                    """),
            Stub(
                path: "/v1/history",
                body: """
                    {"history":[{"history_item_id":"a","date_unix":900},{"history_item_id":"b","date_unix":800}],
                    "has_more":false,"last_history_item_id":"b"}
                    """),
            Stub(path: "/v1/history/a/audio", bytes: sound),
        ])
        let preview = try await live.preview(account.voices[0])
        _ = try await live.preview(account.voices[0])
        try check(preview == sound && FilmMockHTTP.requests.count == 1)
        try await account.fetchUsage()
        try check(account.usage?.remaining == 170)
        try await account.fetchHistory()
        try await account.fetchHistory(more: true)
        try check(account.history?.map(\.id) == ["a", "b"] && account.historyCursor == nil)
        try check(FilmMockHTTP.requests[2].url?.query?.contains("source=TTS") == true)
        try check(FilmMockHTTP.requests[3].url?.query?.contains("start_after_history_item_id=a") == true)
        let download = try await live.historyAudio("a")
        _ = try await live.historyAudio("a")
        try check(download == sound && FilmMockHTTP.requests.count == 5)
        do {
            _ = try await live.historyAudio("../invalid")
            throw StudioError("无效历史标识被接受")
        } catch SpeechIssue.parameters {}
        let lib = try Library(root: root.appendingPathComponent("speech-studio"))
        let imported = try await SpeechHistory.ingest(download, store: lib.assets)
        try check(imported.length == 48000 && imported.valid)
        let snapshot = try Data(contentsOf: file)
        let temporary = SpeechAccount(url: file, keys: keys.credential, makeClient: client)
        FilmMockHTTP.script([voices, models])
        try await temporary.connect(secret, remember: false)
        try temporary.disconnect(removeSaved: false)
        try check(try Data(contentsOf: file) == snapshot && keys.key == secret && !temporary.remembered)
        print("✓ 密钥隔离、跨会话加密缓存、手动刷新与失败回退、样本无鉴权、额度与分页历史、历史录音复用")

        let studio = Studio(library: lib, preferences: UserDefaults(suiteName: "com.example.speech.\(UUID())")!)
        studio.speechAccount = account
        let picture = try FilmFixture.page(number: 2, words: ["等一下。", "再见。"], store: lib.assets)
        let second = try FilmFixture.page(number: 3, words: ["等一下。"], store: lib.assets)
        let plain = try FilmFixture.page(number: 1, words: [], store: lib.assets)
        let book = Publication(pages: [picture, second, plain])
        studio.enter(Project(name: "声音工作台"), book, ResourceSet())
        studio.startFilm(ids: [second.id, picture.id, plain.id])
        let work = try unwrapSpeech(studio.filmSession)
        let script = SpeechScript(work: work, selection: nil)
        try check(script.pages.map(\.number) == [2, 1, 3] && script.selected.count == 3)
        try check(try script.result() == work.draft && studio.publication == book)
        let catalog = try unwrapSpeech(account.catalog)
        let v3 = catalog.models[0]
        script.choose(catalog.voices[0], model: v3)
        let rows = script.selected
        try check(rows.allSatisfy { script.voice($0)?.id == "voice-1" })
        script.focus(rows[2])
        script.choose(catalog.voices[1], model: v3)
        script.scope = .selected
        script.adjust { $0.similarity = 0.84 }
        try check(script.voice(rows[2])?.id == "voice-2" && rows.allSatisfy { script.voice($0)?.similarity == 0.84 })
        let blank = script.pages[2].rows[0]
        blank.setReading("旁白。")
        script.focus(blank)
        script.choose(catalog.voices[0], model: v3)
        script.show(script.pages[2])
        try check(script.selected.count == 1 && script.selected[0] === blank)
        script.show(nil)
        rows[2].cue.silent = true
        try check(script.selected.count == 3)
        for row in rows.prefix(2) { SpeechTags.insert("[whispers]", in: row) }
        let prepared = try script.result()
        try check(prepared.cues[0].text == "等一下。" && prepared.cues[0].reading == "[whispers] 等一下。")
        try check(prepared.cues[3].target == nil && prepared.cues[3].text == "旁白。")
        try check(studio.publication == book, "预览不得改动原稿")
        let batch = try FilmSpeechBatch(
            draft: prepared, ids: Set(script.selected.map(\.id)), catalog: catalog,
            numbers: book.pageNumbers, store: work.store)
        try check(
            batch.items.count == 3 && batch.requests == 2
                && batch.characters == "[whispers] 等一下。旁白。".unicodeScalars.count)
        try check(batch.items.map(\.id) == [rows[0].id, rows[1].id, blank.id])
        try script.commit(prepared, to: work)
        let endpoint = "/v1/text-to-speech/voice-1/with-timestamps"
        FilmMockHTTP.script([Stub(path: endpoint, body: json), Stub(path: endpoint, body: json)])
        work.startQueue(batch, replaceExisting: true)
        await work.queue?.value
        try check(work.lines.compactMap(\.active).count == 3 && work.lines[2].take == nil)
        try check(work.lines[0].take == work.lines[1].take && work.lines[3].take?.transcript == "旁白。")
        try check(FilmMockHTTP.requests.count == 2 && work.lines[0].take?.createdAt != nil)
        try check(account.usage == nil, "合成后不能继续显示旧余额")
        let firstBatch = work.draft
        studio.undo()
        work.sync()
        try check(work.draft == prepared, "批量配音一次撤销")
        studio.undo(true)
        work.sync()
        try check(work.draft == firstBatch && studio.publication.pages == book.pages)
        let accepted = work.lines[0].chosen
        let regen = try FilmSpeechBatch(
            draft: work.draft, ids: [rows[0].id], catalog: catalog, numbers: book.pageNumbers,
            store: work.store, forceNew: true)
        FilmMockHTTP.script([Stub(path: endpoint, body: json)])
        work.startQueue(regen, replaceExisting: true)
        await work.queue?.value
        try check(
            work.lines[0].chosen != accepted && work.lines[0].takes.count == 2 && work.lines[1].chosen == accepted)
        let cached = try FilmSpeechBatch(
            draft: work.draft, ids: [rows[0].id], catalog: catalog, numbers: book.pageNumbers,
            store: work.store)
        try check(cached.requests == 0 && cached.characters == 0, "本地复用不发送请求")
        if case .cached(let selected) = cached.items.first?.source {
            try check(selected.id == work.lines[0].chosen, "有多版同文配音时优先保留已采用版本")
        } else {
            throw StudioError("当前版本未复用")
        }
        let fromDisk = try Publication.decode(studio.publication.encoded())
        try check(fromDisk == studio.publication)
        let output = root.appendingPathComponent("speech-track.wav")
        var mixed = work.draft
        mixed.music = FilmMusic(clip: FilmClip(imported), loop: true)
        let actual = try FilmPlan(book: work.book, draft: mixed, store: work.store)
        try FilmAudio.writeVoices(actual, from: work.store, to: output)
        let decoded = try FilmAudioReader(output)
        try check(decoded.length == actual.encodedLength)
        let samples = try decoded.read(at: 0, count: min(120000, decoded.length))
        try check(samples.prefix(5000).allSatisfy { abs($0) < 0.001 }, "全片语音应排除背景音乐")
        let pulse = (samples.firstIndex { abs($0) > 0.1 } ?? -2) / 2
        try check(abs(pulse - actual.sounds[0].start) < FilmClock.frame, "配音与画面同步")
        let movie = root.appendingPathComponent("speech-preview.mp4")
        let noBed = try FilmPlan(book: work.book, draft: work.draft, store: work.store, edge: 720)
        _ = try await FilmExport.write(noBed, store: work.store, to: movie)
        let track = try FilmAudioReader(movie)
        for sound in noBed.sounds {
            let data = try track.read(at: sound.start, count: 4800)
            try check(data.contains { abs($0) > 0.08 }, "MP4 缺少分镜配音")
        }
        let retry = try FilmSpeechBatch(
            draft: work.draft, ids: [rows[0].id, rows[1].id, blank.id], catalog: catalog,
            numbers: book.pageNumbers, store: work.store, forceNew: true)
        FilmMockHTTP.script([
            Stub(path: endpoint, body: json),
            Stub(path: endpoint, code: 401, body: #"{"detail":{"status":"quota_exceeded"}}"#),
        ])
        let old = work.lines.map(\.chosen)
        work.startQueue(retry, replaceExisting: true)
        await work.queue?.value
        try check(work.lines[0].chosen != old[0] && work.lines[1].chosen == old[1] && work.lines[3].chosen == old[3])
        try check(
            work.failures[rows[1].id] == SpeechIssue.quota.localizedDescription && FilmMockHTTP.requests.count == 2,
            "额度不足后停止发送并保留已完成的配音")
        let cancel = try FilmSpeechBatch(
            draft: work.draft, ids: [rows[0].id, rows[1].id, blank.id], catalog: catalog,
            numbers: book.pageNumbers, store: work.store, forceNew: true)
        FilmMockHTTP.script([Stub(path: endpoint, body: json), Stub(path: endpoint, body: json, delay: 0.25)])
        let beforeCancel = work.lines.map(\.chosen)
        work.startQueue(cancel, replaceExisting: true)
        for _ in 0..<100 where FilmMockHTTP.requests.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        work.stopQueue()
        await work.queue?.value
        try check(
            FilmMockHTTP.requests.count == 2 && work.lines[0].chosen != beforeCancel[0]
                && work.lines[3].chosen == beforeCancel[3] && work.voiceTaskLabel == nil
                && work.message.contains("已停止"),
            "停止后保留已完成的配音，不再发送后续句子")
        studio.returnToComic()
        try account.disconnect(removeSaved: true)
        try check(
            account.client == nil && account.history == nil && keys.key == nil
                && !FileManager.default.fileExists(atPath: file.path))
        try check(studio.publication.pages == book.pages)
        print("✓ 多页预填、旁白、单句/批量音色、静默排除、重复计费预检、应用与一次撤销、WAV 及 MP4 逐句回读")
        try await speechDirectionsAndPictures(lib.assets)
    }

    private static func speechDirectionsAndPictures(_ store: AssetStore) async throws {
        let tag = "[whispers]"
        let text = tag + " 等一下。"
        let cue = FilmCue(target: nil, text: "等一下。", pronunciation: text)
        let line = SpeechLine(cue, in: UUID(), checked: true)
        let test = SpeechLine(FilmCue(target: nil, text: "真的吗？"), in: UUID(), checked: true)
        try check(test.suggestTag() && test.reading == "[curious] 真的吗？")
        test.undoTag()
        try check(test.reading == "真的吗？" && !test.canUndoTag)
        test.suggestTag()
        test.setReading("手动编辑")
        test.undoTag()
        try check(test.reading == "手动编辑")
        try check(SpeechTags.suggest(text) == text && SpeechTags.suggest("有个秘密。") == tag + " 有个秘密。")
        line.insertion = 4
        SpeechTags.insert("[softly]", in: line)
        try check(line.reading == "[softly] " + text, "不得拆开已有标签")
        let raw = FilmAlignment(
            units: text.enumerated().map { offset, character in
                .init(text: String(character), start: offset * 100, end: (offset + 1) * 100)
            })
        let spoken = SpeechTags.removingDirections(raw)
        let (times, uncertain) = FilmTextTiming.match(FilmTextTiming.letters(cue.text), to: spoken)
        try check(uncertain.isEmpty && times[0] == 1100, "删除语气标记须保留首字时间")
        let compact = FilmAlignment(units: [.init(text: "风[softly]声[sad]。", start: 0, end: 10)])
        try check(SpeechTags.removingDirections(compact).units.first?.text == "风声。")
        let voice = FilmVoice(id: "voice-1", name: "示例", model: "eleven_v3")
        var settings = voice
        settings.speed = 1.15
        settings.style = 0.3
        settings.speakerBoost = false
        settings.stability = 0.39
        let payload =
            try JSONSerialization.jsonObject(with: ElevenSpeech.payload(text, voice: settings)) as? [String: Any]
        let options = payload?["voice_settings"] as? [String: Any]
        try check(
            options?["speed"] as? Double == 1.15 && options?["stability"] as? Double == 0.5
                && options?["use_speaker_boost"] as? Bool == false && payload?["text"] as? String == text)
        settings.model = "eleven_v4"
        let v4 = try JSONSerialization.jsonObject(with: ElevenSpeech.payload(text, voice: settings)) as? [String: Any]
        try check((v4?["voice_settings"] as? [String: Any])?.count == 2, "不发送模型不支持的设置")
        let part = try FilmSpeechJob(FilmCue(target: nil, text: "海风来了。\(text)"), role: nil, voice: voice, limit: 15)
        try check(part.chunks == ["海风来了。", text])
        try check((try? FilmSpeechJob(cue, role: nil, voice: voice, limit: 7)) == nil)

        var picture = try FilmFixture.page(number: 4, words: ["HELLO 2026", "你好世界"], store: store)
        let rendered = try await PageResourceProvider(store: store).renderer(
            picture, number: 1, playhead: nil, preview: false)
        let pixels = try rendered.image()
        let ref = try store.putPNG(pixels.encoded())
        picture.artwork.base = Element(.media(Media(size: pixels.size, image: ref)), z: -1)
        picture.artwork.layers = []
        picture.artwork.fitMedia()
        let found = try await SpeechPictureText.lines(picture, number: 1, store: store)
        try check(found.contains { $0.contains("2026") || $0.contains("你好") }, "图片文字未识别 \(found)")
        picture.artwork.meme = ["第一句", "第二句"]
        picture.artwork.fitMedia()
        let draft = FilmDraft(pages: [picture])
        let script = SpeechScript(
            draft: draft, book: Publication(pages: [picture]), enabled: [],
            selection: nil, start: nil, scene: draft.scenes[0].id)
        try check(script.selected.map(\.reading) == ["第一句", "第二句"])
        try check(try script.result() == draft, "未编辑的文字层不应自动写回草稿")
        let withCaption = try script.result(including: [script.selected[1].id])
        try check(withCaption.cues.count == 1 && withCaption.cues[0].target?.lobe == 1)
        print("✓ 语气标签与字标对齐、按标签分段、本机中英识字、图片文字层按页预填与选用")
    }

    private static func unwrapSpeech<T>(_ value: T?) throws -> T {
        guard let value else { throw StudioError("无法创建语音测试环境") }
        return value
    }
}
