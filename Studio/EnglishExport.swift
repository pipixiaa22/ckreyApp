import Foundation
import CryptoKit

private func translationDigest(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// Layer IDs survive v1 saves, but the page wrapper of a single-page v1
/// project is reconstructed when opening the project.
struct EnglishLine: Identifiable, Sendable {
    let id: String
    let page: UUID?
    let layer: UUID?
    let lobe: Int
    let label: String
    let source: String
    let needsTranslation: Bool

    init(page: UUID?, layer: UUID?, lobe: Int, label: String, source: String, single: Bool) {
        self.page = page
        self.layer = layer
        self.lobe = lobe
        self.label = label
        self.source = source
        let pageKey = page.map { single ? "single" : $0.uuidString } ?? "caption"
        id = translationDigest("zh-en-v1/\(pageKey)/\(layer?.uuidString ?? "fixed")/\(lobe)/\(source)")
        needsTranslation = source.range(of: #"\p{Han}"#, options: .regularExpression) != nil
    }
}

extension EnglishLine {
    func previewBox(_ art: Artwork, style: FrameDesign) -> CGRect? {
        let geometry = style.geometry(art.rect.size)
        let rect: CGRect
        if page == nil {
            rect = geometry.caption
        } else {
            let box: CGRect
            if let layer, let element = art.element(.layer(layer)), element.bubble.textBoxes.indices.contains(lobe) {
                box = element.bubble.textBoxes[lobe].applying(element.pose.transform)
            } else if layer == nil, art.memeRects.indices.contains(lobe) {
                box = art.memeRects[lobe]
            } else { return nil }
            let scale = geometry.content.width / art.rect.width
            rect = CGRect(x: geometry.content.minX + (box.minX - art.rect.minX) * scale,
                          y: geometry.content.minY + (box.minY - art.rect.minY) * scale,
                          width: box.width * scale, height: box.height * scale)
        }
        return rect.applying(CGAffineTransform(scaleX: 1 / geometry.size.width, y: 1 / geometry.size.height))
    }
}

struct EnglishTypesetting: Codable, Equatable, Sendable {
    var family = "Comic Neue"
    var uppercase = false
    // The former "expand on overflow" flag was off by default and only
    // applied after shrinking. Existing drafts start with the new fitting mode.
    private var fixedBoxes: Bool?
    var adaptive: Bool {
        get { fixedBoxes != true }
        set { fixedBoxes = !newValue }
    }
}

struct EnglishMemory: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let value: String
        let manual: Bool
    }
    var entries = [String: Entry]()
    var style = EnglishTypesetting()

    func text(_ line: EnglishLine) -> String {
        entries[line.id]?.value ?? (line.needsTranslation ? "" : line.source)
    }
    func missing(_ line: EnglishLine) -> Bool {
        text(line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    mutating func edit(_ line: EnglishLine, text: String) {
        entries[line.id] = Entry(value: text, manual: true)
    }
    mutating func accept(_ line: EnglishLine, translation: String) {
        entries[line.id] = Entry(value: translation, manual: false)
    }
}

/// Independent of the library database, project history and portable .sbe files.
struct EnglishStore: Sendable {
    let file: URL
    init(project: String, library: URL, base: URL = .applicationSupportDirectory) {
        let key = translationDigest(library.standardizedFileURL.path + "/" + project)
        file = base.appendingPathComponent("MangaStudio/Translations/en-v1", isDirectory: true)
            .appendingPathComponent(key + ".json")
    }

    func read() throws -> EnglishMemory {
        if !FileManager.default.fileExists(atPath: file.path) { return EnglishMemory() }
        return try JSONDecoder().decode(EnglishMemory.self, from: Data(contentsOf: file))
    }

    func write(_ value: EnglishMemory) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

struct EnglishScope: Equatable, Sendable {
    let revision: UInt64
    let ids: [UUID]
    let caption: String
}

struct EnglishEdition: Sendable {
    let scope: EnglishScope
    let book: Publication
    let caption: String
    let overflow: EnglishLine?

    func output(_ design: FrameDesign) -> FrameDesign {
        var result = design
        result.caption = caption
        return result
    }
}

/// The snapshot is intentionally detached from Studio. It has no writable
/// reference to a project, canvas, undo manager, original assets or video draft.
struct EnglishSource: Sendable {
    let scope: EnglishScope
    let book: Publication
    let lines: [EnglishLine]
    let numbers: [UUID: Int]
    let byPage: [UUID: [EnglishLine]]

    init(book: Publication, selected: Publication, revision: UInt64, caption: String) {
        self.book = selected
        scope = EnglishScope(revision: revision, ids: selected.pages.map(\.id), caption: caption)
        numbers = book.pageNumbers
        let index = DialogueIndex()
        index.rebuild(selected, revision: revision)
        var items = [EnglishLine]()
        let transparent = Set(selected.pages.flatMap { page in
            page.artwork.layers.filter { $0.pose.opacity == 0 }.map { [page.id, $0.id] }
        })
        for hit in index.search("") {
            let entry = hit.entry
            guard !entry.hidden, !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if let layer = entry.id.layer, transparent.contains([entry.id.page, layer]) { continue }
            items.append(EnglishLine(page: entry.id.page, layer: entry.id.layer, lobe: entry.id.lobe,
                                     label: entry.label, source: entry.text, single: !book.multi))
        }
        if !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(EnglishLine(page: nil, layer: nil, lobe: 0, label: "所有页 · 导出题注", source: caption, single: true))
        }
        lines = items
        byPage = Dictionary(grouping: items.filter { $0.page != nil }) { $0.page! }
    }

    func items(on page: UUID) -> [EnglishLine] {
        var items = byPage[page] ?? []
        if let last = lines.last, last.page == nil { items.append(last) }
        return items
    }

    func caption(_ memory: EnglishMemory) -> String {
        guard let line = lines.last, line.page == nil, !memory.missing(line) else { return scope.caption }
        return memory.text(line)
    }

    func translated(_ original: PublicationPage, using memory: EnglishMemory) -> PublicationPage {
        var page = original
        let lines = byPage[page.id] ?? []
        let groups = Dictionary(grouping: lines, by: \.layer)
        for line in groups[nil] ?? [] where !memory.missing(line) {
            page.artwork.meme?[line.lobe] = memory.text(line)
        }
        for i in page.artwork.layers.indices {
            var item = page.artwork.layers[i]
            guard let parts = groups[item.id], case .bubble(var bubble) = item.content else { continue }
            let originalBubble = bubble
            var changed = false
            for line in parts where !memory.missing(line) {
                let english = memory.text(line)
                guard line.source != english else { continue }
                // Source UTF-16 style offsets cannot be applied to another language.
                bubble.runs.removeAll { $0.lobe == line.lobe }
                bubble.storeText(english, lobe: line.lobe)
                changed = true
            }
            guard changed else { continue }
            var layout = LayoutOptions(size: bubble.font_pt)
            layout.direction = .horizontal
            if let lower = originalBubble.layoutOptions?.minimumSize {
                layout.minimumSize = min(CGFloat(bubble.font_pt), lower)
            }
            layout.growFirst = false
            bubble.layoutOptions = layout
            bubble.fit_mode = false
            bubble.letter_spacing = 0
            bubble.line_spacing = 0
            bubble.capitalization = memory.style.uppercase ? 1 : 0
            if !memory.style.family.isEmpty { bubble.setFont(memory.style.family) }
            item.bubble = bubble
            if memory.style.adaptive {
                item = EnglishBalloonFit.adjusted(item, original: originalBubble, in: page.artwork)
            }
            page.artwork.layers[i] = item
        }
        return page
    }

    func edition(_ memory: EnglishMemory) throws -> EnglishEdition {
        guard !lines.isEmpty else { throw StudioError("所选页面没有可编辑文字。") }
        guard !lines.contains(where: memory.missing) else { throw StudioError("还有待翻译的文字，请补全译文或明确保留原文。") }
        var overflow: EnglishLine?
        let pages = try book.pages.map { page in
            try Task.checkCancellation()
            let result = translated(page, using: memory)
            if overflow == nil {
                overflow = (byPage[page.id] ?? []).first { line in
                    guard let id = line.layer, let layer = result.artwork.element(.layer(id)),
                          layer.bubble != page.artwork.element(.layer(id))?.bubble else { return false }
                    return Lettering.composed(layer.bubble, lobe: line.lobe).overflow
                }
            }
            return result
        }
        return EnglishEdition(scope: scope, book: Publication(pages: pages), caption: caption(memory), overflow: overflow)
    }
}
