import SwiftUI
import Translation

@MainActor final class EnglishReviewModel: ObservableObject, Identifiable {
    let source: EnglishSource
    let store: EnglishStore
    let provider: PageResourceProvider
    let active: ResourceSet
    let design: FrameDesign
    let playheads: [UUID: RecordedFrame]
    let client: GoogleTranslation
    @Published var memory = EnglishMemory() {
        didSet {
            if overflowWarning { error = ""; overflowWarning = false }
        }
    }
    @Published var index: Int
    @Published var error = ""
    @Published var progress: String?
    @Published var loaded = false
    @Published var saving = false
    @Published var engine: EnglishEngine = .apple {
        didSet { error = "" }
    }
    @Published private(set) var localJob: EnglishTranslationJob?
    @Published private(set) var availability: LanguageAvailability.Status?
    @Published var showKey = false
    @Published var problemLine: EnglishLine?
    private var overflowWarning = false
    private var saved = EnglishMemory()
    private var operation: Task<Void, Never>?

    init(source: EnglishSource, store: EnglishStore, provider: PageResourceProvider, active: ResourceSet,
         design: FrameDesign, playheads: [UUID: RecordedFrame], page: UUID?, client: GoogleTranslation = .init()) {
        self.source = source
        self.store = store
        self.provider = provider
        self.active = active
        self.design = design
        self.playheads = playheads
        self.client = client
        index = source.book.pages.firstIndex { $0.id == page } ?? 0
    }

    var page: PublicationPage { source.book.pages[index] }
    var items: [EnglishLine] { source.items(on: page.id) }
    var missing: [EnglishLine] { source.lines.filter(memory.missing) }
    var automatic: [EnglishLine] {
        source.lines.filter { $0.needsTranslation && memory.entries[$0.id]?.manual != true }
    }
    var busy: Bool { progress != nil }

    func load() async {
        guard !loaded else { return }
        let file = store
        do {
            saved = try await Task.detached { try file.read() }.value
            memory = saved
            loaded = true
        } catch {
            self.error = "无法读取本机译文，为避免覆盖旧译文，请检查文件。\(error.localizedDescription)"
        }
    }

    func locate(_ line: EnglishLine) {
        if let id = line.page, let i = source.book.pages.firstIndex(where: { $0.id == id }) { index = i }
    }

    func checkLanguages() async {
        let status = await AppleTranslation.availability()
        if !Task.isCancelled && !busy { availability = status }
    }

    var translationHint: String {
        if engine == .google { return "点击翻译时仅向 Google 发送所选文字，可能计费。" }
        switch availability {
        case .installed: return "中英文语言包已就绪，可离线翻译。对白仅在本机处理。"
        case .supported: return "首次翻译时，macOS 会提示下载语言包。对白仅在本机处理。"
        case .unsupported: return "系统暂不支持中译英，可手填英文或切换到 Google 翻译。"
        default: return "使用 Mac 本地翻译，无需密钥。首次使用可能需要下载语言包。"
        }
    }

    func cancel() {
        operation?.cancel()
        if localJob != nil {
            // Removing the translationTask view also cancels its system session.
            localJob = nil
            progress = nil
        }
    }

