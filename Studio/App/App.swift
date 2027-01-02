import AVFoundation
import AppKit
import SwiftUI

@main enum StudioLauncher {
    @MainActor static func main() {
        if let origin = CommandLine.arguments.dropFirst().first, origin.hasPrefix("chrome-extension://") {
            guard origin == CreatorExtension.origin else { exit(1) }
            signal(SIGPIPE, SIG_IGN)
            do {
                #if DEBUG
                if let test = ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"] {
                    try CreatorHost.serve(root: URL(fileURLWithPath: test).appendingPathComponent("CreatorExports"))
                    return
                }
                #endif
                try CreatorHost.serve()
            } catch { exit(1) }
            return
        }
        MangaStudioApp.main()
    }
}

struct MangaStudioApp: App {
    @NSApplicationDelegateAdaptor(StudioDelegate.self) var delegate
    @State private var studio: Studio

    static let isMeasuring = CommandLine.arguments.contains("--measure-startup")
    static let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("manga-startup-\(UUID())")

    init() {
        let diagnostic = Self.isMeasuring
        do {
            let override: String?
            #if DEBUG
                override = ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"]
            #else
                override = nil
            #endif
            let library: Library
            if diagnostic {
                library = try Library(root: Self.scratch)
            } else if let override {
                library = try Library(root: URL(fileURLWithPath: override, isDirectory: true))
            } else {
                library = try Self.configuredLibrary()
            }
            var preferences = UserDefaults.standard
            var updates: SoftwareUpdates?
            #if DEBUG
                if override != nil, let domain = DebugTour.guideDomain {
                    preferences = UserDefaults(suiteName: domain)!
                } else if override != nil, ProcessInfo.processInfo.environment["MANGA_RECOVERY_RUN"] != nil {
                    preferences = UserDefaults(suiteName: DebugTour.recoveryDomain)!
                } else if override != nil, ProcessInfo.processInfo.environment["MANGA_STUDIO_UPDATES_CHECK"] == "1" {
                    preferences = UserDefaults(suiteName: DebugTour.updateDomain)!
                    if ProcessInfo.processInfo.environment["MANGA_UPDATE_PREVIEW"] == "1" {
                        updates = DebugTour.updateFixture(preferences)
                    }
                } else if override != nil, ProcessInfo.processInfo.environment["MANGA_STUDIO_SHAPE_CHECK"] == "1" {
                    preferences = DebugTour.shapePreferences
                }
            #endif
            _studio = State(initialValue: Studio(library: library, preferences: preferences, updates: updates))
        } catch {
            let alert = NSAlert(error: error)
            alert.informativeText = "无法打开本地项目库，请检查存储空间和读写权限。\(error.localizedDescription)"
            alert.runModal()
            exit(1)
        }
    }

    private static func configuredLibrary() throws -> Library {
        while true {
            do { return try Library.openPreferred() }
            catch {
                guard let path = UserDefaults.standard.string(forKey: Library.locationKey) else { throw error }
                let alert = NSAlert()
                alert.messageText = "无法打开所选项目库"
                alert.informativeText = "\(path)\n\(error.localizedDescription)\n可重新连接磁盘后重试，或切回默认位置。原库不会被删除。"
                alert.addButton(withTitle: "重试")
                alert.addButton(withTitle: "使用默认位置")
                alert.addButton(withTitle: "退出")
                switch alert.runModal() {
                case .alertFirstButtonReturn: continue
                case .alertSecondButtonReturn:
                    let library = try Library()
                    library.rememberLocation(in: .standard)
                    return library
                default: exit(0)
                }
            }
        }
    }

    var body: some Scene {
        Window("漫格", id: "editor") {
            StudioRoot(studio: studio, delegate: delegate)
                #if DEBUG
                .allowsWindowActivationEvents(
                    ProcessInfo.processInfo.environment["MANGA_STUDIO_INPUT_CHECK"] == "1" ? true : nil)
                #endif
                .onOpenURL { url in if url.isFileURL { studio.receiveFile(url) } }
        }
        .defaultWindowPlacement { _, context in
            let frame = context.defaultDisplay.visibleRect
            return WindowPlacement(frame.origin, size: frame.size)
        }
        .windowResizability(.contentMinSize)
        .commands { StudioCommands(studio: studio) }
    }
}

