import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum Tool: String { case select, move }
enum ProjectNavigation: Equatable {
    case opening(String)
    case returning, catalog, validating
}
enum InspectorTab: String, CaseIterable, Identifiable {
    case page = "版式"
    case object = "形状"
    case type = "文字"
    case effects = "效果"
    case photo = "调色"
    case layers = "图层"
    var id: Self { self }
}
enum ProjectOrder: String, CaseIterable {
    case latest = "最近修改"
    case earliest = "最早修改"
    case name = "项目名称"
}
enum ProjectFilter: Hashable {
    case all, recent, unfiled
    case folder(Int64)
}
enum Sheet: Identifiable {
    case history(Project)
    case reorder(ReorderPreview)
    case upgradeLayout(TextTarget)
    case settings(SettingsPane)
    case export, crop, help, about, fonts
    var id: String {
        switch self {
        case .history(let p): p.id
        case .reorder(let preview): preview.id.uuidString
        case .upgradeLayout(let target): "layout-" + target.layer.uuidString
        case .settings: "settings"
        case .export: "export"
        case .crop: "crop"
        case .help: "help"
        case .about: "about"
        case .fonts: "fonts"
        }
    }
}
enum Destination: Equatable {
    case primary, appendPages, right, overlay
    case panels(Int)
    case inset(UUID)
    case pair
}

/// Only the scale label observes gesture updates. The canvas owns the
/// exact transform used by tools, shortcuts and per-page sessions.
@MainActor final class CanvasZoom: ObservableObject {
    @Published var scale: CGFloat = 1
}

@MainActor @Observable final class LibraryState {
    var library: Library
    var projects = [Project]()
    var legacyCount = 0
    var interrupted: String?
    @ObservationIgnored var metadataRequest = UUID()
    var folders = [Folder]()
    var filter: ProjectFilter = .all
    var search = ""
    var order: ProjectOrder = .latest
    init(_ library: Library) { self.library = library }
}

@MainActor @Observable final class EditorState {
    var project: Project?
    var publication = Publication() {
        didSet { revision &+= 1 }
    }
    private(set) var revision: UInt64 = 0
    var pageIndex = 0
    var styleClipboard: BalloonStyle?
    var allBubbleShapes = false
    var selectedIDs = [UUID]()
    var activeTail = 0
    var editingGroup: UUID?
    var blockedHistoryPage: UUID?
    var selection: Selection = .none
    var tool = Tool.select
    var compare: Selection = .none
    var samplingWhite = false
    var pendingLines = [DialogueLine]()
    var activePanel: Int?
    var dirty = false
    var playingID: UUID?
    var textSelection: TextSelection?
    var loadingPage = false
    var resourceProblem: String?
    var labelRevision: UInt64 = 0
    var finishedPreviews: UInt64 = 0
    var filmSession: FilmWorkspace?
}

@MainActor @Observable final class ViewportState {
    var showingFilm = false
    var inspector = InspectorTab.object
    var showInspector = true
    var sheet: Sheet?
    var warning: String?
    var status = ""
    var busy: String?
    var navigation: ProjectNavigation?
    var quickSearch = false
    var showDialogue = false
    var dialogueFocus = false
    var dialogueQuery = ""
    let zoomReadout = CanvasZoom()
    // Continuous pan/zoom stays in the AppKit canvas, outside SwiftUI observation.
    @ObservationIgnored weak var canvas: StudioCanvas?
}

/// Preserve the editor command API. The forwarding properties read the
/// underlying registrar directly, so callers observe only the fields they use.
@MainActor @Observable final class Studio {
    let catalog: LibraryState
    let editor = EditorState()
    let viewport = ViewportState()

    private(set) var library: Library {
        get { catalog.library }
        set { catalog.library = newValue }
    }
    private(set) var shortcuts: Shortcuts
    private let preferences: UserDefaults
    let isGuidePractice: Bool
    private(set) var storage: SmartStorage
    let updates: SoftwareUpdates

