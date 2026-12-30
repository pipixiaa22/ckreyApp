import SwiftUI

// Keep navigation and the primary action in stable slots. The title never
// inherits the library sidebar's width as a temporary leading inset.
struct StudioToolbar: ToolbarContent {
    @ObservedObject var studio: Studio

    var body: some ToolbarContent {
        if studio.showingFilm, let work = studio.filmSession {
            ToolbarItem(placement: .navigation) {
                Button { studio.returnToComic() } label: {
                    Label("返回漫画", systemImage: "chevron.backward").labelStyle(.titleAndIcon)
                }.studioButtons(.automatic)
            }
            ToolbarItem(placement: .principal) {
                Text((studio.project?.name ?? "") + " · 视频草稿").font(.headline).lineLimit(1)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { studio.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .studioButtons(.automatic).disabled(!studio.canUndo).help("撤销" + studio.undoName)
                Button { studio.undo(true) } label: { Image(systemName: "arrow.uturn.forward") }
                    .studioButtons(.automatic).disabled(!studio.canRedo).help("重做" + studio.redoName)
                Button("保存草稿") { work.save() }.studioButtons(.automatic)
                Button("预览全片") { if let plan = work.plan { work.player.play(0..<plan.duration) } }
                    .studioButtons(.automatic)
                Button("导出…") { work.panel = .export }.studioButtons(.borderedProminent)
            }
        } else {
            ToolbarItem(placement: .navigation) { ProjectNavigationButtons(studio: studio) }
            ProjectTools(studio: studio)
            ToolbarItem(placement: .primaryAction) { PrimaryButton(studio: studio) }
            if studio.editing { ToolbarItem(placement: .primaryAction) { ProjectMenu(studio: studio) } }
        }
    }
}

private struct ProjectNavigationButtons: View {
    @ObservedObject var studio: Studio
    @AppStorage("library-sidebar-visible") private var showSidebar = true

    var body: some View {
        HStack(spacing: 2) {
            if studio.editing {
                Button { studio.performShortcut(.home) } label: {
                    Label("项目库", systemImage: "chevron.backward").labelStyle(.titleAndIcon)
                }
                .studioButtons(.automatic).help(studio.shortcuts.help(.home))
                .studioNavigationFocus()
                Button { if studio.busy == nil { studio.renameCurrent() } } label: {
                    HStack(spacing: 6) {
                        Text(studio.project?.name ?? "").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 190)
                        Image(systemName: "pencil").font(.callout).foregroundStyle(.secondary)
                    }
                }.studioButtons(.automatic).help("重命名项目")
                .studioNavigationFocus()
            } else {
                Button { showSidebar.toggle() } label: {
                    Label(showSidebar ? "隐藏边栏" : "显示边栏", systemImage: "sidebar.left").labelStyle(.iconOnly)
                }
                .studioButtons(.automatic).help(showSidebar ? "隐藏边栏" : "显示边栏")
                .studioNavigationFocus()
                Text("漫格").font(.headline)
            }
        }
        .fixedSize()
        .allowsHitTesting(studio.busy == nil)
    }
}

// Each editor action gets an NSToolbarItem. Grouping icon-only buttons
// inside one item makes AppKit reuse its first label for every action.
private struct ProjectTools: ToolbarContent {
    @ObservedObject var studio: Studio

