import AppKit
import UniformTypeIdentifiers

struct DialogueEntry: Equatable, Identifiable {
    struct ID: Hashable {
        let page: UUID
        let layer: UUID?  // nil is reserved for the two fixed meme captions
        let lobe: Int
    }
    let id: ID
    let pageTitle: String
    let pageNumber: Int
    let layerNumber: Int?
    let kind: String
    let text: String
    let locked: Bool
    let hidden: Bool
    var label: String {
        let name = layerNumber.map { "图层 \($0) · " } ?? ""
        return name + kind
    }
}

struct DialogueMatch: Identifiable, Equatable {
    struct ID: Hashable {
        let entry: DialogueEntry.ID
        let range: NSRange
    }
    var id: ID { ID(entry: entry.id, range: range) }
    let entry: DialogueEntry
    let range: NSRange
    let revision: UInt64
    var excerpt: String {
        guard range.length > 0, let slice = Range(range, in: entry.text) else { return entry.text }
        let before = entry.text[..<slice.lowerBound]
        let after = entry.text[slice.upperBound...]
        let prefix = before.suffix(10), suffix = after.prefix(15)
        return (prefix.startIndex != before.startIndex ? "…" : "") + String(prefix) + "「" + String(entry.text[slice])
            + "」" + String(suffix) + (suffix.endIndex != after.endIndex ? "…" : "")
    }
}

/// Text-only cache. Reuse matches for entries untouched by a page edit.
/// Re-ordering moves stable keys, never assuming a layer ID is unique in a book.
final class DialogueIndex {
    private struct CachedPage {
        let number: Int
        let input: Artwork
        let entries: [DialogueEntry]
    }
    private var cache = [UUID: CachedPage]()
    private var revision: UInt64?
    private var entries = [DialogueEntry]()
    private var query: String?
    private var hits = [DialogueMatch]()
    private var ranges = [DialogueEntry.ID: (String, [NSRange])]()

    func rebuild(_ book: Publication, revision: UInt64) {
        guard self.revision != revision else { return }
        var next = [DialogueEntry]()
        let liveIDs = Set(book.pages.map(\.id))
        cache = cache.filter { liveIDs.contains($0.key) }
        for (i, page) in book.pages.enumerated() {
            // Artwork values share copy-on-write metadata. This cache never
            // holds SourceImage, a player, or a decoded page preview.
            if let cached = cache[page.id], cached.number == i + 1, cached.input == page.artwork {
                next.append(contentsOf: cached.entries)
                continue
            }
            let first = next.count
            let art = page.artwork, locks = art.lockedIDs
            for (number, item) in art.layers.reversed().enumerated() {
                guard case .bubble(let b) = item.content else { continue }
                for lobe in 0..<max(1, b.lobeCount) {
                    let type = b.label + (b.lobeCount > 0 ? " · 第 \(lobe + 1) 联" : "")
                    next.append(
                        DialogueEntry(
                            id: .init(page: page.id, layer: item.id, lobe: lobe),
                            pageTitle: page.title, pageNumber: i + 1, layerNumber: number + 1, kind: type,
                            text: b.string(lobe), locked: locks.contains(item.id), hidden: !item.pose.visible))
                }
            }
            for (index, text) in (art.meme ?? []).enumerated() {
                next.append(
                    DialogueEntry(
                        id: .init(page: page.id, layer: nil, lobe: index), pageTitle: page.title,
                        pageNumber: i + 1, layerNumber: nil, kind: index == 0 ? "表情包上栏" : "表情包下栏",
                        text: text, locked: false, hidden: false))
            }
            cache[page.id] = CachedPage(number: i + 1, input: art, entries: Array(next[first...]))
        }
        let ids = Set(next.map(\.id))
        ranges = ranges.filter { ids.contains($0.key) }
        entries = next
        hits = []
        self.revision = revision
    }