    // Effect layers have no display-name field in older projects. Keep the
    // inspector label local to this project, page and layer.
    private func labelKey(_ id: UUID) -> String {
        "layer-label.\(project?.id ?? "").\(currentPage.id).\(id)"
    }
    func layerTitle(_ layer: Element) -> String {
        if layer.kind == .bubble { return layer.bubble.text.isEmpty ? layer.title : layer.bubble.text }
        _ = editor.labelRevision
        return preferences.string(forKey: labelKey(layer.id)) ?? layer.title
    }
    func renameLayer(_ id: UUID) {
        guard let item = doc.element(.layer(id)), !doc.isLocked(id), item.kind != .bubble,
            let name = prompt("重命名图层（仅本机）", initial: layerTitle(item)) else { return }
        editor.labelRevision &+= 1
        preferences.set(name == item.title ? nil : name, forKey: labelKey(id))
    }
    var projects: [Project] {
        get { catalog.projects }
        set { catalog.projects = newValue }
        _modify { yield &catalog.projects }
    }
    var legacyCount: Int {
        get { catalog.legacyCount }
        set { catalog.legacyCount = newValue }
    }
    var folders: [Folder] {
        get { catalog.folders }
        set { catalog.folders = newValue }
        _modify { yield &catalog.folders }
    }
    var filter: ProjectFilter {
        get { catalog.filter }
        set { catalog.filter = newValue }
    }
    var search: String {
        get { catalog.search }
        set { catalog.search = newValue }
    }
    var order: ProjectOrder {
        get { catalog.order }
        set { catalog.order = newValue }
    }
    var project: Project? {
        get { editor.project }
        set { editor.project = newValue }
    }
    var showingFilm: Bool {
        get { viewport.showingFilm }
        set { viewport.showingFilm = newValue }
    }
    var filmSession: FilmWorkspace? {
        get { editor.filmSession }
        set { editor.filmSession = newValue }
    }
    @ObservationIgnored lazy var speechAccount = SpeechAccount()
    var revision: UInt64 { editor.revision }
    private(set) var publication: Publication {
        get { editor.publication }
        set { editor.publication = newValue }
        _modify { yield &editor.publication }
    }
    private(set) var pageIndex: Int {
        get { editor.pageIndex }
        set { editor.pageIndex = newValue }
    }
    var currentPage: PublicationPage { publication.pages[pageIndex] }
    var pageCount: Int { publication.pages.count }
    // During a continuous edit keep the live geometry readable by the
    // canvas without invalidating every SwiftUI observer of the publication.
    let adjustedPreview = AdjustmentReadout()
    @ObservationIgnored private var interactionDraft: Artwork? {
        didSet {
            if interactionDraft == nil && oldValue != nil { editor.finishedPreviews &+= 1 }
        }
    }
    var previewingInteraction: Bool { interactionDraft != nil }
    var doc: Artwork {
        get {
            guard let interactionDraft else { return currentPage.artwork }
            // A view mounted mid-gesture must re-read the committed page on
            // release, including when cancellation leaves revision unchanged.
            _ = editor.finishedPreviews
            return interactionDraft
        }
        set {
            interactionDraft = nil
            publication.pages[pageIndex].artwork = newValue
        }
    }
    func previewInteraction(_ next: Artwork) {
        guard inGesture else { return }
        interactionDraft = next
        canvas?.sync()
    }
    private struct PageSession {
        let selectedIDs: [UUID]
        let editingGroup: UUID?
        let selection: Selection
        let tab: InspectorTab
        let panel: Int?
        let scale: CGFloat?
        let shift: CGPoint
        let video: UUID?
        let frame: Int?
    }
    @ObservationIgnored private var sessions = [UUID: PageSession]()
    private var history = HistoryCoordinator()
    var layerClipboard: LayerPayload?
    var pasteCounts = [UUID: Int]()
    var pastePanels = [UUID: Int]()
    var styleClipboard: BalloonStyle? {
        get { editor.styleClipboard }
        set { editor.styleClipboard = newValue }
    }
    var allBubbleShapes: Bool {
        get { editor.allBubbleShapes }
        set { editor.allBubbleShapes = newValue }
    }
    var bubbleOrder: BubbleShapeOrder {
        didSet { if bubbleOrder != oldValue { bubbleOrder.persist(preferences) } }
    }
    var bubbleShelf: BubbleShelf {
        didSet { bubbleShelf.persist(preferences) }
    }
    var selectedIDs: [UUID] {
        get { editor.selectedIDs }
        set { editor.selectedIDs = newValue }
        _modify { yield &editor.selectedIDs }
    }
    var activeTail: Int {
        get { editor.activeTail }
        set { editor.activeTail = newValue }
    }
    var editingGroup: UUID? {
        get { editor.editingGroup }
        set { editor.editingGroup = newValue }
    }
    var blockedHistoryPage: UUID? {
        get { editor.blockedHistoryPage }
        set { editor.blockedHistoryPage = newValue }
    }
    #if DEBUG
        @ObservationIgnored var selectionDidChange: (() -> Void)?
    #endif
    var selection: Selection {
        get { editor.selection }
        set {
            editor.selection = newValue
            #if DEBUG
                selectionDidChange?()
            #endif
        }
    }
    var inspector: InspectorTab {
        get { viewport.inspector }
        set { viewport.inspector = newValue }
    }
    var showInspector: Bool {
        get { viewport.showInspector }
        set { viewport.showInspector = newValue }
    }
    var tool: Tool {
        get { editor.tool }
        set { editor.tool = newValue }
    }
    var sheet: Sheet? {
        get { viewport.sheet }
        set { viewport.sheet = newValue }
    }
    var retryOpen: (() -> Void)?
    var warning: String? {
        get { viewport.warning }
        set { viewport.warning = newValue }
    }
    var status: String {
        get { viewport.status }
        set { viewport.status = newValue }
    }
    var busy: String? {
        get { viewport.busy }
        set { viewport.busy = newValue }
    }
    private(set) var navigation: ProjectNavigation? {
        get { viewport.navigation }
        set { viewport.navigation = newValue }
    }
    var compare: Selection {
        get { editor.compare }
        set { editor.compare = newValue }
    }
    var samplingWhite: Bool {
        get { editor.samplingWhite }
        set { editor.samplingWhite = newValue }
    }
    var zoomReadout: CanvasZoom { viewport.zoomReadout }
    var quickSearch: Bool {
        get { viewport.quickSearch }
        set { viewport.quickSearch = newValue }
    }
    var showDialogue: Bool {
        get { viewport.showDialogue }
        set { viewport.showDialogue = newValue }
    }
    var dialogueFocus: Bool {
        get { viewport.dialogueFocus }
        set { viewport.dialogueFocus = newValue }
    }
    var dialogueQuery: String {
        get { viewport.dialogueQuery }
        set { viewport.dialogueQuery = newValue }
    }
    var pendingLines: [DialogueLine] {
        get { editor.pendingLines }
        set { editor.pendingLines = newValue }
        _modify { yield &editor.pendingLines }
    }
    var dialogueIndex = DialogueIndex()
    var activePanel: Int? {
        get { editor.activePanel }
        set { editor.activePanel = newValue }
    }
    var dirty: Bool {
        get { editor.dirty }
        set { editor.dirty = newValue }
    }
    var playingID: UUID? {
        get { editor.playingID }
        set { editor.playingID = newValue }
    }
    var canvas: StudioCanvas? {
        get { viewport.canvas }
        set { viewport.canvas = newValue }
    }
    @ObservationIgnored weak var activeTextEditor: StudioTextView? {
        didSet { if activeTextEditor !== oldValue { canvas?.refreshOverlays() } }
    }
    var textSelection: TextSelection? {
        get { editor.textSelection }
        set { editor.textSelection = newValue }
    }
    let player = PreviewPlayer()
    var sources = ResourceSet()
    private(set) var loadingPreview: ResourceSet?
    var provider: PageResourceProvider { PageResourceProvider(store: library.assets) }
    private var pendingFrame: Int?
    @ObservationIgnored private var resourceTask: Task<Void, Never>?
    @ObservationIgnored private var prefetch: Task<Void, Never>?
    private var turnDirection = 0
    private var repeatedDirection = false
    @ObservationIgnored private var resourceToken = UUID()
    private(set) var loadingPage: Bool {
        get { editor.loadingPage }
        set { editor.loadingPage = newValue }
    }
    private(set) var resourceProblem: String? {
        get { editor.resourceProblem }
        set { editor.resourceProblem = newValue }
    }
    // NSView.draw reads inGesture. Opening an undo group before the first
    // unsnapped motion must not invalidate the canvas's backing bitmap.
    private var pendingUndoName: String?
    @ObservationIgnored private var group: Snapshot? {
        didSet { pendingUndoName = group?.action }
    }
    private var mergeDate = Date.distantPast
    private var mergeKey: String?
    @ObservationIgnored private var lastSaved: Publication?
    @ObservationIgnored private var lastName = ""
    @ObservationIgnored private var autoVersion: Int64?
    private var saving = false
    @ObservationIgnored private var saveWaiters = [CheckedContinuation<Void, Never>]()
    var hasPendingSave: Bool { dirty || saving }
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var incomingFiles = [URL]()
    @ObservationIgnored private var fileDebounce: Task<Void, Never>?