final class StudioDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    weak var studio: Studio?
    weak var connectedWindow: NSWindow?
    func applicationWillTerminate(_ notification: Notification) {
        studio?.introduction = nil
        VoiceScratch.removeOnTermination()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let studio, !MangaStudioApp.isMeasuring else { return .terminateNow }
        if studio.filmSession?.running == true {
            studio.updates.restartCancelled()
            let alert = NSAlert()
            alert.messageText = "视频工作台还有进行中的任务"
            alert.informativeText = "请等待任务结束，或先在工作台中取消，避免丢失成片或配音。"
            alert.runModal()
            return .terminateCancel
        }
        if studio.busy == nil {
            studio.canvas?.focus()
            studio.canvas?.finishText()
            studio.endGroup()
            Task {
                guard await studio.finishShutdown() else {
                    studio.updates.restartCancelled()
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                do {
                    try await studio.updates.installAtShutdown()
                    sender.reply(toApplicationShouldTerminate: true)
                } catch {
                    let alert = NSAlert()
                    alert.messageText = "更新未完成"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                    sender.reply(toApplicationShouldTerminate: false)
                }
            }
            return .terminateLater
        }
        studio.updates.restartCancelled()
        let alert = NSAlert()
        alert.messageText = studio.busy ?? "保存失败，请检查存储空间和项目文件。"
        alert.informativeText = studio.warning ?? "请在任务完成或取消后再退出。"
        alert.runModal()
        return .terminateCancel
    }
}