    func search(_ value: String) -> [DialogueMatch] {
        if query == value, !hits.isEmpty { return hits }
        if value != query { query = value; ranges.removeAll() }
        hits = []
        for entry in entries {
            let matches: [NSRange]
            if let saved = ranges[entry.id], saved.0.utf16.elementsEqual(entry.text.utf16) {
                matches = saved.1
            } else {
                matches = Self.occurrences(value, in: entry.text)
                ranges[entry.id] = (entry.text, matches)
            }
            for range in matches { hits.append(DialogueMatch(entry: entry, range: range, revision: revision ?? 0)) }
        }
        return hits
    }
    private static func occurrences(_ query: String, in text: String) -> [NSRange] {
        guard !query.isEmpty else { return [NSRange(location: 0, length: 0)] }
        let haystack = text as NSString
        var list = [NSRange](), position = 0
        while position < haystack.length {
            let next = haystack.range(
                of: query, options: .caseInsensitive,
                range: NSRange(location: position, length: haystack.length - position))
            guard next.location != NSNotFound, next.length > 0 else { break }
            let full = haystack.rangeOfComposedCharacterSequences(for: next)
            list.append(full)
            position = NSMaxRange(full)
        }
        return list
    }
    func plainText(includeHidden: Bool = false) -> String {
        var page: UUID?
        var lines = [String]()
        for entry in entries where includeHidden || !entry.hidden {
            if entry.id.page != page {
                if page != nil { lines.append("") }
                lines.append("【第 \(entry.pageNumber) 页 · \(entry.pageTitle)】")
                page = entry.id.page
            }
            lines.append("〔\(entry.label)〕")
            lines.append(entry.text)
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }
}

struct DialogueDraft {
    let match: DialogueMatch
    var value: Balloon
    let lobe: Int
    init(_ match: DialogueMatch, bubble: Balloon?) {
        self.match = match
        var b = bubble ?? Balloon()
        if bubble == nil { b.setText(match.entry.text) }
        value = b
        lobe = bubble == nil ? 0 : match.entry.id.lobe
    }
    var text: String { value.string(lobe) }
    mutating func edit(_ mutation: TextMutation) { mutation.apply(to: &value, lobe: lobe) }
    mutating func replace(_ text: String) {
        guard match.range.length > 0, self.text == match.entry.text else { return }
        value.replaceText(match.range, with: text, lobe: lobe)
    }
}

struct DialogueLine: Identifiable {
    let id = UUID()
    let number: Int
    let text: String
    static func read(_ file: URL) throws -> [DialogueLine] {
        let input = try String(contentsOf: file, encoding: .utf8)
        return input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().compactMap {
            i, line in
            guard !line.isEmpty else { return nil }
            return DialogueLine(number: i + 1, text: String(line))
        }
    }
}

extension Studio {
    func findDialogue() {
        if !editing { quickSearch.toggle(); return }
        if let editor = canvas?.window?.firstResponder as? NSTextView, !editor.isFieldEditor {
            let item = NSMenuItem()
            item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
            editor.performFindPanelAction(item)
            return
        }
        showInspector = true
        showDialogue = true
        dialogueFocus.toggle()
    }
    func dialogueResults(_ query: String) -> [DialogueMatch] {
        dialogueIndex.rebuild(publication, revision: revision)
        return dialogueIndex.search(query)
    }