    // Finder sends a separate open event for each selected file.
    func receiveFile(_ url: URL) {
        introduction = nil
        incomingFiles.append(url)
        fileDebounce?.cancel()
        fileDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let self else { return }
            let urls = incomingFiles
            incomingFiles.removeAll()
            if busy != nil || sheet != nil {
                warning = "请先完成当前操作，再打开新素材。"
                return
            }
            load(urls)
        }
    }
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var autoTimer: Timer?
    @ObservationIgnored private var lastFailure = Date.distantPast

    init(library: Library, preferences: UserDefaults = .standard, updates: SoftwareUpdates? = nil,
         isGuidePractice: Bool = false) {
        self.isGuidePractice = isGuidePractice
        catalog = LibraryState(library)
        storage = SmartStorage(library: library, preferences: preferences)
        self.preferences = preferences
        self.updates = updates ?? SoftwareUpdates(defaults: preferences)
        bubbleOrder = BubbleShapeOrder(preferences: preferences)
        bubbleShelf = BubbleShelf.load(preferences)
        shortcuts = Shortcuts(preferences: preferences)
        // The disposable tutorial never opens a catalog or runs an autosave timer.
        if isGuidePractice { return }
        loadCatalog()
        checkLegacy()
        autoTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.autosave() }
        }
    }
    var current: Element? { doc.element(selection) }
    var currentPanel: Panel? {
        guard case .panel(let i) = selection, let p = doc.page, p.panels.indices.contains(i) else { return nil }
        return p.panels[i]
    }
    var editing: Bool { project != nil }
    private func candidate(_ forward: Bool) -> HistoryCoordinator.Entry? {
        history.candidate(currentPage.id, forward: forward)
    }
    private func actionName(_ forward: Bool) -> String {
        guard let step = candidate(forward) else { return "" }
        if let id = history.dependency(step, forward: forward, in: publication),
            let index = publication.pages.firstIndex(where: { $0.id == id })
        {
            return "前请先到第 \(index + 1) 页\(forward ? "重做" : "撤销")"
        }
        return step.action
    }
    var canUndo: Bool { pendingUndoName != nil || candidate(false) != nil }
    var canRedo: Bool { candidate(true) != nil }
    var undoName: String { pendingUndoName ?? actionName(false) }
    var redoName: String { actionName(true) }
    var inGesture: Bool { group != nil }
    var currentFolder: Int64? {
        if case .folder(let id) = filter { return id }
        return nil
    }
    var filtered: [Project] {
        var list: [Project]
        switch filter {
        case .all: list = projects
        case .unfiled: list = projects.filter { $0.folder == nil }
        case .recent: list = Array(projects.prefix(10))
        case .folder(let id): list = projects.filter { $0.folder == id }
        }
        if !search.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(search) } }
        if order == .earliest { list.reverse() }
        if order == .name { list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        return list
    }
    var title: String {
        switch filter {
        case .all: "我的项目"
        case .unfiled: "未分类"
        case .recent: "最近编辑"
        case .folder(let id): folders.first { $0.id == id }?.path ?? "我的项目"
        }
    }
    @ObservationIgnored private var metadataTask: Task<Void, Never>?

    func loadCatalog() {
        let ticket = UUID()
        catalog.metadataRequest = ticket
        metadataTask?.cancel()
        let lib = library
        metadataTask = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) { try lib.catalog() }.value
                guard let self, !Task.isCancelled, self.catalog.metadataRequest == ticket, self.library === lib else { return }
                self.publishCatalog(result)
                if !self.editing { self.readSession() }
            } catch {
                guard let self, !Task.isCancelled, self.catalog.metadataRequest == ticket else { return }
                self.report(error)
            }
        }
    }
    func waitForCatalog() async { await metadataTask?.value }

    private func publishCatalog(_ snapshot: ([Project], [Folder])) {
        catalog.metadataRequest = UUID()
        if projects != snapshot.0 { projects = snapshot.0 }
        if folders != snapshot.1 { folders = snapshot.1 }
    }
    private func checkLegacy() {
        legacyCount = 0
        let lib = library
        guard lib.root == Library.standardRoot else { return }
        Task { [weak self] in
            let count = await Task.detached(priority: .utility) { (try? lib.legacyCount()) ?? 0 }.value
            guard let self, self.library === lib else { return }
            self.legacyCount = count
        }
    }

    // Per-library session hints refer only to committed projects. The normal
    // page preference remains available after the interruption marker is cleared.
    private var sessionKey: String { "studio-session." + library.root.standardizedFileURL.path }
    var interruptedProject: Project? {
        guard let id = catalog.interrupted, !editing else { return nil }
        return projects.first { $0.id == id }
    }
    private func readSession() {
        let id = preferences.dictionary(forKey: sessionKey)?["project"] as? String
        catalog.interrupted = id
        if id != nil && interruptedProject == nil { dismissSession() }
    }
    private func recordSession() {
        guard let project, project.version > 0 else { return }
        catalog.interrupted = nil
        preferences.set(["project": project.id, "page": currentPage.id.uuidString], forKey: sessionKey)
    }
    func dismissSession() {
        catalog.interrupted = nil
        preferences.removeObject(forKey: sessionKey)
    }
    func resumeInterruptedProject() {
        guard let item = interruptedProject, busy == nil else { return }
        let page = (preferences.dictionary(forKey: sessionKey)?["page"] as? String).flatMap(UUID.init(uuidString:))
        open(item, preferredPage: page)
    }
    func finishShutdown() async -> Bool {
        await storage.stop()
        await catalogTask?.value
        guard busy == nil else { return false }
        if hasPendingSave {
            guard await save("auto"), !dirty else { return false }
        }
        let lib = library
        await Task.detached(priority: .userInitiated) {
            try? lib.collect()
            try? lib.checkpoint()
        }.value
        guard library === lib, !hasPendingSave else { return false }
        dismissSession()
        return true
    }
    func report(_ error: Error) {
        if error is CancellationError { return }
        if error is DecodingError { warning = "工程记录无效或版本不兼容，未更改当前项目。" } else { warning = error.localizedDescription }
    }
    // A committed mutation must always reach the catalog. Unlike file import,
    // do not expose a cancel button after the database transaction has begun.
    func perform(_ action: @escaping @Sendable (Library) throws -> Void) {
        perform(action, done: { _ in })
    }
    func perform<T: Sendable>(_ action: @escaping @Sendable (Library) throws -> T, done: @escaping (T) -> Void) {
        guard busy == nil, !editing, catalogTask == nil else { return }
        storage.cancel()
        let lib = library
        let writer = Task.detached(priority: .userInitiated) {
            let value = try action(lib)
            return (value, try lib.catalog())
        }
        catalogTask = Task {
            // A short transaction must not toggle the disabled environment
            // and rebuild every card, window command and toolbar twice.
            let indicator = Task {
                try await Task.sleep(for: .milliseconds(180))
                if !Task.isCancelled { navigation = .catalog; busy = "正在更新项目库…" }
            }
            defer {
                indicator.cancel()
                if navigation == .catalog { navigation = nil; busy = nil }
                catalogTask = nil
            }
            do {
                let (value, snapshot) = try await writer.value
                guard self.library === lib else { return }
                self.publishCatalog(snapshot)
                if self.catalog.interrupted != nil && self.interruptedProject == nil { self.dismissSession() }
                done(value)
            } catch { report(error) }
        }
    }
    private(set) var catalogTask: Task<Void, Never>?
    func prompt(_ title: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: initial)
        field.frame = CGRect(x: 0, y: 0, width: 280, height: 25)
        alert.accessoryView = field
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
    func confirm(_ title: String, _ text: String, action: String = "删除") -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = .warning
        a.addButton(withTitle: "取消")
        a.addButton(withTitle: action).hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn
    }
    func newFolder(in parent: Folder? = nil) {
        let title = parent.map { "在“\($0.name)”中新建子文件夹" } ?? "新建文件夹"
        if let name = prompt(title, initial: "未命名文件夹") {
            perform({ try $0.addFolder(name, parent: parent?.id) }) { id in
                self.filter = .folder(id)
                self.search = ""
                self.status = ""
            }
        }
    }
    func moveProject(_ item: Project, to folder: Int64?) {
        guard !editing, busy == nil, projects.contains(where: { $0.id == item.id && $0.folder != folder }) else { return }
        perform({ try $0.move(item.id, to: folder) }) {
            let name = self.folders.first { $0.id == folder }?.path ?? "未分类"
            self.status = "已将“\(item.name)”移到“\(name)”"
        }
    }
    func showUpdateSettings(checkNow: Bool) {
        showSettings(.updates)
        guard case .settings(.updates) = sheet else { return }
        if checkNow { updates.check(manual: true) } else { updates.showReview() }
    }

    var introduction: StudioIntroduction? {
        didSet {
            if oldValue !== introduction { oldValue?.cleanUp() }
        }
    }
    private static let introductionKey = "studio-introduction-shown"

    func presentIntroductionIfNeeded() async {
        guard !preferences.bool(forKey: Self.introductionKey) else { return }
        await waitForCatalog()
        // Give recovery, Finder opens and any explicit user action priority.
        guard !Task.isCancelled, !editing, interruptedProject == nil, incomingFiles.isEmpty,
              sheet == nil, warning == nil, busy == nil, catalogTask == nil else { return }
        introduction = StudioIntroduction()
    }

    func markIntroductionShown() {
        preferences.set(true, forKey: Self.introductionKey)
    }

    func showSettings(_ pane: SettingsPane = .projects, storageTarget: Project? = nil) {
        guard busy == nil, catalogTask == nil else { return }
        storage.target = storageTarget
        player.stop()
        if showingFilm { filmSession?.player.pause() }
        canvas?.finishText()
        if pane == .updates { updates.dismissNotice() }
        sheet = .settings(pane)
    }

    func applySettings(_ bindings: Shortcuts, location: Library.Location?, bubbles: BubbleShelf? = nil) {
        guard busy == nil, catalogTask == nil else { return }
        func applyPreferences() {
            if let bubbles, bubbles != bubbleShelf { bubbleShelf = bubbles }
            if shortcuts != bindings {
                shortcuts = bindings
                bindings.store(in: preferences)
            }
        }
        guard let location, location.root.path != library.root.resolvingSymlinksInPath().path else {
            applyPreferences()
            sheet = nil
            canvas?.focus()
            return
        }
        guard readyToSwitch({ self.applySettings(bindings, location: location, bubbles: bubbles) }) else { return }
        let current = library
        sheet = nil
        run(
            location.existing ? "正在打开项目库…" : "正在复制项目和历史素材…",
            work: {
                let target = try current.preparedLibrary(at: location)
                return (target, try target.catalog())
            }
        ) { target, snapshot in
            self.reset()
            self.project = nil
            self.library = target
            self.storage = SmartStorage(library: target, preferences: self.preferences)
            self.publishCatalog(snapshot)
            self.readSession()
            self.search = ""
            self.filter = .all
            self.checkLegacy()
            target.rememberLocation(in: self.preferences)
            applyPreferences()
            self.status = location.existing ? "已切换项目库" : "项目库已复制并切换，原库保留在原位置"
        }
    }
    func renameCurrent() {
        guard let p = project, let name = prompt("重命名项目", initial: p.name) else { return }
        project?.name = name
        markDirty()
    }
    func markDirty() {
        if !dirty { dirty = true }
        if status != "有未保存的修改" { status = "有未保存的修改" }
    }
    private func updateSaveState() {
        let changed = lastSaved.map { $0 != publication || lastName != project?.name } ?? !publication.isEmpty
        if changed {
            markDirty()
        } else {
            dirty = false
            status = lastSaved == nil ? "" : "已保存"
        }
    }
    func select(_ target: Selection, openTab: Bool = true) {
        if samplingWhite { samplingWhite = false }
        if selection != target {
            activeTextEditor?.finishTransaction()
            if textSelection != nil { textSelection = nil }
            canvas?.finishText()
            endGroup()
            mergeKey = nil
            selection = target
            if activeTail != 0 { activeTail = 0 }
        }
        if case .layer(let id) = target {
            let group = doc.group(containing: id)
            if let editingGroup, group?.id != editingGroup { self.editingGroup = nil }
            let ids = group.flatMap { $0.id == editingGroup ? nil : $0.members } ?? [id]
            if selectedIDs != ids { selectedIDs = ids }
        } else {
            if !selectedIDs.isEmpty { selectedIDs = [] }
            if editingGroup != nil { editingGroup = nil }
        }
        if compare != .none { compare = .none }
        let element = current
        if case .panel(let i) = target, activePanel != i { activePanel = i }
        switch element?.content {
        case .lines(let lines) where activePanel != lines.panel: activePanel = lines.panel
        case .redaction(let mask) where activePanel != mask.panel: activePanel = mask.panel
        case .media(let media) where media.video != nil && playingID != element?.id: playingID = element?.id
        default: break
        }
        guard openTab else { return }
        let next: InspectorTab
        if let panel = currentPanel {
            next = panel.image == nil ? .page : .photo
        } else if case .meme = target {
            next = .type
        } else if let element {
            switch element.content {
            case .bubble(let b): next = ["info", "text", "scrim", "caption"].contains(b.style) ? .type : .object
            case .lines, .redaction: next = .effects
            case .media(let m): next = m.image != nil ? .photo : (doc.dual != nil ? .page : .object)
            }
        } else {
            next = doc.page != nil || doc.dual != nil ? .page : .object
        }
        if inspector != next { inspector = next }
    }
    func tab(_ tab: InspectorTab) {
        if showDialogue { showDialogue = false }
        if tab != .photo && samplingWhite { samplingWhite = false }
        if inspector != tab { inspector = tab }
        if !showInspector { showInspector = true }
    }

    private func snap(_ action: String) -> Snapshot {
        Snapshot(
            document: doc, selection: selection, selectedIDs: selectedIDs, editingGroup: editingGroup, action: action)
    }
    private func push(_ old: Snapshot) {
        history.record(.content(currentPage.id, old), action: old.action)
        pruneSessions()
    }
    private var panelWheel: DispatchWorkItem?
    var scrollingPanel: Bool { panelWheel != nil }
    func zoomPanel(_ index: Int, to value: CGFloat) {
        let target = Selection.panel(index)
        if selection != target { select(target, openTab: false) }
        if panelWheel == nil {
            guard !inGesture else { return }
            beginGroup("缩放分格图片")
        }
        var next = doc
        next.page?.panels[index].crop[0] = value
        panelWheel?.cancel()
        let finish = DispatchWorkItem { [weak self] in self?.endGroup() }
        panelWheel = finish
        if next != doc && doc.permits(next) { previewInteraction(next) }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(140), execute: finish)
    }

    func beginGroup(_ name: String) {
        if scrollingPanel { endGroup() }
        guard group == nil else { return }
        mergeKey = nil
        group = snap(name)
    }
    func endGroup(cancel: Bool = false) {
        panelWheel?.cancel()
        panelWheel = nil
        guard let old = group else { return }
        group = nil
        adjustedPreview.recipe = nil
        if let draft = interactionDraft {
            interactionDraft = nil
            if !cancel, draft != currentPage.artwork { doc = draft }
            canvas?.sync()
        }
        let changed = old.document != doc
        if changed {
            if cancel {
                doc = old.document
                updateSaveState()
            } else {
                push(old)
                markDirty()
            }
        }
        // A drag may end exactly where it began. Restore full quality if we
        // displayed an interactive preview, but don't repaint on a simple click.
        if changed || canvas?.drewInteractiveFrame == true { canvas?.needsDisplay = true }
    }
    @discardableResult
    func change(
        _ action: String, merge: String? = nil, permission: ChangePermission = .normal, _ f: (inout Artwork) -> Void
    ) -> Bool {
        if scrollingPanel { endGroup() }
        let old = snap(action)
        var next = doc
        f(&next)
        next.repairGroups()
        next.preserveLockedDepths(from: old.document)
        guard next != old.document else { return false }
        if permission != .lock && !old.document.permits(next, crossing: permission == .confirmedReorder) {
            status = "选区内有锁定图层，请先解锁。"
            return false
        }
        if !next.rect.safe || next.layers.count > 2000 || !next.validGroups {
            warning = "当前画布尺寸或图层数量超出可保存范围。"
            return false
        }
        if group == nil {
            if merge == nil || merge != mergeKey || Date().timeIntervalSince(mergeDate) > 0.7 { push(old) }
            mergeKey = merge
            mergeDate = Date()
        }
        doc = next
        if blockedHistoryPage != nil { blockedHistoryPage = nil }
        if activeTail >= (current?.bubble.tail_count ?? 0), activeTail != 0 { activeTail = 0 }
        tidySelection()
        if next.refs != old.document.refs {
            sources = sources.selected(next)
            if Set(sources.values.keys) != next.refs { loadCurrentPage() }
        }
        markDirty()
        return true
    }
    func edit(_ title: String, merge: String? = nil, _ f: (inout Element) -> Void) {
        guard var e = current, canEditOne else { return }
        let previous = e
        f(&e)
        if inGesture, e.kind == .bubble, e.pose.rotation != previous.pose.rotation {
            var rotated = previous
            rotated.pose.rotation = e.pose.rotation
            if e == rotated {
                var next = doc
                next.replace(e)
                if doc.permits(next) { previewInteraction(next) }
                return
            }
        }
        if case .bubble(let b) = e.content, b.needsReflow(from: previous.bubble) {
            e = e.expandedText(in: doc.rect)
        } else if case .bubble(var b) = e.content, b.style == "text", !b.usesNewLayout {
            let old = previous.bubble
            if b.text != old.text || b.font != old.font || b.rect != old.rect || b.fit_mode != old.fit_mode
                || b.line_spacing != old.line_spacing || b.letter_spacing != old.letter_spacing
                || b.capitalization != old.capitalization || b.style != old.style
            {
                Lettering.reflow(&b, canvas: doc.rect)
                e.bubble = b
                e.clamp(to: doc.rect)
            }
        }
        change(title, merge: merge) {
            $0.replace(e)
            if e.kind == .media && ($0.base?.id == e.id || $0.dual?.right?.id == e.id) { $0.fitMedia() }
        }
    }
    func editBubble(_ title: String = "调整气泡", merge: String? = nil, _ f: (inout Balloon) -> Void) {
        guard current?.kind == .bubble else { return }
        edit(title, merge: merge) { f(&$0.bubble) }
    }
    func editPage(_ title: String = "调整版式", rebuild: Bool = true, shuffle: Bool = false, _ f: (inout Page) -> Void) {
        guard var page = doc.page else { return }
        f(&page)
        if rebuild { page.rebuild(shuffle: shuffle) }
        let sizeChanged = page.size != doc.rect.size
        change(title) { $0.updatePage(page) }
        if let i = activePanel, !page.panels.indices.contains(i) {
            activePanel = nil
            select(.none)
        }
        if sizeChanged { fit() }
    }
    func finishInteraction() {
        activeTextEditor?.finishTransaction()
        canvas?.focus()
        canvas?.finishText()
        endGroup()
        canvas?.drag = nil
        canvas?.marquee = nil
        canvas?.dropPanel = nil
        canvas?.original = Artwork()
        mergeKey = nil
    }

    func undo(_ forward: Bool = false) {
        guard busy == nil, sheet == nil else { return }
        finishInteraction()
        guard let step = candidate(forward) else { return }
        if let id = history.dependency(step, forward: forward, in: publication) {
            blockedHistoryPage = id
            status = actionName(forward)
            return
        }
        blockedHistoryPage = nil
        switch step.operation {
        case .structure(let change):
            let target = history.navigation == step.navigation ? step.restoreFocus : nil
            applyProjectChange(change, name: step.action, target: target, replay: step, forward: forward)
        case .content(let page, let snapshot):
            guard page == currentPage.id else { return }
            player.stop()
            history.finish(step, inverse: .content(page, snap(step.action)), forward: forward)
            let sizeChanged = doc.rect != snapshot.document.rect
            var restored = snapshot.document
            restored.pageTitle = doc.pageTitle
            doc = restored
            textSelection = nil
            activePanel = nil
            restoreSelection(
                snapshot.selection, ids: snapshot.selectedIDs, groupID: snapshot.editingGroup,
                openTab: inspector != .layers)
            updateSaveState()
            if sizeChanged { fit() }
            if Set(sources.values.keys) != doc.refs { loadCurrentPage() } else { player.reload(self) }
            canvas?.sync()
            canvas?.redrawGuides()
        }
    }

    private func restoreSelection(_ target: Selection, ids: [UUID], groupID: UUID?, openTab: Bool) {
        var restored = target
        switch target {
        case .panel(let i): if doc.page?.panels.indices.contains(i) != true { restored = .none }
        case .meme(let i): if doc.meme?.indices.contains(i) != true { restored = .none }
        case .base, .right, .layer: if doc.element(target) == nil { restored = .none }
        case .none: break
        }
        select(restored, openTab: openTab)
        editingGroup = groupID
        let valid = Set(doc.layers.map(\.id))
        selectedIDs = ids.filter { valid.contains($0) }
        tidySelection()
    }
    func fit() { canvas?.fit() }

    private func autosave() {
        guard dirty, !saving, group == nil, !publication.isEmpty, busy == nil, editing,
            Date().timeIntervalSince(lastFailure) > 8
        else { return }
        Task { await save("auto", background: true) }
    }

    /// Serialize automatic and explicit checkpoints without blocking the main
    /// thread on a decoder, the file system, or an in-flight automatic save.
    @discardableResult
    func save(_ kind: String = "manual", background: Bool = false) async -> Bool {
        if !background { finishInteraction() }
        while saving { await withCheckedContinuation { saveWaiters.append($0) } }
        guard let item = project else { return true }
        guard !publication.isEmpty || lastSaved != nil else {
            dirty = false
            status = "添加内容后即可保存"
            return true
        }
        if kind == "auto", !dirty || (publication == lastSaved && lastName == item.name) {
            if dirty { updateSaveState() }
            return true
        }
        let snapshot = publication
        let previous = autoVersion
        let saved = lastSaved, active = sources, current = pageIndex
        let lib = library
        saving = true
        let indicator = Task { [weak self] in
            try await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { self?.status = "正在保存…" }
        }
        defer {
            indicator.cancel()
            saving = false
            let waiters = saveWaiters
            saveWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        let work = Task.detached(priority: background ? .utility : .userInitiated) {
            let thumb: Data
            if let saved, snapshot.sameCover(as: saved), let prior = try lib.previousCover(item),
               !prior.isEmpty || saved == snapshot {
                thumb = prior
            } else {
                thumb = try await snapshot.thumbnail(store: lib.assets, active: active, validateAssets: false)
            }
            var unchanged = Set<AssetRef>()
            if kind == "auto", let saved, item.version != 0 {
                let old = Dictionary(uniqueKeysWithValues: saved.pages.map { ($0.id, $0.artwork) })
                var affected = Set<AssetRef>()
                for (index, page) in snapshot.pages.enumerated() {
                    if index != current && old[page.id] == page.artwork {
                        unchanged.formUnion(page.artwork.refs)
                    } else { affected.formUnion(page.artwork.refs) }
                }
                unchanged.subtract(affected)
            }
            return try lib.save(item, publication: snapshot, thumbnail: thumb, kind: kind,
                                previousAuto: previous, unchangedRefs: unchanged)
        }
        do {
            let id = try await work.value
            guard self.project?.id == item.id, self.library === lib else { return false }
            self.project?.version = id
            self.recordSession()
            self.autoVersion = kind == "auto" ? id : nil
            self.lastSaved = snapshot
            self.lastName = item.name
            self.dirty = self.publication != snapshot || self.project?.name != item.name
            self.status = self.dirty ? "有未保存的修改" : (kind == "auto" ? "已自动保存" : "已保存")
            return true
        } catch {
            self.lastFailure = Date()
            self.status = "保存失败，当前项目已保留"
            self.report(error)
            return false
        }
    }

    private func readyToSwitch(_ retry: @escaping @MainActor () -> Void) -> Bool {
        guard busy == nil, catalogTask == nil else { return false }
        guard mayLeaveProject else { return false }
        finishInteraction()
        guard hasPendingSave else { return true }
        navigation = .returning
        busy = "正在保存项目…"
        Task {
            let ok = await save("auto")
            navigation = nil
            busy = nil
            if ok && !dirty { retry() }
        }
        return false
    }
    private func reset() {
        dismissSession()
        filmSession?.shutdown()
        showingFilm = false
        filmSession = nil
        retryOpen = nil
        turnDirection = 0
        repeatedDirection = false
        library.assets.decoded.park(sources)
        releasePageResources()
        if samplingWhite { samplingWhite = false }
        player.stop(clear: true)
        canvas?.finishText()
        panelWheel?.cancel()
        panelWheel = nil
        interactionDraft = nil
        adjustedPreview.recipe = nil
        group = nil
        mergeKey = nil
        history = HistoryCoordinator()
        textSelection = nil
        activeTextEditor = nil
        showDialogue = false
        dialogueQuery = ""
        dialogueIndex = DialogueIndex()
        pendingLines = []
        layerClipboard = nil
        pasteCounts.removeAll()
        pastePanels.removeAll()
        styleClipboard = nil
        selectedIDs = []
        editingGroup = nil
        blockedHistoryPage = nil
        lastSaved = nil
        lastName = ""
        autoVersion = nil
        selection = .none
        activePanel = nil
        compare = .none
        tool = .select
        pageIndex = 0
        publication = Publication()
        sessions.removeAll()
        sources = ResourceSet()
        dirty = false
        status = ""
        playingID = nil
        inspector = .object
        zoomReadout.scale = 1
    }
    func home() async {
        await storage.stop()
        guard busy == nil, editing, mayLeaveProject else { return }
        canvas?.focus()
        canvas?.finishText()
        endGroup()
        player.stop()
        // Simply viewing a saved project did not change its catalog entry.
        if !hasPendingSave, !library.assets.hasNewFiles, let project, projects.contains(project) {
            reset()
            self.project = nil
            return
        }
        navigation = .returning
        busy = dirty ? "正在保存项目…" : "正在返回项目库…"
        defer { navigation = nil; busy = nil }

        guard await save("auto"), !dirty, let item = project else { return }
        let snapshot = publication
        let lib = library
        do {
            let (projects, folders) = try await Task.detached(priority: .userInitiated) {
                let result = try lib.catalog()
                try? lib.collect()
                return result
            }.value
            guard project?.id == item.id, publication == snapshot, project?.name == item.name else { return }
            reset()
            project = nil
            publishCatalog((projects, folders))
        } catch {
            report(error)
            status = "返回失败，当前项目已保留"
        }
    }
    func newProject(_ mode: String = "blank") {
        guard readyToSwitch({ self.newProject(mode) }) else { return }
        storage.cancel()
        reset()
        project = Project(
            name: mode == "manga" ? "竖屏漫画" : (mode == "collage" ? "照片拼图" : "未命名项目"), folder: currentFolder)
        if mode == "manga" || mode == "collage" { pageMode(mode == "manga") }
        fit()
    }
    func run<T: Sendable>(_ label: String, navigation: ProjectNavigation? = nil,
        work: @escaping @Sendable () async throws -> T, done: @escaping (T) -> Void) {
        guard self.navigation != .returning, catalogTask == nil else { return }
        storage.cancel()
        let token = UUID()
        request = token
        job?.cancel()
        if navigation != nil || self.navigation != nil { self.navigation = navigation }
        busy = label
        // Start I/O while SwiftUI prepares the pressed state of the card.
        let task = Task.detached(priority: .userInitiated) { try await work() }
        job = Task {
            defer {
                if self.request == token {
                    if self.navigation != nil { self.navigation = nil }
                    self.busy = nil
                    self.job = nil
                }
            }
            do {
                let result = try await withTaskCancellationHandler(
                    operation: { try await task.value }, onCancel: { task.cancel() })
                if !Task.isCancelled && self.request == token {
                    self.busy = nil
                    done(result)
                }
            } catch { if self.request == token { report(error) } }
        }
    }
    func cancelWork() {
        retryOpen = nil
        guard navigation != .returning, catalogTask == nil else { return }
        request = UUID()
        job?.cancel()
        job = nil
        navigation = nil
        busy = nil
    }
    func open(_ item: Project, version: Int64? = nil, preferredPage: UUID? = nil) {
        guard readyToSwitch({ self.open(item, version: version, preferredPage: preferredPage) }) else { return }
        let lib = library
        let id = preferredPage ?? preferences.string(forKey: "current-page." + item.id).flatMap(UUID.init(uuidString:))
        retryOpen = { [weak self] in self?.open(item, version: version, preferredPage: preferredPage) }
        run(
            "正在打开项目…", navigation: .opening(item.id),
            work: {
                let doc = try lib.load(item.id, version: version)
                let sources = try await MediaImport.open(doc, store: lib.assets, pageID: id)
                var updated = item
                if version != nil {
                    let thumb = try await doc.thumbnail(store: lib.assets)
                    try Task.checkCancellation()
                    updated.version = try lib.save(item, publication: doc, thumbnail: thumb, kind: "restore")
                }
                return (updated, doc, sources)
            }
        ) { project, doc, bank in
            self.enter(project, doc, bank, preferredPage: id)
        }
    }
    func enter(_ p: Project, _ document: Publication, _ bank: ResourceSet, preferredPage: UUID? = nil) {
        storage.cancel()
        if p.version > 0 { storage.opened(p.id) }
        reset()
        var item = p
        item.pageCount = document.pages.count
        project = item
        publication = document
        if let saved = preferredPage?.uuidString ?? preferences.string(forKey: positionKey),
            let index = document.pages.firstIndex(where: { $0.id.uuidString == saved })
        {
            pageIndex = index
        }
        recordSession()
        sources = bank.selected(doc)
        library.assets.decoded.activate(sources)
        lastSaved = publication
        lastName = p.name
        status = "已保存"
        select(.none)
        playingID = doc.videos.first?.id
        if Set(sources.values.keys) == doc.refs {
            player.reload(self, reset: true)
            prefetchNeighbours()
        } else {
            loadCurrentPage()
        }
        fit()
    }
    func openFile(_ url: URL) {
        guard readyToSwitch({ self.openFile(url) }) else { return }
        let lib = library
        let folder = currentFolder
        retryOpen = { [weak self] in self?.openFile(url) }
        run(
            "正在检查工程和素材…",
            work: {
                let entry = try Portable.read(url, into: lib.assets)
                let doc = entry.publication
                let bank = try await MediaImport.open(doc, store: lib.assets)
                let thumb = try await doc.thumbnail(store: lib.assets)
                var item = Project(name: entry.name, folder: folder)
                try Task.checkCancellation()
                item.version = try lib.save(item, publication: doc, thumbnail: thumb, kind: "import")
                return (item, doc, bank)
            }
        ) { item, doc, bank in
            self.enter(item, doc, bank)
        }
    }
    func exportProject(_ item: Project? = nil) {
        if let item { exportSavedProject(item); return }
        guard busy == nil else { return }
        Task {
            guard await save(), !dirty, let p = project else { return }
            exportSavedProject(p)
        }
    }
    var mayLeaveProject: Bool {
        guard filmSession?.running == true else { return true }
        warning = "视频工作台仍有任务。请先完成或取消任务，再切换项目。"
        return false
    }
    func exportComicOnly() {
        guard let project else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = BatchExport.safeName(project.name) + "-仅漫画.sbe"
        panel.allowedContentTypes = [UTType(filenameExtension: "sbe") ?? .data]
        panel.message = "副本只含漫画页面与画面素材，不含时间线、配音或配乐。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let copy = publication.comicOnly(), store = library.assets
        run("正在打包漫画…", work: {
            try Portable(name: project.name, publication: copy).write(url, from: store)
        }) { self.status = "已导出仅漫画副本" }
    }
    private func exportSavedProject(_ p: Project) {
        guard p.version > 0 else { return }
        let panel = NSSavePanel()
        if project?.id == p.id && publication.wireFormat == 3 {
            panel.message = "此 v3 工程包含新版编辑数据，需要漫格 1.4 或更新版本。"
        } else if project?.id == p.id && publication.wireFormat == 4 {
            panel.message = "v4 工程包含完整配音原件、候选和配乐，可能含裁掉的内容。仅分享成片请导出 MP4。"
        }
        panel.nameFieldStringValue = BatchExport.safeName(p.name) + ".sbe"
        panel.allowedContentTypes = [UTType(filenameExtension: "sbe") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let lib = library
        run(
            "正在打包工程…",
            work: {
                let doc = try lib.load(p.id, version: p.version)
                try Portable(name: p.name, publication: doc).write(url, from: lib.assets)
            }
        ) { self.status = "已导出 \(url.lastPathComponent)" }
    }
    func migrate() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.message = "选择旧版 Projects 文件夹，将项目、素材和历史复制到漫格。"
        picker.directoryURL = Library.legacyRoot.deletingLastPathComponent()
        guard picker.runModal() == .OK, let url = picker.url else { return }
        migrate(from: url)
    }
    func migrate(from url: URL) {
        let lib = library
        run("正在复制旧项目及历史…", work: {
            let n = try lib.migrate(url)
            return (n, try lib.catalog())
        }) { n, snapshot in
            self.publishCatalog(snapshot)
            self.checkLegacy()
            self.search = ""
            self.filter = .all
            self.status = "已导入 \(n) 个项目"
        }
    }
}

