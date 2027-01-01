import Foundation

/// URLProtocol intercepts the real adapter for every host. No keys or paid
/// calls are required. Any unexpected request fails the test instead of
/// falling back to another transport.
final class FilmMockHTTP: URLProtocol, @unchecked Sendable {
    struct Response {
        var path: String
        var code = 200
        var body = "{}"
        var delay = 0.0
        var bytes: Data?
        var preview = false
    }
    private static let lock = NSLock()
    private static var steps = [Response]()
    private static var received = [URLRequest]()
    static func script(_ values: [Response]) {
        lock.withLock {
            steps = values
            received = []
        }
    }
    static var requests: [URLRequest] { lock.withLock { received } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let step = Self.lock.withLock { () -> Response? in
            Self.received.append(request)
            return Self.steps.isEmpty ? nil : Self.steps.removeFirst()
        }
        guard let url = request.url, let step, step.path == url.path,
            url.host == (step.preview ? "samples.example" : "api.elevenlabs.io"),
            request.value(forHTTPHeaderField: "xi-api-key") == (step.preview ? nil : "isolated-mock")
        else {
            print("Unexpected speech request", request.url?.path ?? "-", "expected", step?.path ?? "-")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if step.delay > 0 { Thread.sleep(forTimeInterval: step.delay) }
        if step.code == -1 {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let reply = HTTPURLResponse(
            url: url, statusCode: step.code, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json", "Retry-After": "1"])!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: step.bytes ?? Data(step.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension Checks {
    static func voiceBenchmark(_ root: URL) async throws {
        let store = try AssetStore(root.appendingPathComponent("voice-assets"))
        let file = root.appendingPathComponent("input.wav")
        try FilmFixture.pulse(file, seconds: 10)
        let source = try FilmAudio.ingest(file, into: store)
        let clip = FilmClip(source, from: 4800, to: 475200)
        let raw = root.appendingPathComponent("trimmed.wav")
        let words = String(repeating: "灯塔亮了，我们回家。", count: 10)
        let units = words.enumerated().map {
            FilmAlignment.Unit(text: String($0.element), start: $0.offset * 4000, end: $0.offset * 4000 + 3900)
        }
        let alignment = FilmAlignment(units: units)
        var cue = FilmCue(text: words)
        cue.adopt(FilmTake(clips: [clip], transcript: words))
        let clock = { ProcessInfo.processInfo.systemUptime }
        let start = clock()
        var checkSum = 0
        for _ in 0..<100 {
            let timing = FilmTextTiming(cue: cue, alignment: alignment)
            checkSum += timing.marks.last!.sample + timing.uncertain.count
        }
        let mapped = clock()
        try FilmAudio.writeWAV([clip], from: store, to: raw)
        let written = clock()
        let bank = try FilmAudio.ingest(raw, into: store)
        let bins = try FilmAudio.waveform(bank, store: store)
        let done = clock()
        try check(bank.length == 470400 && bins.count == 1200)
        print(String(format: "voice,%.4f,%.4f,%.4f,%d", (mapped - start) * 1000,
                     (written - mapped) * 1000, (done - written) * 1000, checkSum))
        let recognition = units.map { RecognizedWord(text: $0.text, start: $0.start, end: $0.end, confidence: 0.92) }
        let t0 = clock()
        let device = try DeviceAlignmentProvider.map(recognition, script: words, length: clip.length)
        let t1 = clock()
        let measured = try LocalVoiceSample.prepare(raw, scratch: VoiceScratch(), name: "测试.wav")
        let t2 = clock()
        try check(device.units.count == words.count && measured.peaks.count == 1200)
        if let voice = SystemVoice.preferred(in: SystemVoice.inventory()) {
            let t3 = clock()
            let recording = try await voice.synthesize("灯塔亮了，我们回家。", rate: 1)
            let t4 = clock()
            let version = try recording.adopt(recording.suggested ?? recording.full, transcript: words, into: store)
            print(String(format: "local,%.4f,%.4f,%.4f,%.4f,%.4f,%d", (t1-t0)*1000, (t2-t1)*1000,
                         (t3-t2)*1000, (t4-t3)*1000, (clock()-t4)*1000, version.length))
        }
    }


    @MainActor static func filmSpeech(_ root: URL) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FilmMockHTTP.self]
        let speech = ElevenSpeech(key: "isolated-mock", configuration: config)
        typealias Stub = FilmMockHTTP.Response
        let endpoint = "/v1/text-to-speech/voice-1/with-timestamps"
        let voice = FilmVoice(id: "voice-1", name: "示例", model: "cn-test")
        let times =
            #"{"characters":["等","一","下"],"character_start_times_seconds":[0,0.31,0.72],"character_end_times_seconds":[0.23,0.49,0.9]}"#
        let audio = root.appendingPathComponent("pulse.wav")
        let mp3 = root.appendingPathComponent("speech.mp3")
        var input = audio
        for bin in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        where FileManager.default.isExecutableFile(atPath: bin) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: bin)
            process.arguments = [
                "-nostdin", "-loglevel", "error", "-y", "-i", audio.path, "-ar", "44100", "-ac", "1", "-b:a", "128k",
                mp3.path,
            ]
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0 { input = mp3 }
            break
        }
        let sample = try Data(contentsOf: input).base64EncodedString()
        let json = #"{"audio_base64":"\#(sample)","alignment":\#(times)}"#
        let normalized = #"{"audio_base64":"\#(sample)","alignment":null,"normalized_alignment":\#(times)}"#
        let missing = #"{"audio_base64":"\#(sample)","alignment":null,"normalized_alignment":null}"#
        let malformed =
            #"{"audio_base64":"\#(sample)","alignment":{"characters":["等"],"character_start_times_seconds":[0],"character_end_times_seconds":[]}}"#
        FilmMockHTTP.script([
            Stub(
                path: "/v2/voices",
                body: #"{"voices":[{"voice_id":"voice-1","name":"示例"}],"has_more":true,"next_page_token":"p 2"}"#),
            Stub(path: "/v2/voices", body: #"{"voices":[{"voice_id":"voice-2","name":"示例二"}],"has_more":false}"#),
            Stub(
                path: "/v1/models",
                body:
                    #"[{"name":"cn","model_id":"cn-test","can_do_text_to_speech":true,"maximum_text_length_per_request":100,"languages":[{"language_id":"zh"}]},{"name":"not-tts","model_id":"offline","can_do_text_to_speech":false}]"#
            ),
            Stub(path: endpoint, body: json), Stub(path: endpoint, body: normalized),
            Stub(path: endpoint, body: missing), Stub(path: endpoint, body: malformed),
            Stub(
                path: "/v1/forced-alignment",
                body:
                    #"{"characters":[{"text":"等","start":0.03,"end":0.12},{"text":"一","start":0.31,"end":0.43}],"words":[{"text":"等一","start":0.03,"end":0.43,"loss":1.1}],"loss":1.1}"#
            ),
        ])
        let voices = try await speech.voices()
        _ = try await speech.voices()
        let models = try await speech.models()
        _ = try await speech.models()
        try check(voices.map(\.id) == ["voice-1", "voice-2"] && models.count == 1 && models[0].chinese)
        try check(
            FilmMockHTTP.requests.count == 3 && FilmMockHTTP.requests[1].url?.query?.contains("next_page_token") == true
        )
        let lib = try Library(root: root.appendingPathComponent("speech-library"))
        let cue = FilmCue(target: nil, text: "等一下。")
        let job = try FilmSpeechJob(cue, role: nil, voice: voice, limit: 100)
        let take = try await job.render(speech, into: lib.assets)
        try check(take.alignment != nil && abs(take.length - 48000) < 3500)
        let chosen = try FilmAlignment.read(take.alignment!, store: lib.assets, length: take.length)
        try check(chosen.units.map(\.start) == [0, 14880, 34560])
        let test = try await speech.synthesize(cue.reading, voice: voice)
        try check(test.timing?.normalized == true && !test.data.isEmpty)
        for _ in 0...1 {
            let untimed = try await job.render(speech, into: lib.assets)
            try check(untimed.alignment == nil && untimed.clips.count == 1)
        }
        let clipped = FilmClip(try FilmAudio.ingest(audio, into: lib.assets), from: 4000, to: 31000)
        let result = try await FilmRecording.align([clipped], transcript: "等一", service: speech, store: lib.assets)
        try check(result.words.first?.loss == 1.1 && result.units[1].start == 14880)
        let request = FilmMockHTTP.requests.last!
        try check(request.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/form-data") == true)
        try check(FilmMockHTTP.requests.count == 8)
        for (code, issue) in [
            (401, SpeechIssue.access), (403, .access), (402, .quota), (422, .parameters), (500, .unknown),
            (-1, .unknown),
        ] {
            FilmMockHTTP.script([Stub(path: endpoint, code: code)])
            do {
                _ = try await speech.synthesize(cue.reading, voice: voice)
                throw StudioError("云服务异常未报告")
            } catch let value as SpeechIssue { try check(value == issue, "服务状态 \(code)") }
            try check(FilmMockHTTP.requests.count == 1, "不得盲重试可能已计费的请求")
        }
        FilmMockHTTP.script([Stub(path: endpoint, code: 429), Stub(path: endpoint, body: json)])
        let started = ProcessInfo.processInfo.systemUptime
        _ = try await speech.synthesize(cue.reading, voice: voice)
        try check(FilmMockHTTP.requests.count == 2 && ProcessInfo.processInfo.systemUptime - started >= 0.98)
        var renamed = voice
        renamed.name = "改名"
        try check(try FilmSpeechJob(cue, role: nil, voice: renamed, limit: 100).key == job.key)
        let large = FilmCue(target: nil, text: "潮声。看灯。")
        let parts = try FilmSpeechJob(large, role: nil, voice: voice, limit: 3)
        try check(parts.chunks == ["潮声。", "看灯。"])
        FilmMockHTTP.script([Stub(path: endpoint, body: json), Stub(path: endpoint, body: json)])
        let combined = try await parts.render(speech, into: lib.assets)
        let table = try FilmAlignment.read(combined.alignment!, store: lib.assets, length: combined.length)
        try check(combined.length == take.length * 2 && table.units.count == 6 && table.units[3].start == take.length)
        print(
            "✓ ElevenLabs isolated URLSession · paginated catalog, original/normalized/null, cropped alignment, rate limits, uncertain receipts, segmented TTS"
        )

        let studio = Studio(library: lib, preferences: UserDefaults(suiteName: "com.example.film.\(UUID())")!)
        let account = SpeechAccount(url: root.appendingPathComponent("test-account/catalog")) { _ in speech }
        studio.speechAccount = account
        FilmMockHTTP.script([
            Stub(path: "/v2/voices", body: #"{"voices":[{"voice_id":"voice-1","name":"示例"}],"has_more":false}"#),
            Stub(path: "/v1/models", body: String(decoding: try JSONEncoder().encode(models), as: UTF8.self)),
        ])
        try await account.connect("isolated-mock", remember: false)
        let page = try FilmFixture.page(number: 3, words: ["等一下。", "等一下。", "等一下。"], store: lib.assets)
        studio.enter(Project(name: "测试后到结果"), Publication(pages: [page]), ResourceSet())
        studio.startFilm()
        guard let work = studio.filmSession else { throw StudioError("测试工作台创建失败") }
        let role = FilmRole(name: "示例", voice: voice)
        work.edit("角色") { draft in
            draft.roles = [role]
            for i in 0...2 { draft.scenes[0].cues[i].role = role.id }
            draft.scenes[0].cues[2].silent = true
        }
        FilmMockHTTP.script([Stub(path: endpoint, body: json)])
        work.requestJobs()
        try check(work.jobs.count == 2 && work.panel == .generate)
        work.startQueue()
        await work.queue?.value
        try check(FilmMockHTTP.requests.count == 1 && work.lines[1].take != nil && work.lines[2].take == nil)
        let a = work.lines[0]
        FilmMockHTTP.script([Stub(path: endpoint, body: json, delay: 0.32)])
        work.requestJobs(ids: [a.id], newVersion: true)
        work.startQueue()
        for _ in 0..<50 where FilmMockHTTP.requests.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        work.editCue(a.id, "改发音") { $0.pronunciation = "新发音" }
        await work.queue?.value
        try check(
            work.lines[0].chosen == a.chosen && work.lines[0].takes.count == 2 && work.lines[0].stale,
            "旧响应不得覆盖当前稿")
        try check(!String(decoding: try studio.publication.encoded(), as: UTF8.self).contains("isolated-mock"))
        work.player.stopAudition()
        studio.returnToComic()
        print("✓ 本地试音缓存、批量去重、排除静默、后到结果保留为候选、工程不含鉴权材料")
        try await speechStudio(root, audio: audio, json: json)
    }
}
