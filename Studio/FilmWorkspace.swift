import AppKit
import Observation

enum FilmPanel: String, Identifiable {
    case pages, roles, speech, generate, assign, sync, music, effects, scene, export, split, overview, record
    var id: Self { self }
}
enum FilmImport {
    case cue(UUID?)
    case role(UUID)
    case music
    case effect
    case append(UUID, Int)
    case replace(UUID, Int)
    case split([UUID])
}

/// The transient editor (selection, playback and network tasks) never enters
/// the document. Only explicit edits install a draft in the project history.
@MainActor @Observable final class FilmWorkspace {
    @ObservationIgnored weak var studio: Studio?
    let store: AssetStore
    let projectID: String?
    let player = FilmPlayback()
    let delivery = FilmDelivery()
    private(set) var draft: FilmDraft
    private let initial: FilmDraft
    private(set) var revision: UInt64
    var plan: FilmPlan?
    var sceneID: UUID
    var cueID: UUID?
    var checked = Set<UUID>()
    var panel: FilmPanel?
    var showTimeline = false
    var effectID: UUID?
    var localVoiceMode: LocalVoiceMode = .microphone
    var localVoiceBusy = false
    var systemVoiceID: String?
    #if DEBUG
        @ObservationIgnored var testInput: (any VoiceInput)?
        @ObservationIgnored var testAlignment: (any SpeechAlignmentProvider)?
    #endif
    var showEffects = true
    var ordering: [UUID]?
    var assigningRole: UUID?
    var message = ""
    var problem: String?
    var loading = false
    var voiceTaskLabel: String?
    var failures: [UUID: String] = [:]
    let account: SpeechAccount
    var voices: [SpeechVoice] { account.voices }
    var models: [SpeechModel] { account.models }
    var service: ElevenSpeech? { account.client }
    var speechSelection: Set<UUID>?
    var speechBatch: FilmSpeechBatch?
    var jobs: [FilmSpeechJob] { speechBatch?.items.map(\.job) ?? [] }
    var pendingSources = [FilmSource]()
    var mappingIDs = [UUID]()
    var splitSource: FilmSource?
    var splitIDs = [UUID]()
    var modeHint = true
    var overviewFilter = 0
    func overview(_ filter: Int = 0) {
        overviewFilter = filter
        panel = .overview
    }
    var waveforms: [AssetRef: [Float]] = [:]
    @ObservationIgnored private var building: Task<Void, Never>?
    @ObservationIgnored var loadingAudio: Task<Void, Never>?
    @ObservationIgnored var queue: Task<Void, Never>?
    @ObservationIgnored private var pendingWaves = Set<AssetRef>()
    @ObservationIgnored private var waveWorker: Task<Void, Never>?
    private(set) var active = true
    @ObservationIgnored private var token = UUID()
    private var savedPosition: (scene: UUID, local: Int)?
    private(set) var lines: [FilmCue] = []
    private var enabled = Set<UUID>()
    var running: Bool { loading || localVoiceBusy || voiceTaskLabel != nil || delivery.running }

    init(studio: Studio, draft: FilmDraft) {
        self.studio = studio
        account = studio.speechAccount
        store = studio.library.assets
        projectID = studio.project?.id
        initial = draft
        self.draft = draft
        revision = studio.revision
        sceneID = draft.scenes[0].id
        cueID = draft.scenes[0].cues.first?.id
        modeHint = studio.publication.film == nil
        player.onAdvance = { [weak self] index in
            guard let self, let plan = self.plan, plan.shots.indices.contains(index) else { return }
            let id = plan.shots[index].scene.id
            if self.sceneID != id {
                self.sceneID = id
                self.cueID = self.scene.cues.first?.id
            }
        }
        indexLines()
    }