// MARK: Independent canvases in a single publication
extension Studio {
    private var positionKey: String { "current-page." + (project?.id ?? "") }

    private func pruneSessions() {
        let ids = history.retainPages(in: publication)
        sessions = sessions.filter { ids.contains($0.key) }
    }

    func recordedFrame(for id: UUID) -> RecordedFrame? {
        if id == currentPage.id, let playingID {
            if loadingPage || resourceProblem != nil {
                return pendingFrame.map { RecordedFrame(clip: playingID, frame: $0) }
            }
            return RecordedFrame(clip: playingID, frame: player.frame)
        }
        guard let state = sessions[id], state.video != nil, let frame = state.frame else { return nil }
        return RecordedFrame(clip: state.video, frame: frame)
    }

    private func storeSession() {
        finishInteraction()
        sessions[currentPage.id] = PageSession(
            selectedIDs: selectedIDs, editingGroup: editingGroup, selection: selection, tab: inspector,
            panel: activePanel,
            scale: canvas?.fitting == false ? canvas?.scale : nil, shift: canvas?.shift ?? .zero,
            video: playingID, frame: recordedFrame(for: currentPage.id)?.frame)
        player.stop(clear: true)
    }

    private func resumeSession() {
        let state = sessions.removeValue(forKey: currentPage.id)
        selectedIDs = []
        editingGroup = nil
        textSelection = nil
        activePanel = state?.panel
        selection = .none
        compare = .none
        playingID = state?.video ?? doc.videos.first?.id
        let defaultSelection: Selection = doc.page != nil || doc.base == nil ? .none : .base
        restoreSelection(
            state?.selection ?? defaultSelection, ids: state?.selectedIDs ?? [],
            groupID: state?.editingGroup, openTab: state == nil)
        if let state { inspector = state.tab }
        loadCurrentPage(frame: state?.frame)
        if let canvas {
            canvas.drag = nil
            canvas.original = Artwork()
            canvas.dropPanel = nil
            canvas.hoverHandle = nil
            canvas.cachedBackground = nil
            if let scale = state?.scale {
                canvas.shift = state?.shift ?? .zero
                canvas.setZoom(scale)
            } else {
                canvas.fit()
            }
            canvas.sync()
            canvas.needsDisplay = true
        }
        if project != nil {
            recordSession()
            if publication.multi {
                preferences.set(currentPage.id.uuidString, forKey: positionKey)
            } else {
                preferences.removeObject(forKey: positionKey)
            }
        }
    }

