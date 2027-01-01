import AppKit
import Foundation
import Translation

private actor TranslationServer {
    var received = [[String]]()
    func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
        guard request.httpMethod == "POST",
              request.url?.absoluteString == "https://translation.googleapis.com/language/translate/v2",
              request.value(forHTTPHeaderField: "X-Goog-Api-Key") == "mock-secret",
              let data = request.httpBody, let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(payload.keys) == Set(["source", "target", "format", "q"]),
              payload["source"] as? String == "zh-CN", payload["target"] as? String == "en",
              payload["format"] as? String == "text", let texts = payload["q"] as? [String]
        else { throw StudioError("无效的翻译请求") }
        received.append(texts)
        let response = try JSONSerialization.data(withJSONObject: [
            "data": ["translations": texts.map { ["translatedText": $0 == "风" ? "Wind" : "Cloud"] }]
        ])
        return (response, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

extension Checks {
    @MainActor static func englishExport(_ root: URL) async throws {
        let library = try Library(root: root.appendingPathComponent("english-library"))
        let studio = Studio(library: library)
        var art = Artwork()
        art.rect = CGRect(x: 0, y: 0, width: 760, height: 960)
        var bubble = Balloon.make(style: "triple", canvas: art.rect)
        bubble.setText("风", lobe: 0)
        bubble.setText("云", lobe: 1)
        bubble.setText("风", lobe: 2)
        bubble.layoutOptions = LayoutOptions(size: bubble.font_pt)
        bubble.layoutOptions?.direction = .verticalRL
        bubble.styleText(NSRange(location: 0, length: 1), lobe: 0) { $0.color = "#ff112233" }
        var hidden = Element(.bubble(Balloon()))
        hidden.bubble.setText("隐藏的中文")
        hidden.pose.visible = false
        var invisible = hidden
        invisible.id = UUID()
        invisible.pose.visible = true
        invisible.pose.opacity = 0
        let layer = Element(.bubble(bubble), at: CGPoint(x: 380, y: 450))
        art.layers = [layer, hidden, invisible]
        let single = Publication(art)
        let old = PublicationPage(art)
        var extra = old
        extra.id = UUID()
        extra.artwork.layers[0].bubble.setText("不应发送", lobe: 1)
        let book = Publication(pages: [extra, old])
        let project = Project(name: "翻译验证")
        studio.enter(project, book, .init())
        let before = try studio.publication.encoded(), revision = studio.revision
        let source = EnglishSource(book: book, selected: .init(pages: [old]), revision: revision, caption: "题注")
        try check(source.lines.count == 4 && source.lines.map(\.source) == ["风", "云", "风", "题注"])
        try check(Set(source.lines.map(\.id)).count == 4)
        let file = EnglishStore(project: project.id, library: library.root, base: root)
        let server = TranslationServer()
        let api = GoogleTranslation { try await server.respond($0) }
        func session(_ source: EnglishSource, _ api: GoogleTranslation, engine: EnglishEngine = .google) -> EnglishReviewModel {
            let model = EnglishReviewModel(source: source, store: file, provider: studio.provider, active: .init(), design: .init(),
                  playheads: [:], page: nil, client: api)
            if engine == .google { model.engine = .google }
            return model
        }
        func wait(_ model: EnglishReviewModel) async throws {
            for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
            try check(!model.busy && model.error.isEmpty, model.error)
        }
        try check(AppleTranslation.input("今晚，潮汐表上\n多了一行字。") == "今晚，潮汐表上多了一行字。")
        try check(AppleTranslation.input("你，\r\n 还好吗？\n我很好\n\n真的") == "你，还好吗？\n我很好\n\n真的")
        let local = session(source, api, engine: .apple)
        await local.load()
        try check(local.engine == .apple)
        func begin(_ lines: [EnglishLine]) throws -> EnglishTranslationJob {
            local.translate(lines, key: "")
            guard let job = local.localJob, local.busy, !local.showKey else { throw StudioError("未启动本地翻译") }
            return job
        }
        var prepared = 0, calls = [[String]]()
        let apple = AppleTranslation(status: { .supported }, prepare: { prepared += 1 }, responses: { texts in
            calls.append(texts)
            return texts.enumerated().reversed().map { i, text in
                TranslationSession.Response(sourceLanguage: AppleTranslation.source, targetLanguage: AppleTranslation.target,
                    sourceText: text, targetText: text == "风" ? "Wind" : "Cloud",
                    clientIdentifier: String(i))
            }
        })
        let unsupported = AppleTranslation(status: { .unsupported }, prepare: apple.prepare, responses: apple.responses)
        await local.translateLocally(try begin(local.missing), using: unsupported)
        try check(!local.busy && !local.error.isEmpty && !local.showKey && prepared == 0 && calls.isEmpty)
        let decline = AppleTranslation(status: { .supported }, prepare: { throw CancellationError() }, responses: apple.responses)
        await local.translateLocally(try begin(local.missing), using: decline)
        try check(!local.busy && local.error.contains("取消") && calls.isEmpty && local.missing.count == 4)
        let partial = AppleTranslation(status: { .installed }, prepare: apple.prepare, responses: { _ in [] })
        await local.translateLocally(try begin(local.missing), using: partial)
        try check(!local.busy && !local.error.isEmpty && local.missing.count == 4 && prepared == 0)
        let stale = try begin(local.missing)
        local.cancel()
        let pending = try begin(local.missing)
        await local.translateLocally(stale, using: apple)
        try check(local.busy && calls.isEmpty && local.localJob?.id == pending.id)
        await local.translateLocally(pending, using: apple)
        try await wait(local)
        try check(local.availability == .installed && calls == [["风", "云", "题注"]] && prepared == 1)
        try check(local.missing.isEmpty && source.lines.map(local.memory.text) == ["Wind", "Cloud", "Wind", "Cloud"])
        local.memory.edit(source.lines[0], text: "My edit")
        let installed = AppleTranslation(status: { .installed }, prepare: apple.prepare, responses: apple.responses)
        await local.translateLocally(try begin(local.automatic), using: installed)
        try check(try prepared == 1 && local.memory.text(source.lines[0]) == "My edit" && file.read().text(source.lines[0]) == "Wind")
        try check(try source.edition(local.memory).book.cover.layers[0].bubble.lobes == ["My edit", "Cloud", "Wind"])
        let googleCalls = await server.received
        try check(try googleCalls.isEmpty && !local.showKey && studio.publication.encoded() == before)
        try file.write(EnglishMemory())
        print("✓ Apple 本地翻译模拟，下载、拒绝、取消、乱序、缺失、去重、手改与云端隔离")
        let work = session(source, api)
        await work.load()
        try check(work.missing.count == 4 && (try? source.edition(work.memory)) == nil)
        work.translate(work.missing, key: "mock-secret")
        try await wait(work)
        let requests = await server.received
        try check(requests == [["风", "云", "题注"]], "同句去重并排除隐藏与未选内容")
        try check(work.missing.isEmpty && work.memory.text(source.lines[0]) == "Wind")
        work.memory.edit(source.lines[0], text: "A breeze!")
        work.memory.edit(source.lines[3], text: "Chapter 1")
        work.translate(work.automatic, key: "mock-secret")
        try await wait(work)
        var edition: EnglishEdition?
        work.finish(apply: true) { edition = $0 }
        try await wait(work)
        guard let edition else { throw StudioError("没有生成英文副本") }
        let result = edition.book.cover.layers[0].bubble
        try check(result.lobes == ["A breeze!", "Cloud", "Wind"])
        try check(result.layoutOptions?.direction == .horizontal && result.runs.isEmpty && result.valid)
        try check(result.tips == bubble.tips && result.rect == bubble.rect && result.fill == bubble.fill)
        try check(edition.book.cover.layers[1] == hidden && edition.book.cover.layers[2] == invisible)
        try check(edition.output(FrameDesign(caption: "题注")).caption == "Chapter 1")
        try check(try studio.publication.encoded() == before && studio.revision == revision && !studio.canUndo && !studio.dirty)
        try check(try file.read() == work.memory)
        let disk = try String(contentsOf: file.file, encoding: .utf8)
        try check(!disk.contains("mock-secret") && !disk.contains("隐藏的中文"))
        try check(try EnglishStore(project: "other", library: library.root, base: root).read().entries.isEmpty)
        let reopened = session(source, api)
        await reopened.load()
        try check(reopened.missing.isEmpty && reopened.memory.text(source.lines[0]) == "A breeze!")
        var changed = old
        changed.artwork.layers[0].bubble.setText("天", lobe: 1)
        let modified = EnglishSource(book: book, selected: .init(pages: [changed]), revision: revision + 1, caption: "题注")
        let fresh = session(modified, api)
        await fresh.load()
        try check(fresh.missing.map(\.source) == ["天"])
        try check(fresh.memory.text(modified.lines[0]) == "A breeze!")
        let one = EnglishSource(book: single, selected: single, revision: 0, caption: "")
        let wrapped = Publication(art)
        let again = EnglishSource(book: wrapped, selected: wrapped, revision: 1, caption: "")
        try check(one.lines.map(\.id) == again.lines.map(\.id))
        var long = work.memory
        long.edit(source.lines[1], text: String(repeating: "Too long to fit. ", count: 45))
        try check(try source.edition(long).book.cover.layers[0].bubble.overflowingLobes.contains(1))
        try check(try EnglishTranslationJob.batches((0..<130).map(String.init)).map(\.count) == [128,2])
        try check(try EnglishTranslationJob.batches([String(repeating: "字", count: 5000), "云"]).count == 2)
        try check((try? EnglishTranslationJob.batches([String(repeating: "字", count: 5001)])) == nil)
        for code in [200, 403, 429, 503] {
            let bad = GoogleTranslation { request in
                (Data(#"{"data":{"translations":[]}}"#.utf8),
                 HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
            let errorModel = session(modified, bad)
            await errorModel.load()
            errorModel.translate(errorModel.missing, key: "mock-secret")
            for _ in 0..<100 where errorModel.busy { try await Task.sleep(for: .milliseconds(10)) }
            try check(!errorModel.error.isEmpty && !errorModel.error.contains("mock-secret"))
            try check(errorModel.missing.count == 1 && errorModel.memory == work.memory)
        }
        let slow = GoogleTranslation { _ in
            try await Task.sleep(for: .seconds(15))
            throw URLError(.timedOut)
        }
        let stopped = session(modified, slow)
        await stopped.load()
        stopped.translate(stopped.missing, key: "mock-secret")
        stopped.cancel()
        try await wait(stopped)
        try check(try file.read() == work.memory && studio.publication.encoded() == before)
        let blocked = session(source, api)
        await blocked.load()
        blocked.memory = long
        var completed = false
        blocked.finish(apply: true) { _ in completed = true }
        for _ in 0..<200 where blocked.busy { try await Task.sleep(for: .milliseconds(10)) }
        try check(!blocked.busy && !completed && blocked.problemLine?.id == source.lines[1].id)
        try check(try blocked.error.contains("文字超出") && file.read() == long && studio.publication.encoded() == before)
        blocked.translate(blocked.automatic, key: "mock-secret")
        try await wait(blocked)
        try check(try file.read() == long, "重译其他句子不能丢失溢出时保存的手改内容")
        blocked.memory = work.memory
        blocked.finish(apply: true) { completed = $0 != nil }
        try await wait(blocked)
        try check(try completed && file.read() == work.memory)
        let english = Renderer(doc: edition.book.cover, sources: .init())
        let original = Renderer(doc: old.artwork, sources: .init())
        for format in [OutputFormat.png, .jpeg, .webp] {
            let frame = FrameDesign()
            let bytes = try frame.imageData(english, format: format, quality: 0.94)
            try check(try !bytes.isEmpty && bytes != frame.imageData(original, format: format, quality: 0.94))
        }
        print("✓ Google v2 模拟、批量去重、可见选页、手改保存、三联、按句失效、溢出、取消及中文原稿逐字节一致")
    }
}