    var book: Publication { studio?.publication ?? Publication() }
    var scene: FilmScene { draft.scenes.first { $0.id == sceneID } ?? draft.scenes[0] }
    var page: PublicationPage? { book.pages.first { $0.id == scene.page } }
    var shot: FilmPlan.Shot? { plan?.shots.first { $0.scene.id == sceneID } }
    var cue: FilmCue? { scene.cues.first { $0.id == cueID } }
    var line: FilmPlan.Line? { shot?.lines.first { $0.cue.id == cueID } }
    var availableCues: [FilmCue] {
        guard let art = page?.artwork else { return [] }
        let used = Set(scene.cues.compactMap(\.target))
        return FilmScene.targets(art, includeLabels: true).filter { !used.contains($0.target!) }
    }
    private func indexLines() {
        let pages = Dictionary(uniqueKeysWithValues: book.pages.map { ($0.id, $0.artwork) })
        lines = draft.scenes.flatMap { scene -> [FilmCue] in
            guard let art = pages[scene.page] else { return [] }
            return scene.cues.filter { cue in
                guard let target = cue.target else { return true }
                guard let item = target.lookup(art) else { return false }
                return !item.hidden && item.text == cue.text && !cue.text.isEmpty
            }
        }
        enabled = Set(lines.map(\.id))
    }
    func playable(_ cue: FilmCue) -> Bool { enabled.contains(cue.id) }
    func resume() {
        active = true
        sync(force: true)
    }
    func close() {
        active = false
        if let shot { savedPosition = (shot.scene.id, max(0, player.head - shot.start)) }
        building?.cancel()
        player.reset()
        plan = nil
        ordering = nil
        assigningRole = nil
        panel = nil
    }
    func shutdown() {
        close()
        queue?.cancel()
        loadingAudio?.cancel()
        waveWorker?.cancel()
        delivery.cancel()
    }
    func sync(force: Bool = false) {
        guard let studio, studio.project?.id == projectID, force || studio.revision != revision else { return }
        var value = studio.publication.film ?? initial
        value.reconcile(with: studio.publication)
        revision = studio.revision
        draft = value
        indexLines()
        if !value.scenes.contains(where: { $0.id == sceneID }) { sceneID = value.scenes[0].id }
        if cue == nil { cueID = scene.cues.first?.id }
        checked.formIntersection(enabled)
        refresh()
    }
    private func refresh() {
        guard active else { return }
        building?.cancel()
        player.reset(keepingPreview: true)
        token = UUID()
        let request = token
        let source = book
        let value = draft
        let current = sceneID
        let local =
            shot.map { max(0, player.head - $0.start) }
            ?? (savedPosition?.scene == current ? savedPosition?.local ?? 0 : 0)
        savedPosition = (current, local)
        let destination = cueID
        let stick = line.map { abs(player.head - $0.start) <= FilmClock.frame } ?? false
        plan = nil
        building = Task { [weak self, store] in
            let task = Task.detached(priority: .userInitiated) {
                try FilmPlan(book: source, draft: value, store: store, edge: 1280)
            }
            do {
                let plan = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                guard !Task.isCancelled, let self, request == self.token else { return }
                self.plan = plan
                let shot = plan.shots.first { $0.scene.id == self.sceneID } ?? plan.shots[0]
                let seek = stick || self.cueID != destination
                let time = seek ? shot.lines.first { $0.cue.id == self.cueID }?.start : nil
                let offset = self.sceneID == current ? local : 0
                self.player.load(plan, store: store, at: time ?? min(shot.next - 1, shot.start + offset))
                self.requestWaves()
            } catch is CancellationError {} catch {
                guard let self, self.token == request else { return }
                self.problem = error.localizedDescription
            }
        }
    }

    func edit(_ name: String, _ operation: (inout FilmDraft) throws -> Void) {
        guard let studio, studio.project?.id == projectID else { return }
        var next = draft
        do { try operation(&next) } catch {
            problem = error.localizedDescription
            return
        }
        // If a user removes an anchor, retain its audio at the previous
        // movie time. Undo restores the binding and cue together.
        if var effects = next.effects {
            let retained = Set(next.cues.map(\.id))
            let starts = Dictionary(uniqueKeysWithValues: (plan?.shots.flatMap(\.lines) ?? []).map { ($0.cue.id, $0.start) })
            for i in effects.indices {
                guard let cue = effects[i].cue, !retained.contains(cue) else { continue }
                effects[i].cue = nil
                effects[i].offset = ((starts[cue] ?? 0) + effects[i].offset).bounded(0, FilmClock.limit)
                message = "已保留被移除对白的音效，改用全片时间。"
            }
            next.effects = effects.isEmpty ? nil : effects
        }
        if studio.applyProjectChange(.film(next), name: name) { sync() }
    }
    func editScene(_ name: String, _ operation: (inout FilmScene) -> Void) {
        let id = sceneID
        edit(name) { if let index = $0.scenes.firstIndex(where: { $0.id == id }) { operation(&$0.scenes[index]) } }
    }
    func editCue(_ id: UUID, _ name: String, _ operation: (inout FilmCue) -> Void) {
        edit(name) { $0.edit(id, change: operation) }
    }
    func save() {
        edit("保存视频草稿") { _ in }
        Task { if await studio?.save() == true { message = "视频草稿已保存" } }
    }
    func selectScene(_ id: UUID) {
        guard draft.scenes.contains(where: { $0.id == id }) else { return }
        ordering = nil
        sceneID = id
        cueID = scene.cues.first?.id
        if let shot { player.seek(shot.start) }
    }
    func selectCue(_ id: UUID, seek: Bool = true) {
        guard let at = draft.location(id) else { return }
        let target = draft.scenes[at.scene].id
        if target != sceneID { selectScene(target) }
        cueID = id
        if seek, let line { player.seek(line.start) }
    }
    func playPage() {
        guard let shot else { return }
        player.play(shot.start..<shot.next)
    }
    func playLine(_ id: UUID) {
        selectCue(id, seek: false)
        if let line { player.play(line.box..<line.end) }
    }
    func auditionAfterReload(_ take: FilmTake) async {
        await building?.value
        if active && !Task.isCancelled { player.audition(take, store: store) }
    }

