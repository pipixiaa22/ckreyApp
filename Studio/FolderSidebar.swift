import SwiftUI

// A project card is an in-window move, independent of file drops from Finder.
// Only the floating label observes pointer motion. Rows observe the destination.
@MainActor @Observable final class ProjectDrag {
    // Sidebar List rows are hosted by AppKit. A named coordinate space
    // doesn't cross that boundary reliably. Use window coordinates throughout.
    @ObservationIgnored var targets = [ProjectFilter: CGRect]()
    @ObservationIgnored var viewport = CGRect.zero
    private(set) var destination: ProjectFilter?
    private(set) var item: Project?
    private(set) var location = CGPoint.zero

    func update(_ project: Project, at point: CGPoint) {
        if item?.id != project.id { item = project }
        location = point
        let target = destination(for: project, at: point)
        if destination != target { destination = target }
    }

    func destination(for project: Project, at point: CGPoint) -> ProjectFilter? {
        guard viewport.contains(point) else { return nil }
        let original = project.folder.map(ProjectFilter.folder) ?? .unfiled
        return targets.first { key, rect in key != original && rect.contains(point) }?.key
    }

    func finish(_ project: Project, at point: CGPoint, studio: Studio) {
        defer { cancel() }
        switch destination(for: project, at: point) {
        case .folder(let id): studio.moveProject(project, to: id)
        case .unfiled: studio.moveProject(project, to: nil)
        default: break
        }
    }

    func cancel() {
        item = nil
        destination = nil
    }
}

struct ProjectDragLabel: View {
    let drag: ProjectDrag
    var body: some View {
        if let project = drag.item {
            let valid = drag.destination != nil
            GeometryReader { box in
                let point = drag.location - box.frame(in: .global).origin
                Label(project.name, systemImage: valid ? "folder.badge.plus" : "doc.on.doc")
                    .lineLimit(1).truncationMode(.middle).font(.callout.weight(.medium))
                    .foregroundStyle(valid ? Color.accentColor : .primary)
                    .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: 216, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(valid ? 0.65 : 0.18)))
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                    .offset(x: point.x + 14, y: point.y + 12)
            }
            .accessibilityHidden(true).allowsHitTesting(false)
        }
    }
}

struct FolderSidebar: View {
    let studio: Studio
    let catalog: LibraryCatalog
    let drag: ProjectDrag
    @State private var collapsed: Set<Int64> = []

    private var visible: [Folder] {
        catalog.folders.filter { collapsed.isDisjoint(with: $0.ancestors) }
    }

    var body: some View {
        let counts = catalog.projects.reduce(into: [Int64: Int]()) { counts, item in
            if let folder = item.folder { counts[folder, default: 0] += 1 }
        }
        let hierarchical = catalog.folders.contains(where: \.hasChildren)
        ScrollViewReader { proxy in
            List(selection: Binding(get: { catalog.filter }, set: { studio.filter = $0 })) {
                Section("项目库") {
                    Label("全部项目", systemImage: "square.grid.2x2").tag(ProjectFilter.all)
                        .badge(catalog.projects.count)
                    Label("最近编辑", systemImage: "clock").tag(ProjectFilter.recent)
                    Label("未分类", systemImage: "tray")
                        .frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
                        .modifier(FolderTarget(key: .unfiled, drag: drag))
                        .tag(ProjectFilter.unfiled)
                }
                Section("文件夹") {
                    ForEach(visible) { folder in
                        FolderRow(studio: studio, folder: folder, count: counts[folder.id, default: 0],
                            hierarchical: hierarchical, selected: catalog.filter == .folder(folder.id), collapsed: $collapsed)
                            .modifier(FolderTarget(key: .folder(folder.id), drag: drag))
                            .tag(ProjectFilter.folder(folder.id))
                    }
                    Button { studio.newFolder() } label: {
                        Label("新建文件夹", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 26)
                            .contentShape(Rectangle())
                    }.buttonStyle(PressStyle(scale: 0.97)).foregroundStyle(.secondary)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                drag.viewport = $0
            }
            .onChange(of: studio.currentFolder) { _, id in
                guard let id, let folder = catalog.folders.first(where: { $0.id == id }) else { return }
                collapsed.subtract(folder.ancestors)
                proxy.scrollTo(id)
            }
            .onChange(of: catalog.folders) { _, folders in
                collapsed.formIntersection(folders.map(\.id))
            }
            .task(id: drag.destination) {
                // Pause over a closed folder to expose its children while moving.
                guard case .folder(let id) = drag.destination, collapsed.contains(id) else { return }
                try? await Task.sleep(for: .milliseconds(480))
                if !Task.isCancelled, drag.destination == .folder(id) { collapsed.remove(id) }
            }
        }
    }
}

private struct FolderTarget: ViewModifier {
    let key: ProjectFilter
    let drag: ProjectDrag