    private func releasePageResources() {
        resourceToken = UUID()
        pendingFrame = nil
        loadingPreview = nil
        resourceTask?.cancel()
        resourceTask = nil
        prefetch?.cancel()
        prefetch = nil
        if loadingPage { loadingPage = false }
        if resourceProblem != nil { resourceProblem = nil }
        canvas?.cachedBackground = nil
        sources = ResourceSet()
    }
    private func prefetchNeighbours() {
        prefetch?.cancel()
        guard publication.multi, library.assets.decoded.canPrefetch else { return }
        let neighbours = [pageIndex + 1, pageIndex - 1].compactMap { i -> (Int, PublicationPage)? in
            publication.pages.indices.contains(i) ? (i + 1, publication.pages[i]) : nil
        }
        let resources = provider
        // A deliberate run through successive pages can reuse one likely
        // next original. Random jumps, initial open and video never do this.
        let next = pageIndex + turnDirection
        var ahead: CanvasBackground?
        if repeatedDirection, publication.pages.indices.contains(next), let canvas {
            let target = publication.pages[next]
            let zoom = sessions[target.id]?.scale ?? canvas.fittedScale(target.artwork.rect)
            ahead = CanvasBackground(target, scale: zoom * (canvas.window?.backingScaleFactor ?? 2))
        }
        prefetch = Task.detached(priority: .utility) { [ahead] in
            try? await Task.sleep(for: .milliseconds(ahead == nil ? 80 : 10))
            if let ahead, let ref = ahead.base.ref { await resources.warm(ref, background: ahead) }
            for (number, page) in neighbours {
                guard !Task.isCancelled, resources.store.decoded.canPrefetch else { return }
                _ = try? await resources.resources(for: page, number: number, purpose: .thumbnail)
            }
        }
    }
    func loadCurrentPage(frame: Int? = nil, prepared: ResourceSet? = nil) {
        let previous = sources
        releasePageResources()
        pendingFrame = frame
        let resources = provider, page = currentPage, number = pageIndex + 1
        if let bank = prepared ?? resources.cached(page.artwork, using: previous) {
            library.assets.decoded.activate(bank)
            library.assets.decoded.park(previous, excluding: page.artwork.refs)
            installResources(bank, frame: frame)
            return
        }
        library.assets.decoded.park(previous)
        player.stop(clear: true)
        loadingPreview = resources.cachedPreview(page.artwork)
        loadingPage = true
        let token = resourceToken, owner = project?.id, version = revision
        resourceTask = Task { [weak self] in
            do {
                let bank = try await resources.resources(for: page, number: number, purpose: .editing, cache: false)
                try Task.checkCancellation()
                guard let self, self.resourceToken == token, self.project?.id == owner,
                    self.currentPage.id == page.id
                else { return }
                guard self.revision == version else { self.loadCurrentPage(frame: frame); return }
                resources.store.decoded.activate(bank)
                self.installResources(bank, frame: frame)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.resourceToken == token, self.project?.id == owner,
                    self.currentPage.id == page.id
                else { return }
                self.loadingPreview = nil
                self.loadingPage = false
                self.resourceProblem = error.localizedDescription
            }
        }
    }
    func retryPageResources() { loadCurrentPage(frame: pendingFrame) }
    private func installResources(_ bank: ResourceSet, frame: Int?) {
        sources = bank
        loadingPreview = nil
        if loadingPage { loadingPage = false }
        resourceTask = nil
        pendingFrame = nil
        player.reload(self, reset: frame == nil)
        if let frame, !doc.videos.isEmpty { player.seek(frame) }
        canvas?.cachedBackground = nil
        canvas?.needsDisplay = true
        prefetchNeighbours()
    }