    @discardableResult
    func locate(_ match: DialogueMatch) -> Bool {
        canvas?.focus()
        canvas?.finishText()
        let key = match.entry.id
        guard revision == match.revision, let i = publication.pages.firstIndex(where: { $0.id == key.page }) else {
            status = "对白列表已更新，请重新选择。"
            return false
        }
        goToPage(i)
        guard currentPage.id == key.page else { return false }
        if let id = key.layer {
            guard let item = doc.element(.layer(id)), item.kind == .bubble,
                item.bubble.textBoxes.indices.contains(key.lobe),
                item.bubble.string(key.lobe).utf16.elementsEqual(match.entry.text.utf16)
            else { return false }
            if let group = doc.group(containing: id) { editingGroup = group.locked ? nil : group.id }
            select(.layer(id), openTab: false)
            if let target = textTarget(key.lobe) { setTextSelection(target, range: match.range) }
            if item.pose.visible {
                canvas?.reveal(item.bubble.textBoxes[key.lobe].applying(item.pose.transform))
            } else {
                inspector = .layers
                status = "已定位隐藏图层，未改变可见性。"
            }
        } else {
            guard doc.meme?.indices.contains(key.lobe) == true, doc.meme?[key.lobe] == match.entry.text else {
                return false
            }
            select(.meme(key.lobe), openTab: false)
            if doc.memeRects.indices.contains(key.lobe) { canvas?.reveal(doc.memeRects[key.lobe]) }
        }
        return true
    }
    @discardableResult
    func submitDialogue(_ draft: DialogueDraft) -> Bool {
        let key = draft.match.entry.id
        guard !draft.match.entry.locked, currentPage.id == key.page, draft.match.revision == revision,
            draft.text != draft.match.entry.text
        else { return false }
        let previous = revision
        if let id = key.layer {
            guard primaryID == id, canEditOne, let current, current.kind == .bubble,
                current.bubble.string(key.lobe).utf16.elementsEqual(draft.match.entry.text.utf16)
            else { return false }
            editBubble("校改对白") { b in
                b.storeText(draft.text, lobe: key.lobe)
                b.runs = draft.value.runs
            }
        } else {
            guard selection == .meme(key.lobe), doc.meme?.indices.contains(key.lobe) == true else { return false }
            change("校改表情包文字") { $0.meme?[key.lobe] = draft.text }
        }
        textSelection = nil
        return previous != revision
    }

    @discardableResult
    func insertDialogue(_ text: String, new: Bool) -> Bool {
        let previous = revision
        if new {
            var bubble = Balloon.make(style: "oval", canvas: doc.rect)
            bubble.setText(text)
            let element = Element(.bubble(bubble), at: doc.rect.center).expandedText(in: doc.rect)
            add(element, name: "插入对白气泡", openTab: false)
        } else {
            guard current?.kind == .bubble, canEditOne else { return false }
            let lobe = selectedLobe
            guard let current else { return false }
            let length = current.bubble.string(lobe).utf16.count
            let marked = textSelection.flatMap { $0.target == textTarget(lobe) ? $0.range : nil }
            let range = marked ?? NSRange(location: length, length: 0)
            editBubble("插入对白") { b in
                if b.string(lobe) == "输入文字…" {
                    b.setText(text, lobe: lobe)
                } else {
                    b.replaceText(range, with: text, lobe: lobe)
                }
            }
            textSelection = nil
        }
        return previous != revision
    }

    func exportDialogues(includeHidden: Bool) {
        canvas?.focus()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = BatchExport.safeName(project?.name ?? "漫画") + "-对白.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        dialogueIndex.rebuild(publication, revision: revision)
        do {
            try dialogueIndex.plainText(includeHidden: includeHidden).write(to: url, atomically: true, encoding: .utf8)
            status = "对白已导出"
        } catch { report(error) }
    }
    func importDialogues() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.message = "选择 UTF-8 文本，逐条插入当前页。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run("正在读取对白…", work: { try DialogueLine.read(url) }) { lines in
            self.pendingLines = lines
            if lines.isEmpty { self.status = "没有可插入的文字行。" }
        }
    }
}

extension StudioCanvas {
    func reveal(_ rect: CGRect) {
        let visible = bounds.padded(-16)
        guard !visible.contains(screen(rect)) else { return }
        if screen(rect).width > visible.width || screen(rect).height > visible.height {
            setZoom(min(scale, rect.size.fit(visible.size)))
        }
        shift = shift + (bounds.center - screen(rect.center))
        fitting = false
        needsDisplay = true
    }
}