    func body(content: Content) -> some View {
        let active = drag.destination == key
        content
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.accentColor.opacity(active ? 0.17 : 0))
                    .strokeBorder(Color.accentColor.opacity(active ? 0.9 : 0), lineWidth: 1.5)
                    .padding(.horizontal, -5).padding(.vertical, -2)
                    .allowsHitTesting(false)
            }
            .studioAnimation(value: active)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                drag.targets[key] = $0.insetBy(dx: -6, dy: -2)
            }
            .onDisappear { drag.targets.removeValue(forKey: key) }
    }
}

private struct FolderRow: View {
    let studio: Studio
    let folder: Folder
    let count: Int
    let hierarchical: Bool
    let selected: Bool
    @Binding var collapsed: Set<Int64>
    @State private var hover = false

    var body: some View {
        let closed = collapsed.contains(folder.id)
        HStack(spacing: 4) {
            if folder.hasChildren {
                Button {
                    if closed {
                        collapsed.remove(folder.id)
                    } else {
                        if studio.folders.first(where: { $0.id == studio.currentFolder })?.ancestors.contains(folder.id) == true {
                            studio.filter = .folder(folder.id)
                        }
                        collapsed.insert(folder.id)
                    }
                } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(closed ? 0 : 90)).studioAnimation(StudioMotion.slide, value: closed)
                        .frame(width: 15, height: 22).contentShape(Rectangle())
                }.buttonStyle(PressStyle(scale: 0.88)).accessibilityLabel(closed ? "展开子文件夹" : "收起子文件夹")
            } else if hierarchical {
                Color.clear.frame(width: 15, height: 1).accessibilityHidden(true)
            }
            Image(systemName: selected ? "folder.fill" : "folder")
                .foregroundStyle(selected ? Color.white : Color.accentColor)
                .accessibilityHidden(true)
            Text(folder.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if hover || selected {
                Button { studio.newFolder(in: folder) } label: {
                    Image(systemName: "plus").font(.system(size: 12, weight: .medium))
                        .frame(width: 21, height: 22).contentShape(Rectangle())
                }.buttonStyle(PressStyle(scale: 0.86, hover: selected ? .prominent : .tile(5)))
                    .help("在“\(folder.name)”下新建子文件夹").accessibilityLabel("新建子文件夹")
            } else if count > 0 {
                Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, min(66, CGFloat(folder.ancestors.count) * 13))
        .frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(hover && !selected ? 0.055 : 0)))
        .onHover { hover = $0 }
        .studioAnimation(value: hover)
        .help(folder.path)
        .contextMenu {
            Button("新建子文件夹…") { studio.newFolder(in: folder) }
            Button("重命名…") {
                if let name = studio.prompt("重命名文件夹", initial: folder.name) {
                    studio.perform { try studio.library.renameFolder(folder.id, name) }
                }
            }
            Button("移除文件夹", role: .destructive) {
                let detail = folder.hasChildren
                    ? "直属项目将移到「未分类」，子文件夹及其中的项目会保留并上移一级。同名文件夹会自动添加编号。"
                    : "其中的项目将移至「未分类」。"
                if studio.confirm("移除“\(folder.name)”？", detail, action: "移除") {
                    studio.perform {
                        try studio.library.removeFolder(folder.id)
                        if selected { studio.filter = folder.parent.map(ProjectFilter.folder) ?? .all }
                    }
                }
            }
        }
    }
}
