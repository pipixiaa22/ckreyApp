import SwiftUI

struct DialoguePanel: View {
    @Bindable var studio: Studio
    @FocusState private var searching: Bool
    @State private var replacement = ""
    @State private var draft: DialogueDraft?
    @State private var showPending = false
    @State private var includeHidden = false
    @State private var cursor: DialogueMatch.ID?
    @State private var resumeIndex: Int?

    var body: some View {
        let matches = studio.dialogueResults(studio.dialogueQuery)
        VStack(spacing: 0) {
            HStack {
                Text("对白").font(.headline)
                Spacer()
                Menu {
                    Button("导入 UTF-8 TXT…") { studio.importDialogues() }
                    Divider()
                    Toggle("导出隐藏图层", isOn: $includeHidden)
                    Button("导出对白 TXT…") { studio.exportDialogues(includeHidden: includeHidden) }
                } label: {
                    Label("文本", systemImage: "doc.text")
                }.fixedSize()
                Button {
                    studio.showDialogue = false
                } label: {
                    Image(systemName: "sidebar.right").accessibilityLabel("返回属性检查器")
                }
                .studioButtons(.plain).help("返回属性检查器")
            }.padding(.horizontal, 14).frame(height: 41)
            Divider()
            if !studio.pendingLines.isEmpty {
                StudioTabs(title: "对白列表", options: [false, true], selection: $showPending) {
                    $0 ? "待插入 \(studio.pendingLines.count)" : "全文"
                }.padding(.horizontal, 12).padding(.top, 10)
            }
            if showPending && !studio.pendingLines.isEmpty {
                pending
            } else {
                searchBar(matches)
                Divider()
                results(matches)
                if let draft, draft.match.revision == studio.revision,
                    studio.currentPage.id == draft.match.entry.id.page
                {
                    Divider()
                    editArea(draft).id(draft.match.id)
                }
            }
        }
        .background(.bar)
        .onAppear { searching = true }
        .onChange(of: studio.dialogueFocus) { _, _ in
            showPending = false; searching = true
        }
        .onChange(of: studio.dialogueQuery) { _, _ in
            cursor = nil; draft = nil; resumeIndex = nil
        }
        .onChange(of: studio.pendingLines.first?.id) { _, _ in showPending = !studio.pendingLines.isEmpty }
        .onChange(of: studio.revision) { _, _ in
            if draft?.match.revision != studio.revision { draft = nil }
        }
    }