    var body: some ToolbarContent {
        if studio.editing {
            ToolbarItemGroup {
                Button { studio.undo() } label: {
                    Label("撤销", systemImage: "arrow.uturn.backward")
                }
                .studioButtons(.automatic).disabled(!studio.canUndo || studio.busy != nil).help(
                    "撤销" + studio.undoName + "  ⌘Z")
                Button { studio.undo(true) } label: {
                    Label("重做", systemImage: "arrow.uturn.forward")
                }
                .studioButtons(.automatic).disabled(!studio.canRedo || studio.busy != nil).help(
                    "重做" + studio.redoName + "  ⇧⌘Z")
                Button { studio.performShortcut(.append) } label: {
                    Label("添加图片", systemImage: "photo.badge.plus").labelStyle(.titleAndIcon)
                }
                .studioButtons(.automatic).help(studio.shortcuts.help(.append, "批量添加图片，每张图独立一页"))
                Button { studio.performShortcut(.open) } label: {
                    Label("打开素材", systemImage: "folder")
                }
                .studioButtons(.automatic).help(studio.shortcuts.help(.open, "导入图片、视频或工程"))
                Button { studio.performShortcut(.save) } label: {
                    Label("保存", systemImage: "square.and.arrow.down")
                }
                .studioButtons(.automatic).disabled(studio.publication.isEmpty).help(studio.shortcuts.help(.save))
                Button {
                    studio.canvas?.focus()
                    if studio.showInspector && studio.showDialogue {
                        studio.showDialogue = false
                    } else {
                        studio.showInspector = true; studio.showDialogue = true
                    }
                } label: {
                    Label("对白", systemImage: studio.showInspector && studio.showDialogue ? "text.bubble.fill" : "text.bubble")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(studio.showInspector && studio.showDialogue ? Color.accentColor : .primary)
                        .accessibilityAddTraits(studio.showInspector && studio.showDialogue ? .isSelected : [])
                }.studioButtons(.automatic).help(studio.shortcuts.help(.search, "全文对白"))
                Button { studio.startFilm() } label: {
                    Label("做视频", systemImage: "film.stack").labelStyle(.titleAndIcon)
                }.disabled(studio.publication.isEmpty).help("为漫画添加配音与转场")
                Button {
                    if studio.showDialogue {
                        studio.showDialogue = false; studio.showInspector = true
                    } else {
                        studio.showInspector.toggle()
                    }
                } label: {
                    Label("属性栏", systemImage: "sidebar.right")
                        .foregroundStyle(studio.showInspector && !studio.showDialogue ? Color.accentColor : .primary)
                        .accessibilityAddTraits(studio.showInspector && !studio.showDialogue ? .isSelected : [])
                }
                .studioButtons(.automatic).help("显示或隐藏属性栏")
            }
        } else {
            ToolbarItem(placement: .automatic) { LibrarySearch(studio: studio) }
            ToolbarItem {
                Button { if studio.busy == nil { studio.pick(projectOnly: true) } } label: {
                    Label("导入工程", systemImage: "square.and.arrow.down")
                }
                .studioButtons(.automatic).help("打开工程文件")
            }
        }
    }
}

private struct PrimaryButton: View {
    @ObservedObject var studio: Studio

    var body: some View {
        Button {
            studio.performShortcut(studio.editing ? .export : .newProject)
        } label: {
            Label(studio.editing ? "导出" : "新建项目", systemImage: studio.editing ? "square.and.arrow.up" : "plus")
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderedProminent).studioHover(.prominent)
        .disabled(studio.editing && studio.doc.isEmpty).allowsHitTesting(studio.busy == nil)
        .help(studio.shortcuts.help(studio.editing ? .export : .newProject))
    }
}

private struct ProjectMenu: View {
    @ObservedObject var studio: Studio

    var body: some View {
        Menu {
            if studio.publication.film != nil {
                Label("v4 工程 · 含视频草稿", systemImage: "film")
                Button("导出仅漫画副本…") { studio.exportComicOnly() }
                Button("导出此页工程与配音…") { studio.exportSinglePage(studio.currentPage.id, withVoice: true) }
                Divider()
            }
            if studio.publication.wireFormat == 3 {
                Label("v3 工程 · 需要漫格 1.4 或更新版本", systemImage: "info.circle")
                Divider()
            }
            Button("新建项目") { studio.newProject() }
            Button("导出工程文件…") { studio.exportProject() }.disabled(studio.publication.isEmpty)
            Button("打开工程文件…") { studio.pick(projectOnly: true) }
            Divider()
            Button("设置…") { studio.showSettings() }
            AppearanceMenu()
            Button("键盘快捷键") { studio.sheet = .help }
            Button("关于漫格") { studio.sheet = .about }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuIndicator(.hidden).studioHover().allowsHitTesting(studio.busy == nil)
    }
}

private struct LibrarySearch: View {
    @ObservedObject var studio: Studio
    @FocusState private var searchFocus: Bool
    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索项目", text: $studio.search).textFieldStyle(.plain).focused($searchFocus)
                .help(studio.shortcuts.help(.search)).frame(width: 154)
            if !studio.search.isEmpty {
                Button {
                    studio.search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }.buttonStyle(PressStyle(scale: 0.85))
            }
        }.padding(.horizontal, 8)
        .onChange(of: studio.quickSearch) { _, _ in searchFocus = true }
    }
}
