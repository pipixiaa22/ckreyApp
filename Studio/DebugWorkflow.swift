#if DEBUG
    import AppKit
    import SwiftUI

    extension DebugTour {
        static var testPlan: ExportPlan?

        static func checkWorkflow(
            _ window: NSWindow, _ studio: Studio,
            capture: @MainActor (String) async throws -> Void
        ) async throws {
            let root = studio.library.root
            if StudioMotion.testReduced { print("✓ Isolated reduced-motion branch enabled") }
            @MainActor func press(_ window: NSWindow, x: CGFloat, y: CGFloat) async throws {
                guard let content = window.contentView else { throw StudioError("未找到面板内容") }
                let local = CGPoint(x: x, y: content.isFlipped ? y : content.bounds.height - y)
                let point = content.convert(local, to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard
                        let click = NSEvent.mouseEvent(
                            with: type, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 51, clickCount: 1, pressure: 1)
                    else { throw StudioError("无法生成鼠标事件") }
                    NSApp.postEvent(click, atStart: false)
                }
                try await Task.sleep(for: .milliseconds(380))
            }
            @MainActor func require(_ success: Bool, _ reason: String) throws {
                guard success else { throw StudioError("窗口流程失败 · " + reason) }
            }
            @MainActor func ready() async throws {
                for _ in 0..<800 where studio.busy != nil || studio.loadingPage || studio.canvas?.window == nil {
                    try await Task.sleep(for: .milliseconds(10))
                }
                try require(
                    studio.busy == nil && !studio.loadingPage && studio.warning == nil && studio.resourceProblem == nil,
                    studio.warning ?? studio.resourceProblem ?? "等待页面")
                try await Task.sleep(for: .milliseconds(100))
            }
            @MainActor func closeSheet() async throws {
                studio.sheet = nil
                for _ in 0..<180 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(15)) }
                try require(window.attachedSheet == nil, "关闭面板")
            }
            @MainActor func editors(in view: NSView) -> [StudioTextView] {
                if let input = view as? StudioTextView { return [input] }
                return view.subviews.flatMap { editors(in: $0) }
            }
            @MainActor func key(_ code: UInt16, _ symbol: String, flags: NSEvent.ModifierFlags = []) -> NSEvent {
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: symbol, charactersIgnoringModifiers: symbol, isARepeat: false, keyCode: code)!
            }
            studio.openFile(root.appendingPathComponent("fixtures/workflow.sbe"))
            try await ready()
            guard let canvas = studio.canvas else { throw StudioError("未找到画布") }
            let original = studio.publication
            try require(studio.pageCount == 12 && studio.sources.values.count == 1, "12 页工程与活动页")
            @MainActor func mouse(
                _ type: NSEvent.EventType, _ p: CGPoint, flags: NSEvent.ModifierFlags = [], count: Int = 1
            ) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: canvas.convert(canvas.screen(p), to: nil),
                    modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil, eventNumber: 7, clickCount: count, pressure: 1)!
            }
            @MainActor func drag(from: CGPoint, to: CGPoint, cancel: Bool = false) {
                canvas.mouseDown(with: mouse(.leftMouseDown, from))
                for n in 1...7 {
                    canvas.mouseDragged(with: mouse(.leftMouseDragged, from + (to - from) * (CGFloat(n) / 7)))
                }
                if cancel { canvas.cancelOperation(nil) } else { canvas.mouseUp(with: mouse(.leftMouseUp, to)) }
            }

            studio.goToPage(4)
            try await ready()
            studio.select(.none)
            let pageFive = studio.doc
            let ids = pageFive.layers.map(\.id)
            drag(from: CGPoint(x: 38, y: 33), to: CGPoint(x: 835, y: 510))
            try require(Set(studio.selectedIDs) == Set(ids), "拖出选区")
            let position = studio.doc.layers[0].bounds.center
            drag(from: position, to: position + CGPoint(x: 17, y: 15))
            let moved = studio.doc
            try require(
                moved.layers[0].pose.pos != pageFive.layers[0].pose.pos
                    && (moved.layers[0].pose.pos - pageFive.layers[0].pose.pos
                        - (moved.layers[1].pose.pos - pageFive.layers[1].pose.pos)).length < 0.01,
                "整体移动共享位移")
            studio.undo()
            try require(studio.doc == pageFive, "移动撤销")
            studio.groupSelection()
            try require(studio.selectedGroup != nil, "编组")
            studio.tab(.layers)
            try await capture("group")
            let privateBoard = NSPasteboard.withUniqueName()
            defer { privateBoard.releaseGlobally() }
            canvas.focus()
            try require(
                NSApp.sendAction(#selector(StudioCanvas.copy(_:)), to: window.firstResponder, from: privateBoard)
                    && privateBoard.string(forType: LayerPayload.type) == studio.layerClipboard?.token,
                "画布复制响应链")
            studio.undo()
            try require(studio.doc == pageFive, "解组回退")
            let id = ids[1]
            studio.select(.layer(id))
            canvas.sync()
            let beforeRevision = studio.revision
            let center = studio.current!.bounds.center
            let dragPoint = center + CGPoint(x: 45, y: 40)
            canvas.mouseDown(with: mouse(.leftMouseDown, center))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, dragPoint))
            try require(studio.previewingInteraction && studio.doc != pageFive && studio.revision == beforeRevision
                        && studio.currentPage.artwork == pageFive, "移动只更新手势草稿")
            try require(canvas.subviews.contains { $0 is InteractiveLayerPreview }, "气泡独立合成")
            canvas.cancelOperation(nil)
            try require(studio.doc == pageFive && !studio.previewingInteraction && studio.revision == beforeRevision
                        && !canvas.subviews.contains { $0 is InteractiveLayerPreview }, "取消移动并清除气泡缓存")
            // The lower-right corner of this fixture overlaps the third tail.
            let handle = canvas.handles(studio.current!)[0]
            guard case .resize = canvas.control(handle) else { throw StudioError("未命中缩放手柄") }
            let corner = canvas.world(handle)
            drag(from: corner, to: corner - CGPoint(x: 30, y: 24))
            let resized = studio.doc
            try require(studio.current!.localRect.width > pageFive.layers[1].localRect.width
                        && studio.currentPage.artwork == resized
                        && studio.revision == beforeRevision + 1, "缩放一次提交")
            studio.undo()
            try require(studio.doc == pageFive, "缩放撤销")
            studio.undo(true)
            try require(studio.doc == resized, "缩放重做")
            studio.undo()
            studio.sliding(true)
            let angle = studio.field(\.pose.rotation, 0)
            for value in [-2, -4, -6] { angle.wrappedValue = CGFloat(value) }
            try require(studio.previewingInteraction && studio.current?.pose.rotation == -6, "旋转预览")
            studio.sliding(false)
            try require(studio.currentPage.artwork == studio.doc && !studio.previewingInteraction
                        && !canvas.subviews.contains { $0 is InteractiveLayerPreview }, "旋转提交并清除气泡缓存")
            let rotation = studio.doc
            canvas.setZoom(0.78)
            for i in 0..<3 {
                let e = studio.current!
                let target = e.bubble.tips[i].applying(e.pose.transform)
                drag(from: target, to: target + CGPoint(x: -10, y: 21))
                try require(
                    studio.activeTail == i && studio.current!.bubble.tips[i] != e.bubble.tips[i], "第 \(i + 1) 条尾尖")
                let before = studio.current!
                guard let curve = before.bubble.bezier(at: i) else { throw StudioError("尾巴无法编辑") }
                let handle = curve.first.applying(before.pose.transform)
                drag(from: handle, to: handle + CGPoint(x: 15, y: 6))
                let changed = studio.current!
                try require(
                    changed.bubble.curve(i) != before.bubble.curve(i) && changed.bubble.tips == before.bubble.tips,
                    "尾根手柄")
                let moved = changed.bubble.bezier(at: i)!
                let last = moved.second.applying(changed.pose.transform)
                drag(from: last, to: last + CGPoint(x: 10, y: -12), cancel: true)
                try require(studio.current == changed, "取消曲线手势")
                let outside = moved.position(0.6).applying(changed.pose.transform)
                try require(
                    canvas.hit(outside) == .layer(id) && canvas.hit(outside, hovering: true) == .layer(id), "尾巴命中")
            }
            canvas.fit()
            studio.activeTail = 0
            studio.tab(.object)
            try await capture("curves")
            for _ in 0..<6 { studio.undo() }
            try require(studio.doc == rotation, "逐条撤销三尾巴")
            studio.undo()
            try require(studio.doc == pageFive, "还原旋转")
            let typed = studio.current!.bubble
            studio.editBubble("双联竖排") { $0.layoutOptions?.direction = .verticalRL }
            let beforeEdit = studio.current!
            canvas.startText(1)
            guard let field = canvas.textView else { throw StudioError("没有画布输入框") }
            let oldSecond = beforeEdit.bubble.string(1)
            let start = NSRange(location: 0, length: 0)
            field.setSelectedRange(start)
            field.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: start)
            try require(field.hasMarkedText() && studio.current == beforeEdit, "组字期间不得写文档")
            let rect = field.firstRect(forCharacterRange: field.markedRange(), actualRange: nil)
            try require(!rect.isEmpty && rect.origin.valid, "候选窗位置")
            field.insertText("你", replacementRange: field.markedRange())
            field.unmarkText()
            canvas.focus()
            canvas.finishText()
            try require(
                studio.current?.bubble.string(0) == typed.string(0)
                    && studio.current?.bubble.string(1) == "你" + oldSecond,
                "第二联候选只提交一次")
            studio.undo()
            try require(studio.current == beforeEdit, "输入和扩框一次撤销")
            studio.undo()
            try require(studio.doc == pageFive, "双联还原")
            print("✓ Marquee, grouped move, curve handle drags, escape, exterior hit, marked-text composition and undo")

            let match = studio.dialogueResults("不要回头").first!
            try require(studio.locate(match), "对白定位")
            try await ready()
            studio.tab(.type)
            try await capture("vertical")
            let layer = studio.current!
            let layout = Lettering.composed(layer.bubble, lobe: 0)
            let cell = layout.lines[1].cells[1]
            let local = cell.box.relative(.init(x: 0.2, y: 0.2))
            let world = local.applying(layer.pose.transform)
            canvas.mouseDown(with: mouse(.leftMouseDown, world, count: 2))
            guard let editor = canvas.textView else { throw StudioError("没有竖排编辑器") }
            try require(editor.selectedRange().location == cell.source.location, "竖排列与光标")
            editor.keyDown(with: key(125, "\u{f701}"))
            try require(editor.selectedRange().location == NSMaxRange(cell.source), "竖排下箭头")
            editor.keyDown(with: key(126, "\u{f700}", flags: .shift))
            try require(editor.selectedRange() == cell.source && studio.selectedTextRange == cell.source, "竖排键盘选区")
            editor.setSelectedRange(start)
            privateBoard.clearContents()
            privateBoard.setString("👨‍👩‍👧‍👦", forType: .string)
            try require(
                window.firstResponder === editor && editor.readSelection(from: privateBoard, type: .string),
                "文字编辑保留原生粘贴")
            editor.didChangeText()
            canvas.focus()
            canvas.finishText()
            try require(studio.current!.bubble.runs[0].startUTF16 == match.range.location + "👨‍👩‍👧‍👦".utf16.count, "组合表情平移高亮")
            studio.undo()
            try require(studio.current == layer, "局部样式撤销")
            // A stale layout and a delayed callback must both lose to the last
            // committed input when the page changes before a layout can complete.
            canvas.startText(0)
            guard let longEditor = canvas.textView else { throw StudioError("缺少长文测试输入框") }
            let long = String(repeating: "等一等，", count: 140)
            longEditor.insertText(long, replacementRange: NSRange(location: 0, length: longEditor.string.utf16.count))
            longEditor.insertText("最后一句", replacementRange: NSRange(location: long.utf16.count, length: 0))
            try require(longEditor.preparingLayout, "长文应合并连续输入")
            for _ in 0..<200 where longEditor.preparingLayout { try await Task.sleep(for: .milliseconds(10)) }
            try require(studio.current?.bubble.text == long + "最后一句", "合并长文结果")
            longEditor.insertText("。", replacementRange: NSRange(location: longEditor.string.utf16.count, length: 0))
            studio.goToPage(6)
            longEditor.insertText("过期", replacementRange: NSRange(location: 0, length: 0))
            try await ready()
            try require(studio.currentPage == original.pages[6], "过期输入不得写到另一页")
            studio.goToPage(7)
            try await ready()
            longEditor.insertText("过期回调", replacementRange: NSRange(location: 0, length: 0))
            try require(studio.current?.bubble.text == long + "最后一句。", "切页前提交最后一次改动并拒绝已销毁的输入框")
            studio.undo()
            try require(studio.publication == original, "长文只产生一次历史")
            print("✓ Coalesced 560+ graphemes, committed on navigation, rejected stale callback")
            studio.showDialogue = true
            studio.dialogueQuery = "灯"
            try await capture("dialogue")
            let anchor = canvas.convert(CGPoint(x: canvas.bounds.maxX, y: 0), to: nil)
            try await press(window, x: anchor.x + 118, y: window.contentView!.bounds.height - anchor.y + 182)
            try require(studio.pageIndex == 7 && studio.selectedTextRange == NSRange(location: 0, length: 1), "单击对白定位")
            guard let draft = editors(in: window.contentView!).first(where: { $0.draft != nil }) else {
                throw StudioError("没有对白草稿框")
            }
            try await capture("dialogue-hit")
            window.makeFirstResponder(draft)
            draft.insertText("草稿", replacementRange: NSRange(location: 0, length: 1))
            try require(studio.publication == original, "草稿不能提前写入")
            draft.keyDown(with: key(53, "\u{1b}"))
            try await Task.sleep(for: .milliseconds(120))
            try require(studio.publication == original, "Esc 放弃对白草稿")
            try await press(window, x: anchor.x + 118, y: window.contentView!.bounds.height - anchor.y + 182)
            guard let commit = editors(in: window.contentView!).first(where: { $0.draft != nil }) else {
                throw StudioError("再次选中对白失败")
            }
            window.makeFirstResponder(commit)
            commit.insertText("明灯", replacementRange: NSRange(location: 0, length: 1))
            commit.keyDown(with: key(36, "\r", flags: .command))
            try await Task.sleep(for: .milliseconds(120))
            try require(studio.current?.bubble.text.hasPrefix("明灯亮以前") == true, "⌘↩ 提交草稿")
            studio.undo()
            try require(studio.publication == original, "对白草稿一次撤销")
            studio.showDialogue = false
            canvas.focus()
            studio.editBubble("模拟字体缺失") { $0.setFont("验收临时缺失字体") }
            try await Task.sleep(for: .milliseconds(300))
            studio.sheet = .fonts
            try await capture("font-repair")
            try await closeSheet()
            studio.undo()
            try require(studio.publication == original, "字体面板取消与撤销")
            testPlan = ExportPlan(
                scope: .specified, orderedIDs: [7, 1, 4].map { original.pages[$0].id }, revision: studio.revision)
            studio.showExport()
            try await capture("export-order")
            guard let sheet = window.attachedSheet else { throw StudioError("缺少导出面板") }
            try await press(sheet, x: 785, y: 185)
            guard let order = sheet.attachedSheet else { throw StudioError("勾选与排序无法打开") }
            try await capture("export-picker")
            guard let content = order.contentView else { throw StudioError("缺少排序内容") }
            try await press(order, x: content.bounds.width - 45, y: 30)
            try await capture("export-cleared")
            try await press(order, x: content.bounds.width - 103, y: content.bounds.height - 32)
            for _ in 0..<80 where sheet.attachedSheet != nil { try await Task.sleep(for: .milliseconds(20)) }
            try require(sheet.attachedSheet == nil && studio.pageIndex == 7, "取消排序并保留当前页")
            try await capture("export-cancelled")
            try await press(sheet, x: 790, y: 556)
            for _ in 0..<600 where studio.busy != nil || window.attachedSheet != nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            let destination = root.appendingPathComponent("望潮岬 · 末班船")
            let files = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
                .sorted { $0.path < $1.path }
            try require(files.count == 3 && studio.pageIndex == 7 && window.attachedSheet == nil, "执行本地指定页导出")
            for (i, index) in [7, 1, 4].enumerated() {
                let render = try await studio.provider.renderer(
                    original.pages[index], number: index + 1, playhead: nil, preview: false)
                let expected = try FrameDesign().imageData(render, format: .png, quality: 0.94)
                try require(try Data(contentsOf: files[i]) == expected, "实际导出成品顺序")
            }
            for format in [PublicationFormat.pdf, .cbz] {
                studio.showExport()
                try await Task.sleep(for: .milliseconds(450))
                guard let publishing = window.attachedSheet else { throw StudioError("缺少出版面板") }
                try await press(publishing, x: format == .pdf ? 710 : 789, y: 242)
                try await capture("publish-" + format.rawValue)
                try await press(publishing, x: 790, y: 556)
                for _ in 0..<600 where studio.busy != nil || window.attachedSheet != nil {
                    try await Task.sleep(for: .milliseconds(10))
                }
                let file = destination.appendingPathExtension(format.rawValue)
                try require(studio.pageIndex == 7 && window.attachedSheet == nil &&
                    FileManager.default.fileExists(atPath: file.path), "出版面板导出 " + format.rawValue)
                if format == .pdf {
                    try require(CGPDFDocument(file as CFURL)?.numberOfPages == 3, "出版面板保留选页")
                }
            }
            print("✓ 导出窗口选页 PDF、CBZ")
            studio.editBubble("模拟文字超出") { b in
                b.layoutOptions?.growFirst = false
                b.layoutOptions?.minimumSize = CGFloat(b.font_pt)
                b.setText(String(repeating: "调整气泡。", count: 17))
            }
            testPlan = ExportPlan(
                scope: .specified, orderedIDs: [7, 1, 4].map { original.pages[$0].id }, revision: studio.revision)
            studio.showExport()
            try await Task.sleep(for: .milliseconds(480))
            guard let warningSheet = window.attachedSheet else { throw StudioError("没有成品设置") }
            try await press(warningSheet, x: 790, y: 556)
            try await capture("overflow")
            guard let alert = warningSheet.attachedSheet else { throw StudioError("未提示文字超出") }
            try await press(alert, x: 480, y: 100)
            try await Task.sleep(for: .milliseconds(290))
            try require(
                window.attachedSheet == nil && studio.current?.id == layer.id && studio.inspector == .type, "溢出定位")
            studio.undo()
            try require(studio.publication == original, "撤销溢出示例")
            testPlan = nil
            print(
                "✓ Vertical keyboard selection, dialogue drafts, actual UI export bytes, cancel and overflow navigation"
            )
            NSApp.appearance = NSAppearance(named: .aqua)
            window.appearance = NSAppearance(named: .aqua)
            window.setContentSize(.init(width: 1010, height: 672))
            for i in [11, 2, 10, 9, 0, 6, 2, 7] { studio.goToPage(i) }
            try await ready()
            try require(studio.pageIndex == 7 && studio.sources.values.keys.first == studio.doc.base?.ref, "快速翻页")
            studio.tab(.type)
            try await capture("compact-vertical")
            try require(studio.publication == original, "工作流未改写原始示例")
            await studio.home()
            try require(!studio.editing, "返回项目库")
            print(
                "✓ Twelve-page workflow, vertical caret, selection styles, font preview, ordered export and compact appearance"
            )
        }
    }
#endif