    func goToPage(_ index: Int) {
        guard busy == nil, sheet == nil, publication.pages.indices.contains(index), index != pageIndex else { return }
        let stride = index - pageIndex
        repeatedDirection = abs(stride) == 1 && turnDirection == stride
        turnDirection = abs(stride) == 1 ? stride : 0
        storeSession()
        history.navigated()
        pageIndex = index
        resumeSession()
    }

    private func replaceBook(_ book: Publication, index: Int) {
        turnDirection = 0
        repeatedDirection = false
        if pageIndex >= book.pages.count { pageIndex = 0 }
        publication = book
        pageIndex = index
        project?.pageCount = pageCount
        resumeSession()
        updateSaveState()
    }

    // True means accepted. Size-increasing changes are committed only after
    // the complete candidate has been encoded successfully on a worker.
    @discardableResult
    func applyProjectChange(
        _ change: ProjectChange, name: String, target: UUID? = nil,
        replay: HistoryCoordinator.Entry? = nil, forward: Bool = false, applied: (() -> Void)? = nil
    ) -> Bool {
        guard busy == nil, sheet == nil else { return false }
        finishInteraction()
        let active = currentPage.id
        var next = publication
        do {
            let inverse = try change.apply(to: &next)
            guard next != publication else { return false }
            let ticket = revision, owner = project?.id
            func commit() {
                guard self.project?.id == owner, self.revision == ticket, self.currentPage.id == active else {
                    self.warning = "校验期间项目已改变，本次修改未应用。"
                    return
                }
                self.commitProjectChange(change, next: next, inverse: inverse, name: name,
                                         target: target, replay: replay, forward: forward)
                applied?()
            }
            if replay == nil {
                switch change {
                case .insert, .fonts, .rename:
                    run("正在校验项目…", navigation: .validating, work: { [next] in
                        _ = try next.encoded()
                    }) { commit() }
                    return true
                case .move, .remove: break
                case .film: try next.film?.validate()
                }
            }
            commit()
            return true
        } catch { report(error); return false }
    }

