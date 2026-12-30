import SwiftUI

struct EditorNotices: View {
    @ObservedObject var studio: Studio
    @ObservedObject private var fonts = FontCatalog.shared
    @State private var missing = [FontUse]()
    private struct Scan: Equatable {
        let revision: UInt64
        let catalog: Int
    }
    var body: some View {
        VStack(spacing: 0) {
            if let id = studio.blockedHistoryPage,
                let index = studio.publication.pages.firstIndex(where: { $0.id == id })
            {
                HStack {
                    Label(studio.status, systemImage: "arrow.uturn.backward.circle")
                    Spacer()
                    Button("前往第 \(index + 1) 页") {
                        studio.blockedHistoryPage = nil
                        studio.goToPage(index)
                    }
                    Button {
                        studio.blockedHistoryPage = nil
                    } label: {
                        Image(systemName: "xmark")
                    }.buttonStyle(.plain)
                }.padding(.horizontal, 16).frame(height: 38).background(.bar)
                Divider()
            }
            if !missing.isEmpty {
                let count = Set(missing.map(\.name)).count
                let pages = Set(missing.map(\.id.page)).count
                HStack(spacing: 10) {
                    Image(systemName: "textformat.alt").foregroundStyle(.orange)
                    Text("缺少 \(count) 种字体，涉及 \(pages) 页、\(missing.count) 个文本对象")
                    Text("临时使用苹方显示").foregroundStyle(.secondary)
                    Spacer()
                    Button("处理字体…") {
                        studio.canvas?.focus()
                        studio.canvas?.finishText()
                        studio.sheet = .fonts
                    }.controlSize(.small)
                }.font(.callout).padding(.horizontal, 16).frame(height: 37)
                    .background(Color.orange.opacity(0.08))
                Divider()
            }
        }
        .task(id: Scan(revision: studio.revision, catalog: fonts.version)) {
            guard fonts.inventory.ready else { return }
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let book = studio.publication, inventory = fonts.inventory
            let items = await Task.detached(priority: .utility) { book.missingFonts(in: inventory) }.value
            if !Task.isCancelled && items != missing { missing = items }
        }
        .onChange(of: fonts.version) { _, _ in
            studio.canvas?.cachedBackground = nil
            studio.canvas?.needsDisplay = true
        }
    }
}

struct FontRepairSheet: View {
    @ObservedObject var studio: Studio
    @ObservedObject private var catalog = FontCatalog.shared
    @State private var currentPageOnly = false
    @State private var enabled = Set<String>()
    @State private var replacements = [String: String]()
    @State private var error = ""
    @State private var checking = false
    @State private var revision: UInt64

    init(studio: Studio) {
        self.studio = studio
        _revision = State(initialValue: studio.revision)
    }
    private var scope: UUID? { currentPageOnly ? studio.currentPage.id : nil }
    private var uses: [FontUse] { studio.publication.missingFonts(in: catalog.inventory, pageID: scope) }
    var body: some View {
        let missing = uses
        let grouped = Dictionary(grouping: missing, by: \.name)
        let total = missing.filter { !$0.locked && enabled.contains($0.name) }.count
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("处理缺失字体").font(.title2.bold())
                Spacer()
                Picker("范围", selection: $currentPageOnly) {
                    Text("当前页").tag(true)
                    Text("整个项目").tag(false)
                }.pickerStyle(.segmented).frame(width: 210)
            }
            Text("勾选要替换的字体。隐藏对象一并处理，锁定对象跳过。文字内容、字号、样式和气泡尺寸保持不变。")
                .foregroundStyle(.secondary).font(.callout)
            if missing.isEmpty {
                ContentUnavailableView("没有缺失字体", systemImage: "checkmark.circle")
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(grouped.keys.sorted(), id: \.self) { name in
                            if let items = grouped[name] { row(name, items: items) }
                        }
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Text("将修改 \(total) 个文本对象").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("取消") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(checking ? "检查中…" : "确认替换") { confirm(missing) }
                    .keyboardShortcut(.defaultAction).disabled(total == 0)
            }
        }
        .disabled(checking)
        .padding(22).frame(width: 702, height: 538)
    }

    private func row(_ name: String, items: [FontUse]) -> some View {
        let locked = items.filter(\.locked).count
        let hidden = items.filter(\.hidden).count
        let replacement = replacements[name] ?? FontInventory.fallback
        let pages = Set(items.map(\.pageNumber)).sorted().map(String.init).joined(separator: "、")
        let first = items.first?.balloon.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let example = first.isEmpty ? "今夜，路灯亮了。" : first
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle(
                    name,
                    isOn: Binding(
                        get: { enabled.contains(name) },
                        set: { selected in
                            if selected { enabled.insert(name) } else { enabled.remove(name) }
                        })
                ).font(.headline).disabled(locked == items.count)
                Spacer()
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Picker("替代字体", selection: Binding(get: { replacement }, set: { replacements[name] = $0 })) {
                    ForEach(catalog.families, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 235)
            }
            HStack(spacing: 15) {
                sample("当前回退", text: example, name: FontInventory.fallback)
                sample("替换后", text: example, name: replacement)
            }
            Text("第 \(pages) 页 · 共 \(items.count) 处 · 隐藏 \(hidden) · 锁定跳过 \(locked)")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            OverflowDifference(items: items, replacement: replacement)
        }
        .padding(14).background(.quaternary.opacity(0.47), in: RoundedRectangle(cornerRadius: 10))
    }

    private func sample(_ title: String, text: String, name: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.custom(name, size: 18)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func confirm(_ items: [FontUse]) {
        guard let id = studio.project?.id else { return }
        let choices = Dictionary(
            uniqueKeysWithValues: Set(items.map(\.name)).intersection(enabled).map {
                ($0, replacements[$0] ?? FontInventory.fallback)
            })
        let plan = FontRepair(project: id, revision: revision, scope: scope, choices: choices, expected: items)
        checking = true
        Task {
            defer { checking = false }
            let current = await Task.detached(priority: .userInitiated) { FontInventory.read() }.value
            guard case .fonts = studio.sheet else { return }
            if current != catalog.inventory { catalog.install(current) }
            do { try studio.repairFonts(plan, inventory: current) } catch { self.error = error.localizedDescription }
        }
    }
}

private struct OverflowDifference: View {
    let items: [FontUse]
    let replacement: String
    @State private var count: Int?
    var body: some View {
        Text(count.map { "新增溢出 \($0) 处" } ?? "正在检查文字适配…")
            .font(.caption).foregroundStyle((count ?? 0) > 0 ? Color.orange : .secondary)
            .task(id: replacement) {
                count = nil
                let value = await Task.detached(priority: .utility) {
                    items.filter { item in
                        !item.locked && item.balloon.overflowingLobes.isEmpty
                            && !item.replacing(with: replacement).overflowingLobes.isEmpty
                    }.count
                }.value
                if !Task.isCancelled { count = value }
            }
    }
}
