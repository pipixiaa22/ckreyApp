#if DEBUG
import AppKit

extension DebugTour {
    static func checkEnglish(_ window: NSWindow, _ studio: Studio, capture: (String) async throws -> Void) async throws {
        let root = studio.library.root
        studio.openFile(root.appendingPathComponent("english.sbe"))
        for _ in 0..<600 where studio.busy != nil || !studio.editing || studio.loadingPage {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let project = studio.project, studio.pageCount == 4 else { throw StudioError("英文导出示例未打开") }
        let original = studio.publication, revision = studio.revision
        let originalBytes = try original.encoded()
        let history = try studio.library.history(project.id).count
        let undo = studio.canUndo, redo = studio.canRedo
        let ids = [original.pages[0].id, original.pages[2].id]
        let plan = ExportPlan(scope: .specified, orderedIDs: ids, revision: revision)
        testPlan = plan
        let book = try plan.resolve(in: original, revision: revision)
        let source = EnglishSource(book: original, selected: book, revision: revision, caption: "")
        let store = EnglishStore(project: project.id, library: root, base: root)
        let native = ProcessInfo.processInfo.environment["MANGA_STUDIO_APPLE_TRANSLATION"] == "1"
        var memory = EnglishMemory()
        for line in source.lines where !native {
            let value: String
            if line.source.contains("潮汐") { value = "Tonight, a new line appeared on the tide chart." }
            else if line.source.contains("望潮岬") { value = "CAPE TIDE" }
            else if line.source.contains("风") { value = "The wind?" }
            else { value = "Listen! A ship!" }
            memory.accept(line, translation: value)
        }
        try store.write(memory)
        studio.showExport()
        try await Task.sleep(for: .milliseconds(380))
        try await capture("english-export")
        guard let sheet = window.attachedSheet else { throw StudioError("未打开导出") }
        @MainActor func press(_ host: NSWindow, _ x: CGFloat, _ y: CGFloat) async throws {
            guard let view = host.contentView else { throw StudioError("未找到导出窗口") }
            let point = view.convert(CGPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                    context: nil, eventNumber: 29, clickCount: 1, pressure: 1) else { throw StudioError("点击失败") }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(450))
        }
        try await press(sheet, 725, 278)
        try await capture("english-review")
        guard let review = sheet.attachedSheet else { throw StudioError("未进入英文校对") }
        if native {
            try await press(review, 510, 70)
            try await capture("apple-start")
            for _ in 0..<1200 {
                memory = try store.read()
                if !source.lines.contains(where: memory.missing) { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            try await capture("apple-result")
            guard !source.lines.contains(where: memory.missing),
                  source.lines.contains(where: { $0.needsTranslation && $0.source != memory.text($0) }) else {
                throw StudioError("Apple 未返回完整的示例译文")
            }
            print("✓ Apple 实际翻译", source.lines.map(memory.text))
        }
        guard let first = source.lines.first else { throw StudioError("缺少英文对白") }
        if !native {
            try await press(review, 598, 216)
            guard let field = review.firstResponder as? NSTextView, field.isEditable else {
                throw StudioError("英文译文不能直接编辑")
            }
            let edited = "Tonight, a new line appeared on the tide chart. Someone had marked the exact moment our ship would return to the lighthouse."
            field.insertText(edited, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
            memory.edit(first, text: edited)
        }
        try await press(review, 340, 74)
        try await capture("english-pair")
        try await press(review, 785, 555)
        try await capture("english-applied")
        guard sheet.attachedSheet == nil, studio.publication == original, studio.revision == revision else {
            throw StudioError("英文校对修改了源文档或无法完成")
        }
        // No browser is launched. Exercise independent platform choices,
        // then return to the local destination for the actual file write.
        try await press(sheet, 751, 76)
        try await press(sheet, 751, 173)
        try await capture("platform-original")
        try await press(sheet, 748, 296)
        try await capture("platform-mixed")
        try await press(sheet, 605, 76)
        try await capture("english-back-local")
        try await press(sheet, 790, 556)
        for _ in 0..<500 where studio.busy != nil || window.attachedSheet != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard try store.read() == memory else {
            throw StudioError("英文草稿保存不一致")
        }
        let folder = root.appendingPathComponent(project.name + "-EN")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .sorted { $0.path < $1.path }
        guard files.count == 2, studio.publication == original, studio.revision == revision, !studio.dirty else {
            throw StudioError("检查英文成品数量与中文稿隔离失败")
        }
        guard try studio.publication.encoded() == originalBytes,
              try studio.library.history(project.id).count == history,
              studio.canUndo == undo, studio.canRedo == redo else { throw StudioError("原稿、撤销或历史记录受到影响") }
        let result = try source.edition(memory)
        guard let id = first.layer, let old = original.cover.element(.layer(id)),
              let fitted = result.book.cover.element(.layer(id)),
              native || old.bubble.rect != fitted.bubble.rect, fitted.bubble.overflowingLobes.isEmpty else {
            throw StudioError("长译文没有完成气泡适配")
        }
        print("✓ 英文框体", old.bubble.rect.size, "→", fitted.bubble.rect.size,
              "字号", Lettering.composed(fitted.bubble, lobe: 0).bodySize)
        for (i, page) in result.book.pages.enumerated() {
            let renderer = try await studio.provider.renderer(page, number: i+1, playhead: nil, preview: false)
            guard try Data(contentsOf: files[i]) == FrameDesign().imageData(renderer, format: .png, quality: 0.94)
            else { throw StudioError("英文成品与英文快照不一致") }
        }
        print("✓ 英文版核对、指定页 PNG、原稿及版本不变")
        // Keep the editor and platform screenshots on the same four-page sample.
        studio.goToPage(2)
        for _ in 0..<300 where studio.loadingPage { try await Task.sleep(for: .milliseconds(20)) }
        if let twin = studio.doc.layers.first(where: { $0.kind == .bubble && $0.bubble.lobeCount == 2 }) {
            studio.select(.layer(twin.id))
            studio.tab(.type)
            try await capture("editor-type")
            studio.tab(.object)
            try await capture("editor-shape")
        }
    }
}
#endif