    private func commitProjectChange(
        _ change: ProjectChange, next: Publication, inverse: ProjectChange, name: String,
        target: UUID?, replay: HistoryCoordinator.Entry?, forward: Bool
    ) {
        let active = currentPage.id
        let retained = next.pages.firstIndex { $0.id == active }
        let focus = retained == nil ? active : nil
        let index =
            target.flatMap { id in next.pages.firstIndex { $0.id == id } }
            ?? retained ?? min(pageIndex, next.pages.count - 1)
        if let replay {
            history.finish(replay, inverse: .structure(inverse), forward: forward, focus: focus)
        } else {
            history.record(.structure(inverse), action: name, focus: focus)
        }
        if case .film = change {
            publication = next
            updateSaveState()
        } else {
            storeSession()
            replaceBook(next, index: index)
        }
        pruneSessions()
    }

    var acceptsInitialPages: Bool {
        guard !publication.multi, publication.film == nil else { return false }
        if doc.isEmpty { return true }
        // A new empty comic starter has no pictures yet. Avoid an extra
        // empty cover when the first drop contains a full publication.
        return lastSaved == nil && doc.base == nil && doc.layers.isEmpty
            && doc.page?.panels.allSatisfy { $0.image == nil } == true && history.editCount(currentPage.id) <= 1
    }

