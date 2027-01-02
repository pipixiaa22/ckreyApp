import SwiftUI

extension Publication {
    func orderedForExport(_ order: [UUID]?) throws -> Publication {
        guard let order else { return self }
        guard order.count == pages.count else { throw StudioError("页数已变化，请重新选择导出顺序。") }
        return Publication(pages: try pagesForExport(ids: order))
    }
}

/// The sheet owns a draft. Cancellation cannot change either the export plan
/// or the publication, including when all pages were deselected.
struct ExportOrderSheet: View {
    let studio: Studio
    let original: Publication
    let apply: (ExportPlan) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ExportPlan
    private let byID: [UUID: PublicationPage]
    private let numbers: [UUID: Int]

    init(studio: Studio, plan: ExportPlan, apply: @escaping (ExportPlan) -> Void) {
        self.studio = studio
        original = studio.publication
        self.apply = apply
        _draft = State(initialValue: plan)
        byID = Dictionary(uniqueKeysWithValues: studio.publication.pages.map { ($0.id, $0) })
        numbers = studio.publication.pageNumbers
    }
    var body: some View {
        let ids = draft.orderedIDs
        let selected = Set(ids)
        VStack(spacing: 14) {
            HStack {
                Text("指定页面与顺序").font(.title2.bold())
                Spacer()
                Button("全选") { draft.replace(original.pages.map(\.id)) }
                Button("清空") { draft.replace([]) }.disabled(ids.isEmpty)
            }
            HStack(spacing: 14) {
                VStack(alignment: .leading) {
                    Text("勾选页面").font(.headline)
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                            ForEach(original.pages) { page in
                                let checked = selected.contains(page.id)
                                Button {
                                    draft.toggle(page.id)
                                } label: {
                                    VStack(spacing: 4) {
                                        PageThumbnail(page: page, studio: studio).frame(maxWidth: .infinity)
                                            .frame(height: 76).padding(3)
                                            .background(
                                                checked ? Color.accentColor.opacity(0.11) : .primary.opacity(0.05),
                                                in: RoundedRectangle(cornerRadius: 7)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7)
                                                    .strokeBorder(checked ? Color.accentColor : .clear, lineWidth: 1.5))
                                        HStack(spacing: 5) {
                                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                                .foregroundStyle(checked ? Color.accentColor : .secondary)
                                            Text("第 \(numbers[page.id] ?? 0) 页").font(.caption.monospacedDigit())
                                        }
                                    }.contentShape(Rectangle())
                                }.buttonStyle(PressStyle(scale: 0.96)).help(page.title)
                            }
                        }.padding(3)
                    }.frame(width: 320)
                }
                Divider()
                VStack(alignment: .leading) {
                    Text("输出顺序 · 已选 \(ids.count) 页").font(.headline)
                    ScrollViewReader { proxy in
                        ScrollView {
                            ReorderStack(
                                ids: ids, axis: .vertical, length: 61, spacing: 5, scroll: proxy,
                                move: { draft.move($0, to: $1) }
                            ) { index in
                                if let page = byID[ids[index]] { row(page, index: index) }
                            }.padding(3)
                        }
                        .overlay {
                            if ids.isEmpty { ContentUnavailableView("请在左侧勾选页面", systemImage: "checklist") }
                        }
                    }
                }.frame(width: 341)
            }.frame(height: 380)
            Divider()
            HStack {
                Button("恢复工程顺序") { draft.restoreOrder(in: original) }.disabled(ids.isEmpty)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") {
                    if draft.count != original.pages.count || draft.scope != .all { draft.scope = .specified }
                    draft.preview(0)
                    apply(draft)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(ids.isEmpty)
            }
        }
        .padding(20).background(Color(nsColor: .windowBackgroundColor)).studioButtons(.automatic)
    }

    private func row(_ page: PublicationPage, index: Int) -> some View {
        HStack(spacing: 9) {
            Text(String(format: "%02d", index + 1)).monospacedDigit().fontWeight(.medium)
                .foregroundStyle(Color.accentColor).frame(minWidth: 22)
            PageThumbnail(page: page, studio: studio).frame(width: 51, height: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(page.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text("原第 \(numbers[page.id] ?? 0) 页").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                draft.move(page.id, to: index - 1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(index == 0).help("前移一位")
            Button {
                draft.move(page.id, to: index + 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(index + 1 == draft.count).help("后移一位")
            Button {
                draft.toggle(page.id)
            } label: {
                Image(systemName: "minus.circle")
            }.help("从本次导出移除")
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
        }.studioButtons(.borderless)
            .padding(.horizontal, 10).frame(height: 61)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle()).help("拖动调整导出顺序 · " + page.title)
    }
}

struct ExportWarningsSheet: View {
    let issues: [ExportWarning]
    let locate: (ExportWarning) -> Void
    let proceed: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("导出前请检查文字", systemImage: "exclamationmark.triangle").font(.title2.bold())
            Text("以下 \(issues.count) 个可见文本对象可能影响成品。继续将按当前预览导出。").foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(issues) { issue in
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("输出第 \(issue.outputIndex) 张 · 原第 \(issue.number) 页 · \(issue.title)").font(
                                    .headline)
                                Text(issue.message).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("返回定位") {
                                dismiss(); locate(issue)
                            }
                        }
                        Divider()
                    }
                }
            }.frame(maxHeight: 270)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认继续导出") {
                    dismiss(); proceed()
                }
            }
        }.padding(22).frame(width: 545)
    }
}