    func choosePages(_ ids: [UUID]) {
        do {
            let pages = try book.pagesForExport(ids: ids)
            let byPage = Dictionary(uniqueKeysWithValues: draft.scenes.map { ($0.page, $0) })
            let selected = pages.map { byPage[$0.id] ?? FilmScene($0) }
            let removed = draft.scenes.filter { !ids.contains($0.page) }
            if removed.contains(where: { $0.cues.contains { !$0.takes.isEmpty } }),
                studio?.confirm("从视频移除镜头？", "已选配音会从视频草稿移除，可撤销。漫画页面会保留。", action: "移除") != true
            {
                return
            }
            var next = draft
            next.scenes = selected
            guard approveOrder(&next) else { return }
            edit("调整视频选页") { $0 = next }
        } catch { problem = error.localizedDescription }
    }
    func moveScene(_ id: UUID, to target: UUID) {
        guard id != target, let a = draft.scenes.firstIndex(where: { $0.id == id }),
            let b = draft.scenes.firstIndex(where: { $0.id == target })
        else { return }
        var next = draft
        let scene = next.scenes.remove(at: a)
        next.scenes.insert(scene, at: b)
        guard approveOrder(&next) else { return }
        edit("移动镜头") { $0 = next }
    }

    func tap(_ id: UUID) {
        if var order = ordering {
            if let index = order.firstIndex(of: id) { order.remove(at: index) } else { order.append(id) }
            ordering = order
            cueID = id
        } else if let role = assigningRole {
            editCue(id, "分配角色") { $0.role = $0.role == role ? nil : role }
        } else {
            selectCue(id)
        }
    }
    func finishOrder() {
        guard let ids = ordering else { return }
        if ids.count < scene.cues.count { message = "未点选的 \(scene.cues.count - ids.count) 句已保留在末尾，请检查顺序。" }
        setOrder(ids)
        ordering = nil
    }
    func suggestOrder() {
        guard let art = page?.artwork else { return }
        func key(_ cue: FilmCue) -> (Int, Int, CGFloat) {
            guard let target = cue.target, let center = target.lookup(art)?.box.center else { return (.max, .max, 0) }
            let panel = art.page?.panels.firstIndex { $0.rect.contains(center) } ?? 0
            let row = Int((center.y - art.rect.minY) / max(1, art.rect.height * 0.08))
            return (panel, row, art.page?.layout.reading_direction == "Right to left" ? -center.x : center.x)
        }
        let proposed = scene.cues.sorted { key($0) < key($1) }
        if proposed == scene.cues {
            message = "当前已按建议顺序排列。"
            return
        }
        let summary = proposed.enumerated().map { index, cue in
            "\(index + 1). \(cue.text.prefix(18))（原第 \(1 + (scene.cues.firstIndex(of: cue) ?? 0)) 句）"
        }.joined(separator: "\n")
        if studio?.confirm("应用分格阅读顺序？", summary, action: "应用新顺序") == true { setOrder(proposed.map(\.id)) }
    }
    private func approveOrder(_ next: inout FilmDraft) -> Bool {
        let old = draft.cues
        let positions = Dictionary(uniqueKeysWithValues: next.cues.enumerated().map { ($0.element.id, $0.offset) })
        var broken = Set<UUID>()
        for (a, b) in zip(old, old.dropFirst()) {
            if let group = a.continuous, b.continuous == group,
                let x = positions[a.id], let y = positions[b.id], y != x + 1
            {
                broken.insert(group)
            }
        }
        if broken.isEmpty { return true }
        for i in next.scenes.indices {
            for j in next.scenes[i].cues.indices where next.scenes[i].cues[j].continuous.map(broken.contains) == true {
                next.scenes[i].cues[j].continuous = nil
            }
        }
        let newDuration = (try? FilmPlan(book: book, draft: next, store: store))?.duration ?? 0
        let tip = "片段将独立移动，原文件不变。时长 \(FilmClock.time(plan?.duration ?? 0)) → \(FilmClock.time(newDuration))"
        return studio?.confirm("解除连续录音关联？", tip, action: "解除并移动") == true
    }
    func setOrder(_ ids: [UUID]) {
        let requested = Set(ids)
        guard let index = draft.scenes.firstIndex(where: { $0.id == sceneID }), requested.count == ids.count else {
            return
        }
        let current = draft.scenes[index].cues
        let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        var next = draft
        next.scenes[index].cues = ids.compactMap { byID[$0] } + current.filter { !requested.contains($0.id) }
        next.scenes[index].ordered = true
        guard approveOrder(&next) else { return }
        edit("对白出场顺序") { $0 = next }
    }
    func moveCue(_ id: UUID, to target: UUID) {
        guard let a = scene.cues.firstIndex(where: { $0.id == id }),
            let b = scene.cues.firstIndex(where: { $0.id == target }), a != b
        else { return }
        var ids = scene.cues.map(\.id)
        ids.remove(at: a)
        ids.insert(id, at: b)
        setOrder(ids)
    }
    func rehome(_ id: UUID, to destination: UUID) {
        guard let (i, j) = draft.location(id), let to = draft.scenes.firstIndex(where: { $0.id == destination }),
            i != to, studio?.confirm("移动为另一页的旁白？", "声音和标记会保留，请在目标页重新绑定可用气泡。", action: "移动") == true
        else { return }
        var next = draft
        var cue = next.scenes[i].cues.remove(at: j)
        cue.target = nil
        next.scenes[to].cues.append(cue)
        guard approveOrder(&next) else { return }
        edit("跨页移动对白") { $0 = next }
        selectCue(id)
    }
    func add(_ line: FilmCue) {
        editScene("添加发言") { $0.cues.append(line) }
        cueID = line.id
    }
    func assign(_ role: UUID?, to ids: Set<UUID>) {
        edit("指定角色") { value in for id in ids { value.edit(id) { $0.role = role } } }
        checked.removeAll()
    }
    func requestWaves() {
        guard active, waveWorker == nil else { return }
        var sources = [FilmSource]()
        if let music = draft.music { sources.append(music.clip.source) }
        sources.append(contentsOf: (draft.effects ?? []).map { $0.clip.source })
        sources += scene.cues.compactMap { $0.active?.clips.first?.source }
        sources += draft.cues.flatMap { $0.active?.clips.map(\.source) ?? [] }
        sources = sources.filter { waveforms[$0.ref] == nil && pendingWaves.insert($0.ref).inserted }
        guard !sources.isEmpty else { return }
        waveWorker = Task { [weak self, store] in
            defer {
                self?.waveWorker = nil
                self?.requestWaves()
            }
            for source in sources {
                if Task.isCancelled { return }
                let job = Task.detached(priority: .utility) { try FilmAudio.waveform(source, store: store, bins: 640) }
                let data = try? await withTaskCancellationHandler {
                    try await job.value
                } onCancel: {
                    job.cancel()
                }
                if let data { self?.waveforms[source.ref] = data }
            }
        }
    }
}

extension Studio {
    func startFilm(ids: [UUID]? = nil) {
        guard editing, busy == nil, !publication.isEmpty else { return }
        finishInteraction()
        player.stop()
        sheet = nil
        if filmSession == nil {
            let pages = ids.flatMap { try? publication.pagesForExport(ids: $0) } ?? publication.pages
            let draft = publication.film ?? FilmDraft(pages: pages)
            filmSession = FilmWorkspace(studio: self, draft: draft)
        }
        showingFilm = true
        filmSession?.resume()
        if let ids, filmSession?.draft.scenes.map(\.page) != ids { filmSession?.choosePages(ids) }
    }
    func returnToComic() {
        guard let filmSession else { return }
        let page = filmSession.scene.page
        filmSession.close()
        showingFilm = false
        if let index = publication.pages.firstIndex(where: { $0.id == page }), index != pageIndex { goToPage(index) }
    }
}
