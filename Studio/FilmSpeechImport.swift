import SwiftUI
import Vision

/// Never submit images to the speech provider. Render the picture without
/// the editable lettering to avoid transcribing the same bubble twice.
enum SpeechPictureText {
    static func lines(_ input: PublicationPage, number: Int, store: AssetStore) async throws -> [String] {
        var page = input
        page.artwork.layers.removeAll { $0.kind == .bubble }
        if let labels = page.artwork.meme { page.artwork.meme = labels.map { _ in "" } }
        let renderer = try await PageResourceProvider(store: store).renderer(
            page, number: number, playhead: nil, preview: true)
        try Task.checkCancellation()
        let image = try renderer.image(maxEdge: 2200)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap {
            let text = $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
    }
}

struct SpeechTextImport: View {
    let script: SpeechScript
    let store: AssetStore
    let pages: [SpeechPage]
    @Environment(\.dismiss) private var dismiss
    @State private var items = [Item]()
    @State private var progress = ""
    @State private var status = ""
    @State private var task: Task<Void, Never>?
    @State private var scanned = false

    private struct Item: Identifiable {
        let page: SpeechPage
        let cue: FilmCue
        var checked = true
        var id: UUID { cue.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("从画面提取文字").font(.title2.bold())
                Spacer()
                Button("识别图片中的文字") { recognize() }.disabled(task != nil || scanned)
            }
            Text("已列出尚未配音的文字层。图片上的印刷文字可在本机识别，勾选后按原页加入旁白。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List($items) { $item in
                HStack(spacing: 12) {
                    Toggle("", isOn: $item.checked).labelsHidden().accessibilityLabel("加入这句")
                    Text("第 \(item.page.number) 页").foregroundStyle(.secondary).frame(minWidth: 52)
                    Text(item.cue.text).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                    Text(item.cue.target == nil ? "识别" : "文字层").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 3)
            }.listStyle(.bordered).frame(height: 288)
                .overlay {
                    if items.isEmpty && progress.isEmpty {
                        ContentUnavailableView(
                            scanned ? "未发现更多文字" : "当前画面的文字层均已载入", systemImage: "text.viewfinder",
                            description: Text(scanned ? "可在编辑器中直接输入旁白。" : "试试识别直接印在图片上的文字。"))
                    }
                }
            if !progress.isEmpty {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress)
                    Button("停止识别") { task?.cancel() }
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary).lineLimit(2) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("全选") { for i in items.indices { items[i].checked = true } }
                Button("清空选择") { for i in items.indices { items[i].checked = false } }
                Spacer()
                Button("添加 \(items.filter(\.checked).count) 句") { apply() }
                    .keyboardShortcut(.defaultAction).disabled(!items.contains(where: \.checked) || task != nil)
            }
        }.frame(width: 565).padding(24)
            .onAppear { items = pages.flatMap { page in page.extra.map { Item(page: page, cue: $0) } } }
            .onDisappear { task?.cancel() }
    }

    private func recognize() {
        task = Task {
            defer {
                progress = ""
                task = nil
            }
            var failed = [String]()
            var count = 0
            for (index, page) in pages.enumerated() {
                if Task.isCancelled { return }
                if items.contains(where: { $0.page.id == page.id && $0.cue.target == nil }) { continue }
                progress = "正在本机识别第 \(page.number) 页 · \(index + 1) / \(pages.count)"
                do {
                    let lines = try await SpeechPictureText.lines(page.page, number: page.number, store: store)
                    let existing = Set(page.rows.map(\.reading) + page.extra.map(\.text))
                    for text in lines where !existing.contains(text) {
                        items.append(Item(page: page, cue: FilmCue(target: nil, text: text)))
                        count += 1
                    }
                } catch is CancellationError { return } catch { failed.append(String(page.number)) }
            }
            status = "识别到 \(count) 句，请核对文字和顺序。"
            if !failed.isEmpty { status += "第 \(failed.joined(separator: "、")) 页未能识别。" }
            scanned = true
        }
    }

    private func apply() {
        var first: SpeechLine?
        for item in items where item.checked {
            item.page.rows.removeAll { $0.original == nil && $0.blank && $0.cue.take == nil }
            let row = item.page.add(item.cue)
            if first == nil { first = row }
        }
        script.query = ""
        script.focus(first, scope: .selected)
        script.scrollTo = first?.id
        dismiss()
    }
}