    func appendPages(_ items: [Prepared]) {
        guard !items.isEmpty else { return }
        let incoming = items.map(PublicationPage.init)
        appendPages(incoming, first: items[0].source)
    }
    func appendPages(_ incoming: [PublicationPage], first: SourceImage?) {
        guard !incoming.isEmpty else { return }
        if project == nil { newProject() }
        func installFirst() {
            guard let first, self.currentPage.id == incoming.first?.id, let ref = self.currentPage.artwork.base?.ref,
                  self.sources[ref] == nil else { return }
            self.loadCurrentPage(prepared: ResourceSet(values: [ref: first]))
        }
        if acceptsInitialPages {
            // The untouched editor is a placeholder, not an extra blank page.
            if project?.name == "未命名项目" {
                let first = incoming[0].title
                project?.name = incoming.count == 1 ? first : first + " · 组图"
            }
            history = HistoryCoordinator()
            sessions.removeAll()
            replaceBook(Publication(pages: incoming), index: 0)
            installFirst()
        } else {
            applyProjectChange(
                .insert(incoming, PageSlot(publication.pages, at: pageCount)),
                name: "添加 \(incoming.count) 页", target: incoming.first?.id, applied: installFirst)
        }
    }

    func movePage(_ id: UUID, to destination: Int) {
        guard let from = publication.pages.firstIndex(where: { $0.id == id }),
            publication.pages.indices.contains(destination), from != destination
        else { return }
        var remainder = publication.pages
        remainder.remove(at: from)
        applyProjectChange(.move(id, PageSlot(remainder, at: destination)), name: "移动第 \(from + 1) 页")
    }
    func duplicatePage(_ id: UUID) {
        finishInteraction()
        guard let i = publication.pages.firstIndex(where: { $0.id == id }) else { return }
        var copy = PublicationPage(publication.pages[i].artwork)
        copy.artwork.pageTitle = publication.pages[i].title + " 副本"
        applyProjectChange(
            .insert([copy], PageSlot(publication.pages, at: i + 1)),
            name: "复制第 \(i + 1) 页", target: copy.id)
    }
    func renamePage(_ id: UUID, to name: String) {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let i = publication.pages.firstIndex(where: { $0.id == id }) else { return }
        applyProjectChange(.rename(id, value), name: "重命名第 \(i + 1) 页")
    }
    func removePage(_ id: UUID) {
        guard pageCount > 1, let i = publication.pages.firstIndex(where: { $0.id == id }) else { return }
        applyProjectChange(.remove([id]), name: "移除第 \(i + 1) 页")
    }
    func exportSinglePage(_ id: UUID, withVoice: Bool = false) {
        canvas?.focus()
        guard let page = publication.pages.first(where: { $0.id == id }) else { return }
        let panel = NSSavePanel()
        if page.artwork.requiresV3 { panel.message = "此页包含新版编辑数据，需要漫格 1.4 或更新版本。" }
        let copy = publication.singlePage(page, withVoice: withVoice)
        if let film = copy.film {
            let included = film.cues.compactMap(\.take).flatMap(\.clips).map {
                "\($0.source.name)  \(FilmClock.time($0.lower)) – \(FilmClock.time($0.upper))"
            }
            let detail = "仅含本页已选配音，不带配乐。以下文件将包含整个原件，可能含其他页面或未采用的内容。\n"
            guard confirm("确认带声音导出此页？", detail + included.joined(separator: "\n"), action: "包含原件") else { return }
            panel.message = "含配音的单页工程将使用 v4 格式。"
        }
        panel.nameFieldStringValue = BatchExport.safeName(page.title) + ".sbe"
        panel.allowedContentTypes = [UTType(filenameExtension: "sbe") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let store = library.assets
        run(
            "正在导出单页工程…",
            work: {
                try Portable(name: page.title, publication: copy).write(url, from: store)
            }
        ) { self.status = "已导出 \(url.lastPathComponent)" }
    }
}
