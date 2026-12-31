import Foundation
import Observation

/// Editable rows are independent of the live timeline. Typing or moving the
/// insertion point must not rebuild the movie, seek the player or create undo
/// entries. A row is always bound to a scene and a stable cue ID, never text.
@Observable final class SpeechLine: Identifiable {
    let sceneID: UUID
    let original: FilmCue?
    var suggested = false
    var cue: FilmCue
    var checked: Bool
    var reading: String
    var insertion = 0
    private var beforeSuggestion: String?

    init(_ cue: FilmCue, in sceneID: UUID, new: Bool = false, checked: Bool) {
        self.sceneID = sceneID
        self.original = new ? nil : cue
        self.cue = cue
        self.checked = checked && !cue.silent
        reading = cue.reading
    }
    var id: UUID { cue.id }
    var blank: Bool { reading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var selected: Bool { checked && !cue.silent && !blank }
    var pending: Bool { !cue.silent && (cue.take == nil || cue.needsReview || cue.take?.transcript != reading) }
    var state: String {
        if cue.silent { return "静默" }
        if cue.take != nil && pending { return "待更新" }
        if original == nil && cue.take == nil { return cue.target == nil ? "旁白" : "画面文字" }
        return cue.state
    }

    func setReading(_ value: String) {
        if value != reading {
            if !cue.silent { checked = true }
            beforeSuggestion = nil
        }
        reading = value
    }
    @discardableResult
    func suggestTag() -> Bool {
        let suggested = SpeechTags.suggest(reading)
        guard suggested != reading else { return false }
        beforeSuggestion = reading
        reading = suggested
        return true
    }
    var canUndoTag: Bool { beforeSuggestion != nil }
    func undoTag() {
        if let beforeSuggestion { setReading(beforeSuggestion) }
    }

    func result() throws -> FilmCue? {
        if let original, cue == original, reading == original.reading { return original }
        if blank {
            if original == nil { return nil }
            throw StudioError("朗读稿不能为空。若本句无需配音，请恢复原文并设为静默。")
        }
        guard reading.utf16.count <= 1_000_000 else { throw StudioError("本句过长，请拆成多句。") }
        var next = cue
        if next.target == nil && next.reading != reading {
            next.text = reading
            next.anchors = []
        }
        next.pronunciation = next.text == reading ? nil : reading
        return next
    }

    func use(_ take: FilmTake) {
        beforeSuggestion = nil
        if !take.transcript.isEmpty { reading = take.transcript }
        if let voice = take.voice { cue.voice = voice }
        cue.adopt(take)
        checked = false
    }
}

@Observable final class SpeechPage: Identifiable {
    let id: UUID
    let number: Int
    let page: PublicationPage
    var rows: [SpeechLine]
    var extra: [FilmCue]