struct WindowHandle: NSViewRepresentable {
    let connect: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { if let w = view.window { connect(w) } }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

// Only this view observes short, non-cancellable library writes.
private struct CatalogWriteShield: View {
    let studio: Studio
    var body: some View {
        if studio.catalogTask != nil {
            Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
        }
    }
}

struct StudioRoot: View {
    @Bindable var studio: Studio
    let delegate: StudioDelegate
    @AppStorage("studio-appearance") private var appearance = "system"
    @Environment(\.studioReduceMotion) private var reduced
    @State private var showNavigationProgress = false
    @State private var compactToolbar = false
    var body: some View {
        let guide = studio.introduction
        let practice = guide?.step.inEditor == true ? guide?.practice : nil
        let libraryVisible = guide == nil ? !studio.editing : practice == nil
        ZStack {
            ZStack {
                // Keep the browser's scroll position, split width and decoded
                // thumbnails alive. Its inputs do not change during canvas edits.
                LibraryHost(studio: studio)
                    .id(studio.library.root)
                    .environment(\.guideStep, guide?.step)
                    .opacity(libraryVisible ? 1 : 0)
                    .allowsHitTesting(libraryVisible && guide == nil)
                    .accessibilityHidden(!libraryVisible || guide != nil)
                if studio.editing {
                    Group {
                        if studio.showingFilm, let workspace = studio.filmSession {
                            FilmView(studio: studio, work: workspace)
                        } else {
                            EditorView(studio: studio)
                        }
                    }
                    .opacity(guide == nil ? 1 : 0)
                    .allowsHitTesting(guide == nil)
                    .accessibilityHidden(guide != nil)
                }
                if let practice {
                    EditorView(studio: practice)
                        .allowsHitTesting(guide?.step != .tools && guide?.step != .export)
                        .environment(\.guideStep, guide?.step)
                }
            }
            .onChange(of: studio.editing) { _, editing in
                // Cross-fade the last presented frame, not a live editor bound
                // to the freshly cleared document on the way back to the library.
                if !editing { fadeWorkspace() }
            }
            .onChange(of: studio.showingFilm) { _, _ in
                if studio.editing { fadeWorkspace() }
            }
            .navigationTitle("")
            .onGeometryChange(for: Bool.self) { $0.size.width < 1120 } action: { compactToolbar = $0 }
            .toolbar { StudioToolbar(studio: practice ?? studio, compact: compactToolbar, guide: guide?.step) }
            .disabled(studio.busy != nil && studio.navigation == nil)
            .allowsHitTesting(studio.busy == nil)
            CatalogWriteShield(studio: studio)
            ZStack {
                if let label = studio.busy, studio.navigation == nil || showNavigationProgress {
                    Color.black.opacity(0.12).ignoresSafeArea()
                    VStack(spacing: 16) {
                        ProgressView().controlSize(.large)
                        Text(label).font(.headline)
                        if studio.navigation != .returning && studio.navigation != .catalog {
                            Button("取消", action: studio.cancelWork).studioButtons(.automatic)
                        }
                    }.padding(28).frame(minWidth: 210)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .allowsHitTesting(studio.busy != nil)
            .studioAnimation(StudioMotion.change, value: studio.busy != nil && (studio.navigation == nil || showNavigationProgress))
        }
        .frame(minWidth: 980, minHeight: 640)
        .overlayPreferenceValue(GuideBounds.self) { bounds in
            if let guide { GuideOverlay(studio: studio, guide: guide, bounds: bounds) }
        }
        .task {
            guard !MangaStudioApp.isMeasuring else { return }
            if ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"] != nil {
                #if DEBUG
                guard DebugTour.guideDomain != nil else { return }
                #else
                return
                #endif
            }
            // Finder delivers its initial open events just after the scene
            // mounts. Let the existing multi-file debounce run before guiding.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, studio.introduction == nil else { return }
            await studio.presentIntroductionIfNeeded()
        }
        .task(id: studio.library.root) {
            guard !MangaStudioApp.isMeasuring, ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"] == nil else { return }
            await studio.storage.monitor(studio)
        }
        .overlay(alignment: .topTrailing) {
            if !MangaStudioApp.isMeasuring && ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"] == nil {
                UpdateNotice(
                    updates: studio.updates,
                    canShowNotice: guide == nil && studio.sheet == nil && studio.busy == nil && !studio.showingFilm && studio.warning == nil,
                    onOpenUpdates: { [studio] in studio.showUpdateSettings(checkNow: false) })
            }
        }
        .task {
            guard !MangaStudioApp.isMeasuring, ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"] == nil else { return }
            await Task.detached(priority: .background) {
                if FileManager.default.fileExists(atPath: CreatorExtension.folder(in: .applicationSupportDirectory).path) {
                    _ = try? CreatorExtension.install() // Registration retries and reports any error.
                }
            }.value
            while !Task.isCancelled {
                await Task.detached(priority: .background) { FilmTransfer.sweep() }.value
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            }
        }
        .task(id: studio.navigation) {
            showNavigationProgress = false
            guard studio.navigation != nil else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { showNavigationProgress = true }
        }
        .background(
            WindowHandle { window in
                delegate.studio = studio
                // A saved frame can override SwiftUI's default placement on relaunch.
                if delegate.connectedWindow !== window, !window.styleMask.contains(.fullScreen),
                    let frame = window.screen?.visibleFrame, window.frame != frame {
                    window.setFrame(frame, display: true)
                }
                delegate.connectedWindow = window
                Lettering.registerFonts()
                if MangaStudioApp.isMeasuring {
                    DispatchQueue.main.async {
                        window.displayIfNeeded()
                        CATransaction.flush()
                        print("first-frame-ns", DispatchTime.now().uptimeNanoseconds)
                        try? FileManager.default.removeItem(at: MangaStudioApp.scratch)
                        NSApp.terminate(nil)
                    }
                    return
                }
                window.isMovableByWindowBackground = false
                #if DEBUG
                    if ProcessInfo.processInfo.environment["MANGA_STUDIO_UI_CHECK"] == "1" {
                        DebugTour.start(window: window, studio: studio)
                    }
                #endif
            }
        )
        .onChange(of: studio.busy) { _, busy in
            delegate.connectedWindow?.standardWindowButton(.closeButton)?.isEnabled = busy == nil
        }
        .onChange(of: studio.dirty) { _, dirty in delegate.connectedWindow?.isDocumentEdited = dirty }
        .preferredColorScheme(appearance == "light" ? .light : (appearance == "dark" ? .dark : nil))
        .sheet(item: $studio.sheet) { sheet in
            Group {
                switch sheet {
                case .history(let p): HistoryView(studio: studio, project: p)
                case .upgradeLayout(let target): UpgradeLayoutSheet(studio: studio, target: target)
                case .reorder(let preview): ReorderSheet(studio: studio, preview: preview)
                case .settings(let pane): StudioSettings(studio: studio, pane: pane)
                case .export: ExportSheet(studio: studio)
                case .fonts: FontRepairSheet(studio: studio)
                case .crop: CropSheet(studio: studio)
                case .help: HelpSheet(studio: studio, about: false)
                case .about: HelpSheet(studio: studio, about: true)
                }
            }.studioButtons(.automatic)
        }
        .alert("漫格", isPresented: Binding(get: { studio.warning != nil }, set: { if !$0 { studio.warning = nil } })) {
            if let retry = studio.retryOpen {
                Button("重试") {
                    studio.warning = nil; retry()
                }
            }
            Button("知道了", role: .cancel) {
                studio.retryOpen = nil; studio.warning = nil
            }
        } message: {
            Text(studio.warning ?? "")
        }
    }
    private func fadeWorkspace() {
        guard !reduced, let layer = delegate.connectedWindow?.contentView?.layer else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.21
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(fade, forKey: "project-navigation")
    }
}

struct StudioCommands: Commands {
    let studio: Studio
    private var unavailable: Bool { studio.busy != nil || studio.sheet != nil || studio.introduction != nil }
    private func command(_ action: ShortcutAction, title: String? = nil) -> some View {
        let binding = studio.shortcuts[action]
        let title = title ?? action.title
        let label = binding?.menuShortcut == nil ? studio.shortcuts.help(action, title) : title
        return Button(label) {
            if action == .bubble, let editor = NSApp.keyWindow?.firstResponder as? StudioTextView,
               let event = NSApp.currentEvent, event.type == .keyDown,
               studio.formatBalloon(event, editor: editor) { return }
            studio.performShortcut(action)
        }
            .keyboardShortcut(binding?.menuShortcut).disabled(!studio.available(action))
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("关于漫格") { studio.sheet = .about }.disabled(unavailable)
            Button("检查更新…") {
                studio.showUpdateSettings(checkNow: true)
            }.disabled(unavailable || (studio.showingFilm && studio.filmSession?.panel != nil))
        }
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { studio.showSettings() }.keyboardShortcut(",").disabled(unavailable)
        }
        CommandGroup(replacing: .newItem) {
            command(.newProject)
            command(.open, title: "导入图片、视频或工程…")
            command(.home)
            command(.search)
        }
        CommandGroup(replacing: .saveItem) {
            command(.save)
            command(.export, title: "导出成品…")
            Button("制作漫画视频…") { studio.startFilm() }
                .disabled(!studio.editing || studio.showingFilm || studio.publication.isEmpty || unavailable)
            command(.archive, title: "导出工程文件…")
        }
        CommandGroup(replacing: .undoRedo) {
            Button("撤销" + studio.undoName) { studio.undo() }.keyboardShortcut("z").disabled(
                !studio.canUndo || unavailable)
            Button("重做" + studio.redoName) { studio.undo(true) }.keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!studio.canRedo || unavailable)
            Button("重做上次操作") { studio.undo(true) }.keyboardShortcut("y").disabled(!studio.canRedo || unavailable)
        }
        CommandGroup(after: .toolbar) { AppearanceMenu() }
        CommandMenu("页面") {
            command(.append, title: "批量添加图片…")
            Divider()
            command(.previous)
            command(.next)
            Divider()
            Button("复制当前页") { studio.duplicatePage(studio.currentPage.id) }
                .disabled(studio.showingFilm || studio.doc.isEmpty || unavailable)
            Button("导出当前页工程…") { studio.exportSinglePage(studio.currentPage.id) }.disabled(
                studio.doc.isEmpty || unavailable)
        }
        CommandMenu("画布") {
            ForEach(ShortcutAction.allCases.filter { $0.group == .tools }) { command($0) }
            Divider()
            ForEach(ShortcutAction.allCases.filter { $0.group == .canvas }) { command($0) }
            Divider()
            Menu("效果与版式") {
                ForEach(ShortcutAction.allCases.filter { $0.group == .effects }) { command($0) }
            }
            Menu("视频") {
                ForEach(ShortcutAction.allCases.filter { $0.group == .video }) { command($0) }
            }
        }
        CommandGroup(replacing: .help) {
            Button("键盘快捷键") { studio.sheet = .help }.keyboardShortcut("/").disabled(unavailable)
            Link("帮助与文档", destination: StudioRelease.help)
            Link("漫格源代码", destination: StudioRelease.homepage)
            Link("漫格发布记录", destination: StudioRelease.releases)
            Link("反馈问题", destination: StudioRelease.issues)
        }
    }
}