    func translate(_ lines: [EnglishLine], key: String) {
        guard !busy, loaded, !lines.isEmpty else { return }
        overflowWarning = false
        error = ""
        progress = "准备翻译…"
        let job = EnglishTranslationJob(lines: lines)
        if engine == .apple {
            localJob = job
            return
        }
        operation = Task {
            defer { progress = nil; operation = nil }
            do {
                let credential: String
                if key.isEmpty {
                    let existing = try await Task.detached { try PersonalAPIKey.googleTranslation.read() }.value
                    try Task.checkCancellation()
                    guard let existing else { showKey = true; return }
                    credential = existing
                } else { credential = key }
                try await process(job) { try await client.translate($0, key: credential) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func translateLocally(_ job: EnglishTranslationJob, using apple: AppleTranslation) async {
        guard localJob?.id == job.id else { return }
        defer {
            if localJob?.id == job.id { progress = nil; localJob = nil }
        }
        do {
            let status = await apple.status()
            guard localJob?.id == job.id, !Task.isCancelled else { return }
            availability = status
            switch status {
            case .installed: break
            case .supported:
                progress = "正在准备中英文语言包…"
                try await apple.prepare()
                guard localJob?.id == job.id, !Task.isCancelled else { return }
                availability = .installed
            default:
                throw StudioError("当前 Mac 不支持本地中译英，请手填英文或切换到 Google 翻译。")
            }
            try await process(job, local: true) { try await apple.translate($0) }
        } catch {
            guard localJob?.id == job.id, !Task.isCancelled else { return }
            if error is CancellationError || (error as NSError).code == NSUserCancelledError {
                self.error = "已取消本地翻译，可随时重试。"
            } else if let problem = error as? StudioError {
                self.error = problem.message
            } else if availability == .supported {
                self.error = "语言包未准备好。请检查网络，或在系统设置的「通用 → 语言与地区」下载中英文翻译语言包后重试。"
            } else {
                self.error = "Apple 本地翻译未完成，请检查中英文语言包后重试，也可手动填写英文。"
            }
        }
    }

    private func process(_ job: EnglishTranslationJob, local: Bool = false,
                         translate: ([String]) async throws -> [String]) async throws {
        let batches = try EnglishTranslationJob.batches(job.lines.map(\.source))
        let bySource = Dictionary(grouping: job.lines, by: \.source)
        for (i, batch) in batches.enumerated() {
            try Task.checkCancellation()
            guard !local || localJob?.id == job.id else { return }
            progress = "正在翻译第 \(i + 1) / \(batches.count) 批…"
            let results = try await translate(batch)
            try Task.checkCancellation()
            guard !local || localJob?.id == job.id else { return }
            for (original, english) in zip(batch, results) {
                for line in bySource[original] ?? [] {
                    memory.accept(line, translation: english)
                    // Preserve committed human edits until the user explicitly saves.
                    if saved.entries[line.id]?.manual != true {
                        saved.accept(line, translation: english)
                    }
                }
            }
            let file = store, snapshot = saved
            try await Task.detached { try file.write(snapshot) }.value
        }
    }

    func finish(apply: Bool, completion: @escaping @MainActor (EnglishEdition?) -> Void) {
        guard !busy, loaded else { return }
        let snapshot = memory, source = source, file = store
        overflowWarning = false
        error = ""
        saving = true
        progress = "正在保存英文稿…"
        operation = Task {
            defer { saving = false; progress = nil; operation = nil }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let edition = apply ? try source.edition(snapshot) : nil
                    try file.write(snapshot)
                    return edition
                }.value
                try Task.checkCancellation()
                saved = snapshot
                if let issue = result?.overflow {
                    locate(issue)
                    problemLine = issue
                    overflowWarning = true
                    let number = issue.page.flatMap { source.numbers[$0] } ?? 1
                    error = "第 \(number) 页 · \(issue.label) 仍有文字超出。已保存英文草稿，请精简译文或调整排版后再应用。"
                    return
                }
                completion(result)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct EnglishReview: View {
    @ObservedObject var model: EnglishReviewModel
    let completion: (EnglishEdition?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var mode = 1
    @State private var image: CGImage?
    @State private var original: CGImage?
    @State private var previewError = ""
    @State private var layoutNotes = [String: String]()
    @State private var replace: [EnglishLine] = []
    @State private var focus: String?
    @State private var highlight: String?
    @State private var englishPage: PublicationPage?
    private var source: EnglishSource { model.source }

    var body: some View {
        VStack(spacing: 13) {
            HStack {
                Label("英文版校对", systemImage: "character.bubble").font(.title2.bold())
                Text("仅更改导出副本").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Picker("英文字体", selection: $model.memory.style.family) {
                        Text("沿用原字体").tag("")
                        ForEach(["Comic Neue", "Inter", "Bangers"], id: \.self) { Text($0).tag($0) }
                    }
                    Toggle("英文全部大写", isOn: $model.memory.style.uppercase)
                    Toggle("自动适配气泡大小", isOn: $model.memory.style.adaptive)
                } label: { Label("英文排版", systemImage: "textformat.size") }
                .fixedSize().disabled(model.busy)
                Picker("翻译引擎", selection: $model.engine) {
                    ForEach(EnglishEngine.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize().disabled(model.busy || !model.loaded)
                if model.engine == .google {
                    Button { model.showKey = true } label: { Label("密钥", systemImage: "key") }
                        .popover(isPresented: $model.showKey) { GoogleKeyPanel(key: $key) }
                        .disabled(model.busy)
                }
            }
            HStack(alignment: .top, spacing: 18) {
                previewPane.frame(maxWidth: .infinity)
                VStack(spacing: 10) {
                    translateBar
                    Divider()
                    lines
                    Text("仅翻译所选页的可编辑文字和题注，无法替换底图中的文字。")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 388)
            }
            Divider()
            if !model.error.isEmpty {
                Text(model.error).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if let progress = model.progress {
                    ProgressView().controlSize(.small)
                    Text(progress)
                    Spacer()
                    if !model.saving { Button("停止翻译") { model.cancel() } }
                } else {
                    let count = model.missing.count
                    Text("共 \(source.lines.count) 条").foregroundStyle(.secondary)
                    if source.lines.isEmpty {
                        Text("没有可翻译的文字").foregroundStyle(.secondary)
                    } else if let first = model.missing.first {
                        Button("还有 \(count) 条待译 →") { model.locate(first); focus = first.id }
                            .buttonStyle(.link)
                    } else {
                        Label("已全部填写", systemImage: "checkmark.circle").foregroundStyle(.green)
                    }
                    Spacer()
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    if count > 0 {
                        Button("保存草稿") { finish(false) }.disabled(!model.loaded)
                    }
                    Button("应用英文版") { finish(true) }.buttonStyle(.borderedProminent)
                        .disabled(!model.loaded || count != 0 || source.lines.isEmpty)
                }
            }
        }
        .padding(20).frame(width: 860, height: 590)
        .background(Color(nsColor: .windowBackgroundColor))
        .interactiveDismissDisabled()
        .task { await model.load(); await model.checkLanguages() }
        .background {
            if let job = model.localJob {
                Color.clear
                    .translationTask(source: AppleTranslation.source, target: AppleTranslation.target) { session in
                        await model.translateLocally(job, using: .local(session))
                    }
                    .id(job.id)
            }
        }
        .onDisappear { model.cancel() }
        .onChange(of: model.problemLine?.id) { _, id in
            guard let id else { return }
            focus = id
            highlight = id
            model.problemLine = nil
        }
        .alert("重新翻译？", isPresented: Binding(get: { !replace.isEmpty }, set: { if !$0 { replace = [] } }),
               presenting: replace) { targets in
            Button("取消", role: .cancel) {}
            Button("重新翻译") { model.translate(targets, key: key) }
        } message: { targets in
            Text(targets.count == 1 && model.memory.entries[targets[0].id]?.manual == true
                ? "将用 \(model.engine.rawValue) 的译文替换这一条手动修改。" : "将使用 \(model.engine.rawValue) 重新翻译，保留已手动修改的条目。")
        }
    }

    private func finish(_ apply: Bool) {
        model.finish(apply: apply) { result in
            completion(result)
            dismiss()
        }
    }

    private var translateBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if model.missing.isEmpty {
                    Label("中文 → 英文", systemImage: "character.bubble").font(.headline)
                } else {
                    Button {
                        model.translate(model.missing, key: key)
                    } label: {
                        Label("翻译剩余 \(model.missing.count) 条", systemImage: "globe")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
                Button("全部重译…") {
                    replace = model.automatic
                }.disabled(model.automatic.isEmpty)
            }
            Text(model.translationHint)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.disabled(model.busy || !model.loaded)
    }

    private var lines: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.items.isEmpty { Text("这页没有可编辑文字。").foregroundStyle(.secondary) }
                    ForEach(model.items) { line in
                        row(line).id(line.id)
                    }
                }.padding(4)
            }
            .onChange(of: model.index) { _, _ in
                if let first = model.items.first { proxy.scrollTo(first.id, anchor: .top) }
            }
            .onChange(of: focus) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center); focus = nil }
            }
        }.disabled(model.busy || !model.loaded)
    }

    private func row(_ line: EnglishLine) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { highlight = highlight == line.id ? nil : line.id } label: {
                    Label(line.label, systemImage: "scope").font(.caption.weight(.medium))
                }.buttonStyle(.plain).foregroundStyle(highlight == line.id ? Color.accentColor : Color.secondary)
                    .help("在预览中标出这段文字")
                if let note = layoutNotes[line.id] {
                    Text(note).font(.caption).foregroundStyle(note == "文字超出" ? Color.orange : Color.secondary)
                }
                Spacer()
                if model.memory.entries[line.id]?.manual == true {
                    Text("已手改").font(.caption).foregroundStyle(Color.accentColor)
                }
                Button("保留原文") { model.memory.edit(line, text: line.source) }
                Button(model.memory.missing(line) ? "翻译" : "重译") {
                    if !model.memory.missing(line) && model.memory.entries[line.id]?.manual == true {
                        replace = [line]
                    } else { model.translate([line], key: key) }
                }
            }.buttonStyle(.link).font(.callout)
            Text(verbatim: line.source).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            TextField("输入英文译文", text: Binding(
                get: { model.memory.text(line) }, set: { model.memory.edit(line, text: $0) }
            ), axis: .vertical)
            .lineLimit(2...8).textFieldStyle(.roundedBorder).accessibilityLabel(line.label + "英文译文")
            Divider()
        }
    }

    private struct Preview: Equatable {
        let page: UUID
        let style: EnglishTypesetting
        let translations: [String]
    }

    private var previewPane: some View {
        VStack(spacing: 10) {
            StudioTabs(title: "校对预览", options: [0, 1, 2], selection: $mode) {
                ["原文", "English", "中英对照"][$0]
            }
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if !previewError.isEmpty {
                    Text(previewError).foregroundStyle(.orange).padding()
                } else if let image, let original {
                    HStack(spacing: 6) {
                        if mode != 1 { picture(original, page: model.page) }
                        if mode != 0, let englishPage { picture(image, page: englishPage) }
                    }.padding(10)
                } else { ProgressView() }
            }.clipShape(RoundedRectangle(cornerRadius: 10))
            HStack {
                Button { model.index -= 1 } label: { Image(systemName: "chevron.left") }.disabled(model.index == 0)
                Spacer()
                Text("原第 \(source.numbers[model.page.id] ?? 1) 页 · \(model.index + 1) / \(source.book.pages.count)")
                    .monospacedDigit()
                Spacer()
                Button { model.index += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(model.index + 1 >= source.book.pages.count)
            }
            Text(model.items.contains(where: model.memory.missing) ? "待译条目暂时显示原文" :
                (model.memory.style.adaptive ? "自动适配气泡 · 按词换行 · 必要时缩字" : "固定原框 · 按词换行 · 自动缩字"))
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: Preview(page: model.page.id, style: model.memory.style,
                          translations: model.items.map(model.memory.text))) { await refresh() }
    }

    private func picture(_ image: CGImage, page: PublicationPage) -> some View {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
            .overlay {
                if let highlight, let line = model.items.first(where: { $0.id == highlight }),
                   let box = line.previewBox(page.artwork, style: model.design) {
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.accentColor, lineWidth: 2)
                            .frame(width: box.width * proxy.size.width, height: box.height * proxy.size.height)
                            .position(x: box.midX * proxy.size.width, y: box.midY * proxy.size.height)
                    }.allowsHitTesting(false)
                }
            }
    }

    private func refresh() async {
        let page = model.page, memory = model.memory, source = source, style = model.design
        if englishPage?.id != page.id {
            image = nil; original = nil; layoutNotes = [:]
            if !model.items.contains(where: { $0.id == highlight }) { highlight = nil }
        }
        do {
            try await Task.sleep(for: .milliseconds(110))
            let job = Task.detached { source.translated(page, using: memory) }
            let translated = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            try Task.checkCancellation()
            let renderer = try await model.provider.renderer(page, number: source.numbers[page.id] ?? 1,
                playhead: model.playheads[page.id], preview: true, active: model.active)
            let output = try await Task.detached(priority: .userInitiated) {
                let english = Renderer(doc: translated.artwork, sources: renderer.sources, frames: renderer.frames)
                var design = style
                design.caption = source.caption(memory)
                var notes = [String: String]()
                for line in source.items(on: page.id) {
                    guard let layer = line.layer, let element = translated.artwork.element(.layer(layer)),
                          let before = page.artwork.element(.layer(layer))?.bubble,
                          element.bubble != before else { continue }
                    let bubble = element.bubble
                    let layout = Lettering.composed(bubble, lobe: line.lobe)
                    let change = bubble.rect == before.rect ? "" : (bubble.rect.width < before.rect.width ? "收框 · " : "扩框 · ")
                    notes[line.id] = layout.overflow ? "文字超出" : change + String(format: "%.1f pt", layout.bodySize)
                }
                return try (style.render(renderer, maxEdge: 900), design.render(english, maxEdge: 900), notes)
            }.value
            try Task.checkCancellation()
            englishPage = translated
            original = output.0
            image = output.1
            layoutNotes = output.2
            previewError = ""
        } catch { if !Task.isCancelled { previewError = error.localizedDescription } }
    }
}

private struct GoogleKeyPanel: View {
    @Binding var key: String
    @State private var input = ""
    @State private var save = false
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Google 翻译", systemImage: "key").font(.headline)
            Text("使用 Google Cloud Translation Basic v2。需启用 API 和结算，翻译可能产生费用。")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            Link("查看开通步骤 ↗", destination: URL(string: "https://cloud.google.com/translate/docs/setup")!)
            SecureField("Google Cloud API Key", text: $input).textFieldStyle(.roundedBorder)
            Toggle("保存到本机钥匙串", isOn: $save)
            if !error.isEmpty { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("清除已存密钥") {
                    do { try PersonalAPIKey.googleTranslation.delete(); key = ""; input = ""; dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                Spacer()
                Button("取消") { dismiss() }
                Button(save ? "保存" : "本次使用") {
                    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
                    do {
                        if save { try PersonalAPIKey.googleTranslation.save(value) }
                        key = value
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(18).frame(width: 355)
    }
}