    init(_ scene: FilmScene, page: PublicationPage, number: Int, enabled: Set<UUID>, selection: Set<UUID>?) {
        id = scene.id
        self.page = page
        self.number = number
        rows = scene.cues.filter { enabled.contains($0.id) }.map { cue in
            SpeechLine(cue, in: scene.id, checked: selection?.contains(cue.id) ?? (cue.pending || cue.stale))
        }
        let used = Set(scene.cues.compactMap(\.target))
        extra = FilmScene.targets(page.artwork, includeLabels: true).filter {
            $0.target.map { !used.contains($0) } == true
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    @discardableResult
    func add(_ cue: FilmCue) -> SpeechLine {
        let row = SpeechLine(cue, in: id, new: true, checked: true)
        rows.append(row)
        extra.removeAll { $0.id == cue.id }
        return row
    }

    func removeNew(_ line: SpeechLine) {
        guard line.original == nil else { return }
        rows.removeAll { $0.id == line.id }
        if line.cue.target != nil {
            extra.append(FilmCue(id: line.id, target: line.cue.target, text: line.cue.text))
        }
    }
}

@Observable final class SpeechScript {
    enum Scope: String, CaseIterable {
        case selected = "勾选句"
        case current = "当前句"
        case role = "同角色"
    }
    let source: FilmDraft
    let pages: [SpeechPage]
    var roles: [FilmRole]
    var pageID: UUID?
    var current: SpeechLine?
    var scope: Scope = .selected
    var query = ""
    var preset = FilmVoice(id: "", name: "", model: "")
    var forceNew = false
    var scrollTo: UUID?

    @MainActor convenience init(work: FilmWorkspace, selection: Set<UUID>?) {
        self.init(
            draft: work.draft, book: work.book, enabled: Set(work.lines.map(\.id)), selection: selection,
            start: work.cueID, scene: work.sceneID)
        if let catalog = work.account.catalog { adoptCatalog(catalog) }
    }

    init(draft: FilmDraft, book: Publication, enabled: Set<UUID>, selection: Set<UUID>?, start: UUID?, scene: UUID) {
        source = draft
        let byID = Dictionary(uniqueKeysWithValues: book.pages.map { ($0.id, $0) })
        let numbers = book.pageNumbers
        roles = draft.roles
        pages = draft.scenes.compactMap { shot in
            guard let page = byID[shot.page] else { return nil }
            return SpeechPage(
                shot, page: page, number: numbers[shot.page] ?? 0, enabled: enabled, selection: selection)
        }
        // Caption-only pages and images without editable text should still open
        // directly into an editable script. Untouched suggestions stay transient.
        for page in pages where page.rows.isEmpty {
            if !page.extra.isEmpty && book.film == nil && selection == nil {
                for cue in page.extra { page.add(cue).suggested = true }
            } else if page.extra.isEmpty {
                page.add(FilmCue(target: nil, text: ""))
            }
        }
        let rows = pages.flatMap(\.rows)
        let initial =
            rows.first { $0.id == start && $0.checked }
            ?? rows.first { $0.checked && !$0.blank } ?? rows.first { $0.id == start }
            ?? rows.first { $0.sceneID == scene } ?? rows.first
        current = initial
        if selected.isEmpty || selection?.count == 1 { scope = .current }
        if let row = current, let value = voice(row) { preset = value }
    }

    var visiblePages: [SpeechPage] { pages.filter { pageID == nil || $0.id == pageID } }
    var focusedPage: SpeechPage? { pages.first { $0.id == (current?.sceneID ?? pageID) } ?? visiblePages.first }
    var visible: [SpeechLine] { visiblePages.flatMap { $0.rows.filter(matches) } }
    var selected: [SpeechLine] { visible.filter(\.selected) }
    var role: FilmRole? { roles.first { $0.id == current?.cue.role } }
    var targets: [SpeechLine] {
        switch scope {
        case .selected: selected
        case .current: current.map { [$0] } ?? []
        case .role:
            if let role { pages.flatMap(\.rows).filter { $0.cue.role == role.id && $0.cue.voice == nil } } else { [] }
        }
    }

    func voice(_ row: SpeechLine) -> FilmVoice? {
        row.cue.voice ?? roles.first { $0.id == row.cue.role }?.voice
    }
    func matches(_ row: SpeechLine) -> Bool {
        query.isEmpty || row.reading.localizedCaseInsensitiveContains(query)
            || row.cue.text.localizedCaseInsensitiveContains(query)
            || voice(row)?.name.localizedCaseInsensitiveContains(query) == true
            || roles.first { $0.id == row.cue.role }?.name.localizedCaseInsensitiveContains(query) == true
    }

    func focus(_ line: SpeechLine?, scope: Scope = .current) {
        current = line
        self.scope = scope == .selected && selected.isEmpty ? .current : scope
        if let line, let value = voice(line) {
            preset = value
        } else {
            preset.id = ""
            preset.name = ""
        }
    }
    func show(_ page: SpeechPage?) {
        pageID = page?.id
        query = ""
        let row = selected.first ?? visible.first
        focus(row, scope: selected.isEmpty ? .current : .selected)
        scrollTo = row?.id
    }

    func addSpeaker(on page: SpeechPage) {
        query = ""
        let line = page.add(FilmCue(target: nil, text: ""))
        focus(line)
        scrollTo = line.id
    }

    func adoptCatalog(_ catalog: SpeechCatalog) {
        if !catalog.models.contains(where: { $0.id == preset.model }), let first = catalog.preferred {
            preset.use(first)
        }
        if !catalog.voices.contains(where: { $0.id == preset.id }) {
            preset.id = ""
            preset.name = ""
        }
    }

    func choose(_ voice: SpeechVoice, model: SpeechModel, for rows: [SpeechLine]? = nil) {
        var value = preset
        value.id = voice.id
        value.name = voice.name
        value.use(model)
        setVoice(value, for: rows)
        if rows == nil && scope == .current, let current, !current.cue.silent { current.checked = true }
    }

    func setVoice(_ value: FilmVoice, for rows: [SpeechLine]? = nil) {
        preset = value
        guard value.valid else { return }
        if rows == nil && scope == .role, let index = roles.firstIndex(where: { $0.id == current?.cue.role }) {
            roles[index].voice = value
            current?.cue.voice = nil
        } else {
            for row in rows ?? targets { row.cue.voice = value }
        }
    }

    /// Adjust a shared parameter without replacing different speakers with
    /// the first voice in a selection.
    func adjust(_ change: (inout FilmVoice) -> Void) {
        change(&preset)
        if scope == .role {
            if var value = role?.voice {
                change(&value)
                setVoice(value)
            }
            return
        }
        for row in targets {
            guard var value = voice(row) else { continue }
            change(&value)
            row.cue.voice = value
        }
    }

    func assign(_ role: FilmRole?, to row: SpeechLine) {
        row.cue.role = role?.id
        row.cue.voice = nil
        focus(row, scope: role == nil ? .current : .role)
    }

    /// Merge by scene and cue identity so hidden or unbound targets never
    /// disappear. Opening and closing this sheet alone cannot create a v4 draft.
    func result(including ids: Set<UUID> = []) throws -> FilmDraft {
        var next = source
        next.roles = roles
        let pageMap = Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0) })
        for i in next.scenes.indices {
            guard let page = pageMap[next.scenes[i].id] else { continue }
            let positions = Dictionary(uniqueKeysWithValues: next.scenes[i].cues.enumerated().map { ($1.id, $0) })
            for row in page.rows {
                if row.suggested, row.cue.voice == nil, row.cue.role == nil,
                    row.cue.take == nil, row.reading == row.cue.text, !ids.contains(row.id)
                {
                    continue
                }
                guard let cue = try row.result() else { continue }
                if let index = positions[row.id] {
                    next.scenes[i].cues[index] = cue
                } else {
                    next.scenes[i].cues.append(cue)
                }
            }
        }
        try next.validate()
        return next
    }

    @MainActor func commit(_ next: FilmDraft, to work: FilmWorkspace) throws {
        work.sync()
        guard work.draft == source else { throw StudioError("视频草稿已变动，请重新打开文本转语音。") }
        if next != source {
            work.edit("编辑配音稿") { $0 = next }
            guard work.draft == next else { throw StudioError("暂时无法保存配音稿，请稍后重试。") }
        }
    }
}