struct HelpSheet: View {
    let studio: Studio
    let about: Bool
    private var shortcuts: [(String, String)] {
        let wheel = BubbleWheelAction.allCases.compactMap { action -> (String, String)? in
            let modifier = studio.shortcuts[action]
            return modifier == .disabled ? nil : (action.title, modifier.label)
        }
        return wheel + ShortcutAction.allCases.compactMap { action in
            studio.shortcuts[action].map { (action.title, $0.label) }
        } + [
            ("撤销 / 重做", "⌘Z / ⇧⌘Z"), ("暂时关闭吸附", "按住 ⌥"), ("微调位置", "方向键"),
            ("复制图层 / 粘贴到当前页", "⌘C / ⌘V"), ("画布多选", "⇧ 单击"),
            ("图层增减 / 连选", "⌘ / ⇧ 单击"), ("退出组内编辑", "Esc"),
            ("下一处 / 上一处对白", "↩ / ⇧↩"), ("提交文字或对白", "⌘↩"),
            ("放弃对白草稿", "Esc"), ("移动底图", "⌥ 拖动"),
            ("编辑选中文字", "回车"), ("删除", "⌫"), ("逐帧移动", "← / →"),
            ("首帧 / 末帧", "Home / End"), ("设置", "⌘,"), ("查看快捷键", "⌘/"),
        ]
    }
    var body: some View {
        VStack(spacing: 20) {
            if about {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 88, height: 88)
                Text("漫格").font(.largeTitle.bold())
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                Text("漫画气泡编辑器 · macOS 版 " + version).foregroundStyle(.secondary)
                Text("基于 Speech Bubble Editor 4.6.0\n© 2026 Long Weekend Labs · GNU GPL v3").multilineTextAlignment(
                    .center)
                HStack {
                    Link("使用说明", destination: StudioRelease.help)
                    Link("源代码", destination: StudioRelease.homepage)
                    Link("反馈问题", destination: StudioRelease.issues)
                    Button("许可证") {
                        if let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil) {
                            NSWorkspace.shared.open(url)
                        }
                    }.studioButtons(.link)
                }
            } else {
                Text("键盘快捷键").font(.title2.bold())
                let items = shortcuts
                ScrollView {
                    LazyVGrid(columns: [.init(.flexible(), spacing: 32), .init(.flexible())], spacing: 12) {
                        ForEach(items.indices, id: \.self) { i in
                            HStack {
                                Text(items[i].0)
                                Spacer()
                                Text(items[i].1).font(.system(.body, design: .rounded).weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }.padding(.horizontal, 8)
                }.frame(height: 370)
                Button("自定义快捷键…") { studio.showSettings(.shortcuts) }.studioButtons(.link)
            }
            Button("完成") { studio.sheet = nil }.keyboardShortcut(.defaultAction)
        }.padding(28).frame(width: about ? 400 : 650)
    }
}
