#if DEBUG
    import AVFoundation
    import AppKit
    import SwiftUI

    // Enabled only in an isolated Debug tour. Count actual SwiftUI evaluations,
    // including the lazy scene builder and the menu-independent catalog snapshot.
    @MainActor enum BodyProbe {
        static let enabled = ProcessInfo.processInfo.environment["MANGA_OBSERVE"] == "1"
        static var counts = [String: Int]()
        static func hit(_ name: String) -> Bool {
            guard enabled else { return false }
            counts[name, default: 0] += 1
            return true
        }
        static func report(_ phase: String) {
            let keys = ["inspector", "catalog", "library", "wave", "timeline", "track", "rail", "card", "transport", "head"]
            print("OBS", phase, keys.map { "\($0)=\(counts[$0] ?? 0)" }.joined(separator: " "))
        }
    }

    extension DebugTour {
        static func checkFilm(_ window: NSWindow, _ studio: Studio, capture: @MainActor (String) async throws -> Void)
            async throws
        {
            let root = studio.library.root
            let catalogURL = root.appendingPathComponent("mock-speech/catalog")
            studio.speechAccount = SpeechAccount(
                url: catalogURL,
                keys: .init(read: { "ui-test-only" }, save: { _ in throw SpeechIssue.access }, delete: {})
            ) { key in
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [DebugSpeechHTTP.self]
                return ElevenSpeech(key: key, configuration: config)
            }
            if StudioMotion.testReduced { NSApp.appearance = NSAppearance(named: .aqua) }
            func require(_ ok: Bool, _ message: String) throws {
                if !ok { throw StudioError("视频窗口验证失败 · " + message) }
            }
            func wait(_ test: () -> Bool) async throws {
                for _ in 0..<1200 {
                    if test() { return }
                    if let reason = studio.warning { throw StudioError(reason) }
                    try await Task.sleep(for: .milliseconds(20))
                }
                throw StudioError(
                    "视频窗口超时 · \(studio.filmSession?.problem ?? studio.filmSession?.player.error ?? "未就绪")")
            }
            studio.openFile(root.appendingPathComponent("fixtures/workflow.sbe"))
            try await wait { studio.editing && !studio.loadingPage && studio.busy == nil && studio.canvas != nil }
            if BodyProbe.enabled, let canvas = studio.canvas {
                try await Task.sleep(for: .milliseconds(700))
                BodyProbe.report("mounted")
                try require(["library", "catalog", "inspector"].allSatisfy { BodyProbe.counts[$0] != nil }, "缺少编辑器探针")
                BodyProbe.counts.removeAll()
                let scale = canvas.scale
                for i in 1...60 {
                    studio.status = "提示 \(i)"
                    canvas.setZoom(scale * (1 + 0.01 * CGFloat(i)), continuous: true)
                    try await Task.sleep(for: .milliseconds(17))
                }
                canvas.setZoom(scale)
                try await Task.sleep(for: .milliseconds(250))
                BodyProbe.report("zoom")
                try require(["library", "catalog", "inspector"].allSatisfy { BodyProbe.counts[$0] == nil }, "缩放或提示引发无关重算")
            }
            let motion = ProcessInfo.processInfo.environment["MANGA_MOTION"] == "1"
            if motion {
                studio.goToPage(7)
                try await wait { !studio.loadingPage }
                try require(studio.change("四格样稿") { art in
                    var page = Page(manga: true)
                    page.layout.panel_count = 4
                    page.seed = 421
                    page.rebuild()
                    for i in page.panels.indices { page.panels[i].image = art.base?.media.image }
                    art.base = nil
                    art.updatePage(page)
                    for i in art.layers.indices {
                        art.layers[i].pose.pos = page.panels[i % page.panels.count].rect.center
                    }
                }, "生成临时分格")
                try await wait { !studio.loadingPage }
                try require(await studio.save(), "保存分格测试稿")
            }
            let original = studio.publication
            let pages = try ExportPlan.parse("8,2,5", in: original)
            studio.startFilm(ids: pages)
            guard let work = studio.filmSession else { throw StudioError("没有视频工作台") }
            try await wait { work.player.image != nil }
            try require(studio.publication == original && !studio.dirty, "打开预览意外更改漫画")
            try require(work.plan?.shots.map(\.number) == [8, 2, 5], "选页顺序")
            if motion {
                guard let first = work.scene.cues.first else { throw StudioError("缺少运镜测试对白") }
                work.panel = .scene
                try await wait { window.attachedSheet != nil }
                try await capture("motion-scene")
                guard let sheet = window.attachedSheet else { throw StudioError("没有镜头选项") }
                try await pointer(sheet, from: CGPoint(x: 537, y: sheet.frame.height - 70))
                try await capture("motion-camera")
                try await pointer(sheet, from: CGPoint(x: 433, y: sheet.frame.height - 111))
                try await capture("motion-pan")
                guard case .kenBurns = work.scene.camera else { throw StudioError("未切换推拉摇移") }
                try await pointer(sheet, from: CGPoint(x: 560, y: sheet.frame.height - 111))
                try await capture("motion-tour")
                try require(work.scene.camera == .panelTour, "按分格运镜")
                work.panel = nil
                try await wait { window.attachedSheet == nil && work.shot?.motion != nil }
                work.editCue(first.id, "弹入和逐字高亮") {
                    $0.entrance = .pop
                    $0.karaoke = .coral
                    $0.silent = true
                }
                let sound = root.appendingPathComponent("局部音效.wav")
                try blankRecording(sound)
                let source = try FilmAudio.ingest(sound, into: work.store)
                try await wait { work.plan != nil }
                work.player.seek(4800)
                work.route([source, source], target: .effect)
                try await wait { window.attachedSheet != nil && work.plan?.effects.count == 2 }
                try await capture("motion-effects")
                work.panel = nil
                try await wait { window.attachedSheet == nil }
                let unchanged = work.draft
                work.edit("音效锚点") { value in
                    value.effects?[1].cue = first.id
                    value.effects?[1].offset = 9600
                }
                let anchored = work.draft
                studio.undo()
                work.sync()
                try require(work.draft == unchanged, "音效锚点一次撤销")
                studio.undo(true)
                work.sync()
                try require(work.draft == anchored, "音效锚点一次重做")
                try await wait { work.plan?.effects.count == 2 && work.player.image != nil }
                work.playPage()
                try await Task.sleep(for: .milliseconds(1100))
                try require(work.player.head > 24000 && work.player.error == nil, "运镜播放")
                try await capture("motion-playing")
                work.player.pause()
                work.showEffects = false
                try await capture("motion-folded")
                try require(await studio.save(), "动效落库")
                guard let project = studio.project else { throw StudioError("缺少动效项目") }
                try require(try studio.library.load(project.id).film == anchored, "动效保存重开")
                print("✓ 运镜切换、弹入高亮、音效波形与折叠、播放和锚点撤销重做")
                return
            }
            if BodyProbe.enabled {
                let url = root.appendingPathComponent("试音.wav")
                try blankRecording(url)
                let source = try FilmAudio.ingest(url, into: work.store)
                work.selectScene(work.draft.scenes[2].id)
                let id = work.sceneID
                let first = work.scene.cues[0].id
                work.edit("播放探测") { draft in
                    draft.edit(first) { FilmRecording.bind(source, to: &$0) }
                    draft.scenes[2].tail = 13 * FilmClock.rate
                    draft.music = FilmMusic(clip: FilmClip(source), loop: true)
                }
                work.showTimeline = true
                try await wait { work.player.image != nil && work.plan != nil && work.waveforms[source.ref] != nil }
                work.playPage()
                try await wait { work.player.head >= (work.shot?.start ?? 0) + FilmClock.rate }
                BodyProbe.report("warm")
                let fixed = ["wave", "timeline", "track", "rail", "card"]
                try require(fixed.allSatisfy { BodyProbe.counts[$0] != nil }, "未实际加载波形或镜头卡片")
                BodyProbe.counts.removeAll()
                let start = work.player.head
                try await Task.sleep(for: .seconds(10))
                BodyProbe.report("playing")
                let elapsed = work.player.head - start
                print("OBS samples", elapsed)
                try require(work.player.playing && work.sceneID == id && elapsed > 470000, "未连续播放 10 秒")
                try require(fixed.allSatisfy { BodyProbe.counts[$0] == nil }, "播放头引发静态轨道重算")
                try require((BodyProbe.counts["head"] ?? 0) > 200, "播放头未刷新")
                work.player.pause()
                return
            }
            try await capture("film-stage")
            try await pointer(window, from: CGPoint(x: 365, y: 82))
            try require(work.sceneID == work.draft.scenes[2].id, "点击镜头卡片")
            try await checkCueHover(work, in: root)
            try await pointer(window, from: CGPoint(x: 886, y: 400), to: CGPoint(x: 786, y: 400))
            try await capture("film-resized")
            let pair = work.scene.cues
            try require(pair.count >= 2, "双联对白")
            // This point is inside the widened row, outside the original inspector.
            let second = CGPoint(x: 867, y: 423)
            try await pointer(window, from: second)
            try require(work.cueID == pair[1].id, "点击对白卡片")
            try require(studio.publication == original && !studio.dirty, "分栏和选中不能改动草稿")
            try await pointer(window, from: second, to: CGPoint(x: 740, y: 478))
            try require(work.scene.cues == pair && studio.publication == original, "拖出列表应取消")
            try await pointer(window, from: second, to: CGPoint(x: 867, y: 478))
            try await capture("film-reorder")
            try require(work.scene.cues.first?.id == pair[1].id, "拖动对白卡片")
            studio.undo()
            work.sync()
            try require(studio.publication == original && work.scene.cues == pair, "一次撤销恢复原顺序")
            try await pointer(window, from: CGPoint(x: 786, y: 400), to: CGPoint(x: 1010, y: 400))
            try await capture("film-narrow")
            try await pointer(window, from: CGPoint(x: 920, y: 400), clicks: 2)
            try await capture("film-default")
            work.ordering = []
            work.tap(pair[1].id)
            work.tap(pair[0].id)
            work.finishOrder()
            try require(work.scene.cues.first?.id == pair[1].id, "点序")
            try require(work.player.placeholder?.scene == work.sceneID, "重排时保留同页预览")
            let role = FilmRole(name: "阿澄")
            work.edit("角色") { $0.roles = [role] }
            work.assign(role.id, to: Set(pair.map(\.id)))
            work.modeHint = false
            try await wait { work.player.image != nil }
            let url = root.appendingPathComponent("试音.wav")
            try blankRecording(url)
            let source = try FilmAudio.ingest(url, into: work.store)
            work.edit("导入配音") { draft in
                for cue in pair { draft.edit(cue.id) { FilmRecording.bind(source, to: &$0) } }
                draft.music = FilmMusic(clip: FilmClip(source), loop: true)
            }
            try await wait { work.player.image != nil && work.plan != nil }
            let entered = studio.publication
            studio.undo()
            work.sync()
            try require(work.draft.music == nil && studio.canRedo, "撤销视频编辑")
            studio.undo(true)
            work.sync()
            try require(studio.publication == entered, "重做")
            try await wait { work.plan != nil && work.player.image != nil }
            work.showTimeline = true
            work.selectCue(pair[0].id)
            if let shot = work.shot { work.player.seek(shot.end - 3200) }
            try await capture("film-timeline")
            for (panel, name) in [
                (FilmPanel.roles, "roles"), (.speech, "speech-connect"), (.scene, "scene"), (.sync, "sync"),
                (.music, "music"),
                (.pages, "pages"), (.overview, "overview"), (.export, "export"),
            ] {
                work.panel = panel
                try await wait { window.attachedSheet != nil }
                try await capture("film-" + name)
                work.panel = nil
                try await wait { window.attachedSheet == nil }
            }
            work.playPage()
            try await Task.sleep(for: .milliseconds(600))
            try require(work.player.error == nil && work.player.head > (work.shot?.start ?? 0), "播放时钟未前进")
            work.player.pause()
            try require(await studio.save(), "保存 v4")
            guard let project = studio.project else { throw StudioError("项目已关闭") }
            let saved = try studio.library.load(project.id)
            try require(saved == entered && saved.wireFormat == 4, "重开草稿")
            let voices = ["林澄", "顾遥", "旅人", "守塔人"].enumerated().map { index, name in
                SpeechVoice(
                    voice_id: "local-\(index)", name: name, preview_url: nil,
                    category: index < 2 ? "cloned" : "premade", labels: ["language": "zh"])
            }
            let models = [
                SpeechModel(
                    model_id: "eleven_v3", name: "Eleven v3", can_do_text_to_speech: true,
                    maximum_text_length_per_request: 5000, languages: [.init(language_id: "zh")]),
                SpeechModel(
                    model_id: "eleven_multilingual_v2", name: "Eleven Multilingual v2",
                    can_do_text_to_speech: true, maximum_text_length_per_request: 10000,
                    languages: [.init(language_id: "zh")],
                    can_use_style: true, can_use_speaker_boost: true),
            ]
            try SpeechCatalogCache(url: catalogURL).save(
                SpeechCatalog(voices: voices, models: models, updated: Date()),
                using: SpeechCatalogCache.secret(for: "ui-test-only"))
            work.edit("测试语气标签") { draft in
                for (i, line) in draft.cues.enumerated() {
                    draft.edit(line.id) {
                        let v = voices[i % 2]
                        $0.voice = FilmVoice(id: v.id, name: v.name, model: models[0].id)
                        if i < 2 { $0.pronunciation = (i == 0 ? "[whispers] " : "[hesitates] [softly] ") + line.text }
                    }
                }
            }
            let beforeSpeech = studio.publication
            work.openSpeech()
            try await wait { window.attachedSheet != nil && work.account.cached }
            try await capture("film-speech")
            try require(work.voices == voices && work.models == models && studio.publication == beforeSpeech, "读取缓存无编辑")
            guard let sheet = window.attachedSheet else { throw StudioError("文本转语音未打开") }
            let bounds = sheet.frame.size
            let right = bounds.width - (bounds.width > 1200 ? 334 : 302)
            try await pointer(sheet, from: CGPoint(x: right + 84, y: bounds.height - 83))
            try await capture("film-speech-history")
            try await pointer(sheet, from: CGPoint(x: right + 34, y: bounds.height - 83))
            try await pointer(sheet, from: CGPoint(x: right - 64, y: 56))
            try await wait { sheet.attachedSheet != nil }
            try await capture("film-speech-review")
            if let review = sheet.attachedSheet {
                try await pointer(review, from: CGPoint(x: 47, y: 42))
                try await wait { sheet.attachedSheet == nil }
            }
            try require(studio.publication == beforeSpeech && work.queue == nil, "取消生成不应发起请求或写入")
            try await pointer(sheet, from: CGPoint(x: right - 64, y: 56))
            try await wait { sheet.attachedSheet != nil }
            if let review = sheet.attachedSheet {
                try await pointer(review, from: CGPoint(x: review.frame.width - 68, y: 42))
            }
            try await wait { work.queue == nil && work.lines.allSatisfy { $0.active != nil } }
            try await capture("film-speech-applied")
            try require(
                work.lines[0].take?.voice?.id == "local-0" && work.lines[1].take?.voice?.id == "local-1",
                "不同分镜的音色与录音须一一对应")
            try await pointer(sheet, from: CGPoint(x: bounds.width - 33, y: bounds.height - 26))
            try await wait { window.attachedSheet == nil }
            try require(work.plan?.sounds.count == 4, "文本转语音应用时间线")
            studio.undo()
            work.sync()
            try require(studio.publication == beforeSpeech, "一次撤销批量生成")
            studio.undo()
            work.sync()
            try require(studio.publication == entered, "撤销示例音色")
            try require(await studio.save(), "等待测试草稿保存")
            window.setContentSize(.init(width: 980, height: 650))
            work.openSpeech()
            try await wait { window.attachedSheet != nil }
            try await capture("film-speech-compact")
            if let compact = window.attachedSheet {
                let size = compact.frame.size
                try require(size.width <= window.frame.width && size.height <= window.frame.height, "紧凑配音界面超出窗口")
                try await pointer(compact, from: CGPoint(x: 30, y: size.height - 27))
                try await capture("film-speech-compact-pages")
                try await pointer(compact, from: CGPoint(x: 238, y: size.height - 185))
                guard let input = compact.firstResponder as? NSTextView, !input.isFieldEditor else {
                    throw StudioError("朗读稿未进入编辑")
                }
                let text = input.string
                let height = input.frame.height
                input.insertText("新的读音\n换行\n", replacementRange: NSRange(location: 0, length: 0))
                input.breakUndoCoalescing()
                try await Task.sleep(for: .milliseconds(250))
                try require(
                    input.string.hasPrefix("新的读音") && input.frame.height > height + 25
                        && studio.publication == entered, "编辑朗读稿与多行自适应")
                if let undo = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: compact.windowNumber,
                    context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)
                {
                    NSApp.postEvent(undo, atStart: false)
                }
                try await Task.sleep(for: .milliseconds(250))
                try require(input.string == text && studio.publication == entered, "撤销本句文字不应改变工程")
                try await pointer(compact, from: CGPoint(x: 58, y: size.height - 121))
                try await wait { compact.attachedSheet != nil }
                try await capture("film-speech-import")
                if let picker = compact.attachedSheet {
                    try await pointer(picker, from: CGPoint(x: 45, y: 36))
                    try await wait { compact.attachedSheet == nil }
                }
                let existing = Set(NSApp.windows.map(\.windowNumber))
                try await pointer(compact, from: CGPoint(x: 236, y: size.height - 127))
                let fresh = NSApp.windows.filter { $0.isVisible && !existing.contains($0.windowNumber) }
                guard let popup = fresh.first(where: { $0.frame.width > 300 && $0.frame.height > 300 })
                else { throw StudioError("未打开音色选择器") }
                try await pointer(popup, from: CGPoint(x: 93, y: popup.frame.height - 162))
                try await capture("film-speech-voice-selected")
                try await pointer(compact, from: CGPoint(x: size.width - 188, y: size.height - 291))
                try await pointer(compact, from: CGPoint(x: size.width - 30, y: size.height - 27))
            }
            try await wait { window.attachedSheet == nil }
            try require(work.lines.prefix(2).allSatisfy { $0.voice?.id == "local-0" }, "批量补全未分配的音色")
            try require(work.lines.suffix(2).allSatisfy { $0.voice == nil }, "不得更改未勾选的录音")
            studio.undo()
            work.sync()
            try require(studio.publication == entered, "撤销批量音色")
            try require(await studio.save(), "等待配音测试保存")
            studio.returnToComic()
            try await wait { studio.canvas?.window != nil && !studio.loadingPage }
            try require(studio.publication.pages == original.pages, "改变了漫画")
            print(
                "✓ Film workbench · resize, cue click, drag cancel, reorder, single undo, scene order, split balloon, roles, undo, playback, v4, return to canvas"
            )
        }

        // Exercise the same hover modifier as the editor without moving the system cursor.
        private static func checkCueHover(_ work: FilmWorkspace, in root: URL) async throws {
            let rect = CGRect(x: 10, y: 40, width: 354, height: 700)
            let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            @MainActor func inspector(_ point: CGPoint) -> some View {
                FilmInspector(work: work).frame(width: rect.width, height: rect.height)
                    .environment(\.inspectorTestPointer, point)
            }
            let host = NSHostingView(rootView: inspector(.zero))
            window.contentView = host
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            @MainActor func sample(_ point: CGPoint, _ name: String) async throws -> Data {
                host.rootView = inspector(point)
                try await Task.sleep(for: .milliseconds(350))
                window.displayIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw StudioError("无法读取对白卡片")
                }
                host.cacheDisplay(in: host.bounds, to: rep)
                let scale = CGFloat(rep.pixelsWide) / rect.width
                let region = CGRect(x: 200 * scale, y: 336 * scale, width: 4, height: 4)
                guard let image = rep.cgImage, let patch = image.cropping(to: region) else {
                    throw StudioError("无法截取对白卡片")
                }
                try image.encoded().write(to: root.appendingPathComponent("film-hover-" + name + ".png"))
                return try patch.encoded()
            }
            let before = work.cueID
            let idle = try await sample(.zero, "idle")
            let over = try await sample(CGPoint(x: 140, y: 336), "second")
            let out = try await sample(CGPoint(x: 140, y: 280), "first")
            guard idle != over, idle == out, work.cueID == before else { throw StudioError("对白悬停或移出状态异常") }
        }

        private static func pointer(_ window: NSWindow, from: CGPoint, to: CGPoint? = nil, clicks: Int = 1)
            async throws
        {
            let steps = to == nil ? 1 : 12
            let now = ProcessInfo.processInfo.systemUptime
            for i in 0..<(steps + 1) * clicks {
                let step = i % (steps + 1)
                let type: NSEvent.EventType =
                    step == 0 ? .leftMouseDown : (step == steps ? .leftMouseUp : .leftMouseDragged)
                let point = from + ((to ?? from) - from) * (CGFloat(step) / CGFloat(steps))
                guard
                    let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: now + Double(i) / 60,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 31,
                        clickCount: i / (steps + 1) + 1, pressure: 1
                    )
                else { throw StudioError("无法创建剪辑台鼠标事件") }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(300))
        }

        private static func blankRecording(_ url: URL) throws {
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
            let output = try AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                ])
            let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 55000)!
            samples.frameLength = 55000
            for i in 0..<2 { samples.floatChannelData![i].initialize(repeating: 0, count: 55000) }
            try output.write(from: samples)
        }
    }
    private final class DebugSpeechHTTP: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url, url.host == "api.elevenlabs.io",
                url.path.hasPrefix("/v1/text-to-speech/local-"), url.path.hasSuffix("/with-timestamps"),
                let root = ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"],
                let data = try? Data(contentsOf: URL(fileURLWithPath: root).appendingPathComponent("试音.wav")),
                let body = try? JSONEncoder().encode(["audio_base64": data]),
                let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }
#endif
