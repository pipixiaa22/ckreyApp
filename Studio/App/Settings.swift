import AppKit
import SwiftUI

enum SettingsPane: String, CaseIterable {
    case projects = "项目存储", shortcuts = "快捷键", bubbles = "默认气泡", updates = "软件更新"

    var symbol: String {
        switch self {
        case .projects: "folder"
        case .shortcuts: "keyboard"
        case .bubbles: "bubble.left"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }
}

struct StudioSettings: View {
    let studio: Studio
    @State private var pane: SettingsPane
    @State private var bindings: Shortcuts
    @State private var bubbles: BubbleShelf
    @State private var location: Library.Location?
    @State private var storageError = ""
    @State private var group = ShortcutGroup.tools
    @State private var recording: ShortcutAction?
    @State private var conflict = ""
    @State private var confirmIntroduction = false

    private var hasPendingSettings: Bool {
        location != nil || bindings != studio.shortcuts || bubbles != studio.bubbleShelf
    }

    init(studio: Studio, pane: SettingsPane) {
        self.studio = studio
        _pane = State(initialValue: pane)
        _bindings = State(initialValue: studio.shortcuts)
        _bubbles = State(initialValue: studio.bubbleShelf)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 8) {
                    Text(pane.rawValue).font(.title2.bold())
                    if pane == .shortcuts {
                        Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                        Text(group.rawValue).font(.headline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if pane == .bubbles && !bubbles.slots.isEmpty {
                        Menu("使用常用样式") {
                            ForEach(bubbles.slots) { slot in
                                Button { bubbles.defaultID = slot.id } label: {
                                    if slot.id == bubbles.defaultID { Label(slot.name, systemImage: "checkmark") }
                                    else { Text(slot.name) }
                                }
                            }
                        }.fixedSize()
                    }
                }.frame(height: 28)
                ZStack(alignment: .topLeading) {
                    switch pane {
                    case .projects: ScrollView { storage.padding(.trailing, 4) }.studioScrollFade()
                    case .shortcuts: shortcutControls
                    case .updates:
                        UpdateSettings(updates: studio.updates, onRestart: restartForUpdate)
                    case .bubbles: BubbleSettings(studio: studio, shelf: $bubbles)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .studioReveal(on: pane, x: 9)
                Divider()
                HStack {
                    if pane == .shortcuts {
                        Button("恢复全部默认") {
                            bindings = Shortcuts()
                            stopRecording()
                        }.disabled(bindings == Shortcuts())
                    } else if pane == .bubbles {
                        Button("恢复默认气泡") { bubbles.setCreation(BubbleCreation()) }
                            .disabled(!bubbles.hasDefault)
                    }
                    if pane == .updates && !hasPendingSettings {
                        Text("更新选项立即生效").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("完成") { studio.sheet = nil }.keyboardShortcut(.defaultAction)
                            .onExitCommand { studio.sheet = nil }
                    } else {
                        Spacer()
                        Button("取消") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
                        Button("保存设置") { studio.applySettings(bindings, location: location, bubbles: bubbles) }
                            .keyboardShortcut(.defaultAction).disabled(recording != nil)
                    }
                }
            }.padding(.horizontal, 24).padding(.vertical, 20)
        }
        .frame(width: 736, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog("放弃尚未保存的设置并开始新手引导？", isPresented: $confirmIntroduction, titleVisibility: .visible) {
            Button("放弃更改并开始", role: .destructive, action: startIntroduction)
            Button("返回设置", role: .cancel) {}
        }
        .onChange(of: pane) { _, _ in stopRecording() }
        .onChange(of: group) { _, _ in stopRecording() }
        .background {
            if recording != nil { ShortcutCapture(receive: receive).frame(width: 0, height: 0) }
        }
    }

    private func startIntroduction() {
        studio.sheet = nil
        studio.introduction = StudioIntroduction()
    }

    private func restartForUpdate() {
        guard case .settings = studio.sheet, pane == .updates, studio.busy == nil,
              studio.filmSession?.running != true else { return }
        if hasPendingSettings {
            let alert = NSAlert()
            alert.messageText = "请先处理未保存的设置"
            alert.informativeText = "保存或取消本次设置后，再打开软件更新，点击「查看更新」后重新启动。"
            alert.runModal()
            return
        }
        studio.sheet = nil
        Task { @MainActor in
            for _ in 0..<100 where NSApp.mainWindow?.attachedSheet != nil {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard studio.sheet == nil, studio.busy == nil, NSApp.mainWindow?.attachedSheet == nil,
                  studio.updates.progress == .ready else { studio.updates.restartCancelled(); return }
            studio.updates.requestRestart()
            // Leave the main-actor job before AppKit starts its termination
            // loop. Otherwise the async save and installation cannot resume.
            RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("设置").font(.title2.bold()).padding(.horizontal, 10).frame(height: 28).padding(.bottom, 14)
            ForEach(SettingsPane.allCases, id: \.self) { item in
                let active = item == pane
                Button {
                    pane = item
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.symbol).frame(width: 19)
                        Text(item.rawValue).fontWeight(.medium)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).frame(height: 34)
                    .foregroundStyle(active ? Color.white : .primary)
                    .background(active ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.97, hover: active ? .prominent : .segment))
                .studioNavigationFocus(onAccent: active)
                .accessibilityAddTraits(active ? .isSelected : [])
                .studioAnimation(value: active)
            }
            if pane == .shortcuts {
                ForEach(ShortcutGroup.allCases, id: \.self) { category in
                    let active = category == group
                    Button {
                        group = category
                    } label: {
                        Text(category.rawValue).font(.callout.weight(active ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                            .padding(.leading, 10)
                            .foregroundStyle(active ? Color.accentColor : Color.primary.opacity(0.82))
                            .background(active ? Color.accentColor.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle(scale: 0.97, hover: .segment))
                    .studioNavigationFocus()
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .studioAnimation(value: active)
                    .padding(.leading, 28)
                }
            }
            Spacer()
            Button {
                stopRecording()
                if hasPendingSettings { confirmIntroduction = true } else { startIntroduction() }
            } label: {
                Label("新手引导", systemImage: "book.pages").fontWeight(.medium)
                    .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.97, hover: .segment))
            .studioNavigationFocus()
            .help("重新查看漫格的布局与基本操作")
        }
        .padding(.horizontal, 12).padding(.vertical, 20).frame(width: 178)
        .background(.bar)
        .studioAnimation(StudioMotion.change, value: pane)
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 18) {
            StorageUsageView(studio: studio, library: studio.library, storage: studio.storage).id(studio.library.root)
            Label("项目文件位置", systemImage: "folder").font(.headline)
            Text("新建项目、自动保存、素材和版本历史都保存在项目库中。成品图片和视频的保存位置在导出时单独设置。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                Text(location == nil ? "当前项目库" : "保存设置后使用").font(.callout).foregroundStyle(.secondary)
                Text((location?.root ?? studio.library.root).path)
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(3).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    if location != nil {
                        Button("撤销选择") { location = nil; storageError = "" }
                    } else if studio.library.root.path != Library.standardRoot.path {
                        Button("恢复默认位置") { selectLocation(Library.standardRoot) }
                    }
                    Spacer()
                    Button("在访达中显示") { NSWorkspace.shared.open(studio.library.root) }
                        .disabled(location != nil)
                    Button("选择文件夹…", action: chooseLocation)
                }
            }
            .studioPanel(padding: 16)
            if let location {
                Label(location.existing ? "切换到已有项目库" : "复制当前的 \(studio.projects.count) 个项目",
                    systemImage: location.existing ? "arrow.left.arrow.right" : "doc.on.doc")
                    .font(.headline).foregroundStyle(Color.accentColor)
                Text(location.existing
                     ? "将直接打开该位置的项目和历史。当前库保留在原处，两个库不会合并。"
                     : "会复制当前库的项目、文件夹、历史和素材。核对完成后才会启用新位置，原库保留在原处。")
                    .fixedSize(horizontal: false, vertical: true)
                if studio.editing { Text("切换前会保存当前作品并返回项目库。").foregroundStyle(.secondary) }
            } else {
                Text("选择空文件夹可复制当前库。选择已有的漫格项目库可直接切换。若所选目录已有其他文件，会使用其中的“漫格项目库”子目录。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !storageError.isEmpty { Text(storageError).foregroundStyle(.red) }
        }
    }

    private func chooseLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择位置"
        panel.message = "选择空文件夹来复制当前库，或选择一个已有的漫格项目库。"
        if panel.runModal() == .OK, let url = panel.url { selectLocation(url) }
    }

    private func selectLocation(_ url: URL) {
        do {
            let next = try studio.library.location(for: url)
            location = next.root.path == studio.library.root.resolvingSymlinksInPath().path ? nil : next
            storageError = ""
        } catch {
            location = nil
            storageError = error.localizedDescription
        }
    }

    private var shortcutControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("点击右侧按键后按下新组合。Esc 取消录入，⌫ 清除绑定。")
                .foregroundStyle(.secondary).font(.callout)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(ShortcutAction.allCases.filter { $0.group == group }) { action in
                        shortcutRow(action)
                        if action == .bubble {
                            ForEach(BubbleWheelAction.allCases, id: \.self) { wheel in
                                wheelRow(wheel)
                            }
                        }
                    }
                }.padding(.horizontal, 4).padding(.vertical, 2)
            }.studioScrollFade().id(group)
            Text(conflict.isEmpty
                ? (group == .file ? "项目与页面命令需要带 ⌘ 或 ⌃。" : "单键仅在画布上生效，编辑文字时可正常输入。")
                : conflict)
                .font(.callout).foregroundStyle(conflict.isEmpty ? Color.secondary : Color.red)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        }.studioReveal(on: group, y: 5)
    }

    private func wheelRow(_ action: BubbleWheelAction) -> some View {
        let current = bindings[action]
        return HStack(spacing: 10) {
            Text(action.title)
            Spacer()
            Picker(action.title, selection: Binding(get: { bindings[action] }, set: {
                stopRecording()
                bindings.setWheel($0, for: action)
            })) {
                ForEach(WheelModifier.allCases, id: \.self) { modifier in
                    Text(modifier.label).tag(modifier)
                }
            }.labelsHidden().frame(width: 128)
            Button { stopRecording(); bindings.setWheel(.disabled, for: action) } label: { Image(systemName: "xmark.circle") }
                .disabled(current == .disabled).help("清除快捷键")
            Button { stopRecording(); bindings.setWheel(action.standard, for: action) } label: {
                Image(systemName: "arrow.counterclockwise")
            }.disabled(current == action.standard).help("恢复此项默认快捷键")
        }
        .frame(height: 34).padding(.horizontal, 3)
        .studioButtons(.borderless)
        .help("单选可编辑气泡后，在画布上滚动。选用另一项的组合时会互换。")
    }

    private func shortcutRow(_ action: ShortcutAction) -> some View {
        let active = action == recording
        let key = bindings[action]?.label ?? "未设置"
        return HStack(spacing: 10) {
            Text(action.title)
            Spacer()
            Button {
                stopRecording()
                if !active { recording = action }
            } label: {
                Text(active ? "请按下快捷键…" : key)
                    .font(.system(.callout, design: .rounded).weight(.medium))
                    .foregroundStyle(active ? Color.accentColor : (bindings[action] == nil ? .secondary : .primary))
                    .frame(width: 128, height: 26)
                    .background(active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.065),
                        in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(
                        active ? Color.accentColor : Color.primary.opacity(0.10)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.97))
            .accessibilityLabel("修改" + action.title + "快捷键").accessibilityValue(active ? "录入中" : key)
            Button { assign(nil, to: action) } label: { Image(systemName: "xmark.circle") }
                .disabled(bindings[action] == nil).help("清除快捷键")
            Button { assign(action.initial, to: action) } label: { Image(systemName: "arrow.counterclockwise") }
                .disabled(bindings[action] == action.initial).help("恢复此项默认快捷键")
        }
        .frame(height: 34).padding(.horizontal, 3)
        .studioButtons(.borderless)
    }

    private func stopRecording() {
        recording = nil
        conflict = ""
    }

    private func assign(_ chord: KeyChord?, to action: ShortcutAction) {
        do {
            try bindings.set(chord, for: action)
            stopRecording()
        } catch {
            conflict = error.localizedDescription
        }
    }

    private func receive(_ event: NSEvent) {
        guard let recording else { return }
        switch event.keyCode {
        case 53: stopRecording()
        case 51, 117: assign(nil, to: recording)
        default:
            guard let chord = KeyChord(event) else {
                conflict = "请使用字母、数字、标点、空格或功能键。"
                return
            }
            assign(chord, to: recording)
        }
    }
}

// Listen only inside this sheet while a keycap is armed. Consume the event
// before the system menu sees it, so recording a command never executes it.
private struct ShortcutCapture: NSViewRepresentable {
    let receive: (NSEvent) -> Void
    final class CaptureView: NSView {
        var token: Any?
        var receive: ((NSEvent) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                if !event.isARepeat { self.receive?(event) }
                return nil
            }
        }
        func stop() {
            if let token { NSEvent.removeMonitor(token) }
            token = nil
        }
    }
    func makeNSView(context: Context) -> CaptureView { CaptureView() }
    func updateNSView(_ view: CaptureView, context: Context) { view.receive = receive }
    static func dismantleNSView(_ view: CaptureView, coordinator: ()) { view.stop() }
}
