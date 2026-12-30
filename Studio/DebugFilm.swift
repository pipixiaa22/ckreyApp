#if DEBUG
    import AVFoundation
    import AppKit
    import SwiftUI

    extension DebugTour {
        static func checkFilm(_ window: NSWindow, _ studio: Studio, capture: @MainActor (String) async throws -> Void)
            async throws
        {
            let root = studio.library.root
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
            let original = studio.publication
            let pages = try ExportPlan.parse("8,2,5", in: original)
            studio.startFilm(ids: pages)
            guard let work = studio.filmSession else { throw StudioError("没有视频工作台") }
            try await wait { work.player.image != nil }
            try require(studio.publication == original && !studio.dirty, "打开预览意外更改漫画")
            try require(work.plan?.shots.map(\.number) == [8, 2, 5], "选页顺序")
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
                (FilmPanel.roles, "roles"), (.scene, "scene"), (.sync, "sync"), (.music, "music"),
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
            studio.returnToComic()
            try await wait { studio.canvas?.window != nil && !studio.loadingPage }
            try require(studio.publication.pages == original.pages, "改变了漫画")
            print("✓ Film workbench · resize, cue click, drag cancel, reorder, single undo, scene order, split balloon, roles, undo, playback, v4, return to canvas")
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
                let type: NSEvent.EventType = step == 0 ? .leftMouseDown : (step == steps ? .leftMouseUp : .leftMouseDragged)
                let point = from + ((to ?? from) - from) * (CGFloat(step) / CGFloat(steps))
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: now + Double(i) / 60,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 31, clickCount: i / (steps + 1) + 1, pressure: 1
                ) else { throw StudioError("无法创建剪辑台鼠标事件") }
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
#endif