    private func searchBar(_ matches: [DialogueMatch]) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索全部页面", text: $studio.dialogueQuery)
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit { step(matches, by: NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1) }
                if !studio.dialogueQuery.isEmpty {
                    Button {
                        studio.dialogueQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.padding(7).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 12) {
                if let index = matches.firstIndex(where: { $0.id == cursor }) {
                    Text("第 \(index + 1) / \(matches.count) 处")
                } else {
                    Text(studio.dialogueQuery.isEmpty ? "共 \(matches.count) 条" : "找到 \(matches.count) 处")
                }
                Spacer()
                Button {
                    step(matches, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                }.help("上一处  ⇧↩")
                Button {
                    step(matches, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                }.help("下一处  ↩")
            }.font(.callout.monospacedDigit()).studioButtons(.borderless).disabled(matches.isEmpty)
        }.padding(12)
    }

    @ViewBuilder private func results(_ matches: [DialogueMatch]) -> some View {
        if matches.isEmpty {
            ContentUnavailableView(
                "没有匹配的对白", systemImage: "text.magnifyingglass",
                description: Text("可修改搜索词，或从“文本”导入 TXT。")
            ).frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(matches) { match in
                            let entry = match.entry
                            Button {
                                activate(match)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 4) {
                                        Text("\(entry.pageNumber) · \(entry.pageTitle)").lineLimit(1).truncationMode(
                                            .middle)
                                        Spacer(minLength: 4)
                                        if entry.locked { Image(systemName: "lock.fill").help("已锁定") }
                                        if entry.hidden { Image(systemName: "eye.slash").help("已隐藏") }
                                        Text(entry.kind).lineLimit(1).layoutPriority(1)
                                    }.font(.caption).foregroundStyle(.secondary)
                                    Text(match.excerpt.isEmpty ? "空白文字" : match.excerpt).lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        cursor == match.id ? Color.accentColor.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8)
                                    )
                                    .contentShape(Rectangle())
                            }.buttonStyle(PressStyle(scale: 0.985)).id(match.id)
                        }
                    }.padding(6)
                }
                .studioScrollFade(edgeColor: .bar)
                .onChange(of: cursor) { _, id in if let id { scroll.scrollTo(id, anchor: .center) } }
            }
        }
    }
    @ViewBuilder private func editArea(_ value: DialogueDraft) -> some View {
        let match = value.match
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(match.entry.label).font(.callout.weight(.medium))
                Spacer()
                Button {
                    draft = nil
                } label: {
                    Image(systemName: "xmark")
                }.buttonStyle(.plain).help("放弃草稿  Esc")
            }
            if match.entry.locked {
                Label("已锁定，仅可查看", systemImage: "lock").foregroundStyle(.secondary)
            } else {
                LetterField(
                    studio: studio, target: nil, value: value.text,
                    draft: { mutation in
                        guard draft?.match == match else { return }
                        draft?.edit(mutation)
                    }, onSubmit: commit, onCancel: { draft = nil }
                )
                .frame(height: 68).background(
                    Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                if match.range.length > 0 {
                    HStack {
                        TextField("替换为", text: $replacement)
                        Button("替换当前") {
                            draft?.replace(replacement)
                            commit()
                        }.disabled(value.text != match.entry.text)
                    }
                }
                HStack {
                    Text("⌘↩ 提交 · Esc 放弃").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("提交修改", action: commit)
                        .buttonStyle(.borderedProminent).disabled(value.text == match.entry.text)
                }
            }
        }.padding(12)
    }
    private func activate(_ match: DialogueMatch) {
        guard studio.locate(match) else { draft = nil; cursor = nil; return }
        resumeIndex = nil
        cursor = match.id
        draft = DialogueDraft(match, bubble: match.entry.id.layer == nil ? nil : studio.current?.bubble)
    }
    private func step(_ matches: [DialogueMatch], by direction: Int) {
        guard !matches.isEmpty else { return }
        let old = matches.firstIndex { $0.id == cursor }
        let index = old.map { $0 + direction } ?? ((resumeIndex ?? 0) + (direction == 1 ? 0 : -1))
        activate(matches[(index + matches.count) % matches.count])
        searching = true
    }
    private func commit() {
        studio.canvas?.focus()
        guard let draft else { return }
        let index = studio.dialogueResults(studio.dialogueQuery).firstIndex { $0.id == draft.match.id }
        if studio.submitDialogue(draft) {
            resumeIndex = index
            self.draft = nil
            searching = true
        } else {
            studio.status = "当前对白已改变或锁定，请重新选择。"
        }
    }

    private var pending: some View {
        VStack(spacing: 10) {
            HStack {
                Text("逐条插入当前页").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("清空列表") { studio.pendingLines = [] }.controlSize(.small)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(studio.pendingLines) { line in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(line.number)  \(line.text)").lineLimit(4)
                            HStack {
                                Button("插入选中气泡") { insert(line, new: false) }
                                    .disabled(studio.current?.kind != .bubble || !studio.canEditOne)
                                Button("新建气泡") { insert(line, new: true) }
                            }.controlSize(.small)
                        }
                        Divider()
                    }
                }
            }.studioScrollFade(edgeColor: .bar)
        }.padding(12)
    }
    private func insert(_ line: DialogueLine, new: Bool) {
        if studio.insertDialogue(line.text, new: new) { studio.pendingLines.removeAll { $0.id == line.id } }
    }
}
