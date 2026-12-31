import AppKit
import SwiftUI

struct FilmSpeechStudio: View {
    @ObservedObject var work: FilmWorkspace
    @ObservedObject var account: SpeechAccount
    @State private var script: SpeechScript
    @State private var history = false
    @State private var sidebar = true
    private struct ImportRequest: Identifiable {
        let id = UUID()
        let pages: [SpeechPage]
    }
    @State private var importing: ImportRequest?
    @State private var review: FilmSpeechBatch?
    @State private var error = ""
    @State private var status = ""
    @State private var abandon = false
    @State private var size: CGSize
    @State private var usageTask: Task<Void, Never>?
    @State private var checkingUsage = false

    init(work: FilmWorkspace) {
        self.work = work
        self.account = work.account
        _script = State(initialValue: SpeechScript(work: work, selection: work.speechSelection))
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1360, height: 860)
        let parent = NSApp.mainWindow ?? NSApp.windows.first { $0.canBecomeMain && $0.isVisible }
        let host = parent?.contentLayoutRect.size ?? screen
        let width = min(1320, min(screen.width - 50, max(930, host.width - 52)))
        let height = min(830, min(screen.height - 85, max(570, host.height - 52)))
        _size = State(initialValue: CGSize(width: width, height: height))
        _sidebar = State(initialValue: width >= 1030)
    }

    private var busy: Bool { work.voiceTaskLabel != nil }
    private var railWidth: CGFloat { size.width > 1200 ? 195 : 166 }
    private var inspectorWidth: CGFloat { size.width > 1200 ? 334 : 302 }

    var body: some View {
        HStack(spacing: 0) {
            if sidebar {
                pages.frame(width: railWidth).disabled(busy)
                Divider()
            }
            VStack(spacing: 0) {
                header
                Divider()
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        scriptBody.disabled(busy)
                        footer
                    }.frame(maxWidth: .infinity)
                    Divider()
                    inspector.frame(width: inspectorWidth).disabled(busy)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .textBackgroundColor))
        .interactiveDismissDisabled()
        .task { await account.restore() }
        .onChange(of: account.catalog) { _, catalog in
            if let catalog { script.adoptCatalog(catalog) }
        }
        .onDisappear {
            usageTask?.cancel()
            work.player.stopAudition()
        }
        .sheet(item: $importing) { request in
            SpeechTextImport(script: script, store: work.store, pages: request.pages)
        }
        .sheet(item: $review) { batch in
            FilmSpeechReview(
                batch: batch, confirm: { replace in start(batch, replace: replace) }, replaceExisting: true)
        }
        .alert("文本转语音", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("知道了") { error = "" }
        } message: {
            Text(error)
        }
        .alert("放弃本次编辑？", isPresented: $abandon) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃修改", role: .destructive) { work.panel = nil }
        } message: {
            Text("已生成的配音会保留，未应用的朗读稿和音色修改将丢失。")
        }
    }

    private var header: some View {
        @Bindable var script = script
        return HStack(spacing: 13) {
            Button {
                sidebar.toggle()
            } label: {
                Image(systemName: "sidebar.left").font(.system(size: 16)).foregroundStyle(.secondary)
            }.buttonStyle(.plain).help(sidebar ? "隐藏分镜" : "显示分镜")
            Text("文本转语音").font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 0)
            SpeechSearch(placeholder: "搜索台词、角色或音色", query: $script.query)
                .frame(minWidth: 124, maxWidth: 255).disabled(busy)
            Spacer(minLength: 0)
            if account.client != nil {
                SpeechAccountMenu(work: work, account: account)
            } else if !busy {
                Button {
                    history = false
                } label: {
                    Label("连接 ElevenLabs", systemImage: "key")
                }
                .buttonStyle(.plain)
            }
            Divider().frame(height: 17)
            Button(busy ? "后台生成" : "完成") { done() }
                .fontWeight(.medium).buttonStyle(.plain).keyboardShortcut(.cancelAction)
                .help(busy ? "返回视频工作台，继续生成" : "保存朗读稿与音色，返回视频工作台")
        }
        .padding(.horizontal, 19).frame(height: 54)
        .onChange(of: script.query) { _, _ in
            if let current = script.current,
                !script.matches(current) || !script.visiblePages.contains(where: { $0.id == current.sceneID })
            {
                script.focus(script.visible.first, scope: .selected)
            } else if script.current == nil {
                script.focus(script.visible.first, scope: .selected)
            }
        }
    }

    private var pages: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "waveform").font(.system(size: 18, weight: .semibold))
                Text("视频配音").font(.system(size: 16, weight: .bold))
            }.padding(.horizontal, 18).frame(height: 54)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    railButton(title: "全片对白", symbol: "text.alignleft", selected: script.pageID == nil) {
                        script.show(nil)
                    }
                    railButton(title: "提取画面文字", symbol: "text.viewfinder") { importText() }
                    Text("分镜 · \(script.pages.count) 页")
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.top, 20).padding(.horizontal, 10).padding(.bottom, 5)
                    ForEach(script.pages) { page in
                        Button {
                            script.show(page)
                        } label: {
                            HStack(spacing: 10) {
                                if let studio = work.studio {
                                    PageThumbnail(page: page.page, studio: studio).frame(width: 31, height: 37)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("第 \(page.number) 页").fontWeight(.medium)
                                    let total = page.rows.filter { !$0.blank && !$0.cue.silent }.count
                                    let finished = page.rows.filter { !$0.pending && $0.cue.active != nil }.count
                                    Text(total > 0 ? "已配 \(finished) / \(total) 句" : "添加旁白")
                                        .foregroundStyle(.secondary).font(.caption)
                                }
                                Spacer(minLength: 0)
                                if script.pageID == page.id {
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 9).frame(height: 54)
                            .background(
                                Color.primary.opacity(page.id == script.pageID ? 0.075 : 0),
                                in: RoundedRectangle(cornerRadius: 9)
                            )
                            .contentShape(Rectangle())
                        }.buttonStyle(PressStyle(scale: 0.99, hover: .segment))
                            .help(page.page.title)
                    }
                }.padding(.horizontal, 10).padding(.vertical, 10)
            }
            Divider()
            Menu {
                Button("放弃未应用的修改…") { abandon = true }
                if let page = script.focusedPage {
                    Button("在第 \(page.number) 页添加旁白") { script.addSpeaker(on: page) }
                }
            } label: {
                Label("更多操作", systemImage: "ellipsis").foregroundStyle(.secondary)
            }.menuStyle(.borderlessButton).padding(16)
        }
        .background(Color.primary.opacity(0.025))
    }

    private func railButton(title: String, symbol: String, selected: Bool = false, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 14)).frame(width: 18)
                Text(title).fontWeight(selected ? .semibold : .regular).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(selected ? Color.primary : .secondary)
            .padding(.horizontal, 10).frame(height: 35)
            .background(Color.primary.opacity(selected ? 0.075 : 0), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }.buttonStyle(PressStyle(scale: 0.99, hover: .segment))
    }

    private var scriptBody: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(script.visiblePages) { page in
                        let rows = page.rows.filter(script.matches)
                        if !rows.isEmpty || script.query.isEmpty {
                            SpeechPageHeader(page: page, rows: rows, script: script, load: { importText(page) })
                            ForEach(rows) { row in
                                SpeechLineView(
                                    line: row, page: page, script: script, work: work, account: account,
                                    showSettings: { history = false }, showHistory: { history = true },
                                    generate: { prepare([row], force: row.cue.take != nil) }
                                )
                                .id(row.id)
                            }
                            if script.query.isEmpty {
                                Button {
                                    script.addSpeaker(on: page)
                                } label: {
                                    HStack(spacing: 15) {
                                        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)
                                        Label("添加说话者", systemImage: "plus").font(.callout.weight(.medium)).fixedSize()
                                        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)
                                    }.frame(height: 34).contentShape(Rectangle())
                                }.buttonStyle(.plain).padding(.bottom, 28).help("在第 \(page.number) 页添加一段旁白")
                            }
                        }
                    }
                }
                .padding(.horizontal, size.width >= 1150 ? 40 : 24)
                .padding(.top, 24).padding(.bottom, 18)
            }
            .overlay {
                if !script.query.isEmpty && script.visible.isEmpty {
                    ContentUnavailableView(
                        "没有匹配的台词", systemImage: "magnifyingglass",
                        description: Text("试试其他关键词，或切换到全片对白。"))
                }
            }
            .onChange(of: script.scrollTo) { _, id in
                if let id {
                    proxy.scrollTo(id, anchor: .center)
                    script.scrollTo = nil
                }
            }
            .onAppear {
                if work.speechSelection != nil, let id = script.current?.id { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            HStack(spacing: 22) {
                tab("设置", selected: !history) { history = false }
                tab("历史", selected: history) { history = true }
                Spacer()
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1) }
            .padding(.horizontal, 21).padding(.top, 7)
            if history {
                SpeechHistory(work: work, account: account, player: work.player, script: script)
            } else {
                SpeechSettings(work: work, account: account, script: script)
            }
        }
    }

    private func tab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : .secondary)
                .frame(height: 43)
                .overlay(alignment: .bottom) { Rectangle().fill(selected ? Color.primary : .clear).frame(height: 2) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(work.voiceTaskLabel ?? "").lineLimit(1)
                    Spacer()
                    Button("停止生成") { work.stopQueue() }
                }.frame(height: 36)
            } else {
                if !status.isEmpty {
                    HStack {
                        Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        Spacer()
                        Button {
                            status = ""
                        } label: {
                            Image(systemName: "xmark")
                        }.buttonStyle(.plain)
                    }
                }
                let rows = script.selected
                HStack(spacing: 11) {
                    selectionMenu(rows)
                    Spacer(minLength: 0)
                    Text("\(rows.reduce(0) { $0 + $1.reading.unicodeScalars.count }) 字符")
                        .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    tagActions
                    Button {
                        prepare(rows, force: script.forceNew)
                    } label: {
                        Text(script.forceNew ? "重新生成" : "生成语音")
                    }.buttonStyle(SpeechPrimary()).disabled(rows.isEmpty || account.loading)
                        .keyboardShortcut(.return, modifiers: .command)
                }
                HStack {
                    if account.client != nil { usage } else { Text("连接账号后可生成语音").foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    if rows.isEmpty && script.visible.contains(where: { $0.cue.silent }) {
                        Button("取消静默并勾选") { enableSilent() }.buttonStyle(.link)
                    } else if !sidebar {
                        Button("提取画面文字") { importText() }.buttonStyle(.plain).foregroundStyle(.secondary)
                    } else if !rows.isEmpty {
                        Text("⌘ ↩  核对并生成").foregroundStyle(.secondary)
                    }
                }.font(.caption)
            }
        }.padding(.horizontal, 23).padding(.vertical, 16)
    }

    private func selectionMenu(_ rows: [SpeechLine]) -> some View {
        Menu {
            Button("选择待配音和待更新") { select { $0.pending } }
            Button("全选可配音台词") { select { _ in true } }
            Button("只选当前句") { select { $0.id == script.current?.id } }
            if script.visible.contains(where: { $0.cue.silent }) {
                Button("取消静默并勾选这些台词") { enableSilent() }
            }
            Button("取消选择") { select { _ in false } }
            Divider()
            Toggle("强制生成新版本", isOn: Binding(get: { script.forceNew }, set: { script.forceNew = $0 }))
            Button("放弃未应用的修改…") { abandon = true }
        } label: {
            Text("已选 \(rows.count) 句").font(.callout.weight(.medium))
        }.menuStyle(.borderlessButton).fixedSize()
    }

    private func select(_ match: (SpeechLine) -> Bool) {
        for row in script.visible { row.checked = !row.cue.silent && match(row) }
        script.scope = script.selected.isEmpty ? .current : .selected
    }
    private func importText(_ page: SpeechPage? = nil) {
        importing = ImportRequest(pages: page.map { [$0] } ?? script.visiblePages)
    }
    private func enableSilent() {
        for row in script.visible where row.cue.silent {
            row.cue.silent = false
            row.checked = true
        }
        script.scope = .selected
        status = "已为当前范围内的静默句启用配音。"
    }

    private var tagActions: some View {
        HStack(spacing: 0) {
            Button {
                let count = script.selected.reduce(0) { $0 + ($1.suggestTag() ? 1 : 0) }
                status = count > 0 ? "已在本机为 \(count) 句添加标签，可编辑或从下拉菜单撤销。" : "所选台词已含标签。"
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "face.smiling").foregroundStyle(.purple)
                    Text("自动添加标签").fontWeight(.medium)
                }.padding(.horizontal, 10).frame(height: 35).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(script.selected.isEmpty)
            Divider().frame(height: 16)
            Menu {
                if script.selected.contains(where: \.canUndoTag) {
                    Button("撤销勾选句的自动标签") {
                        for row in script.selected { row.undoTag() }
                        status = "已撤销自动标签，手动编辑的内容已保留。"
                    }
                    Divider()
                }
                ForEach(SpeechTags.suggestions, id: \.1) { name, tag in
                    Button("\(name)  \(tag)") { if let row = script.current { SpeechTags.insert(tag, in: row) } }
                }
            } label: {
                Image(systemName: "chevron.down").font(.caption).frame(width: 26, height: 32)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(script.current == nil)
        }.fixedSize().speechBorder().help("在本机根据标点与用词为勾选句建议标签，或在当前句插入标签。推荐 Eleven v4 或 v3。")
    }

    private var usage: some View {
        Button {
            checkingUsage = true
            usageTask = Task {
                defer { checkingUsage = false }
                do { try await account.fetchUsage() } catch { if !Task.isCancelled { status = "无法读取额度，请检查账号的用户读取权限。" } }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "circle.dotted")
                if checkingUsage {
                    Text("正在查询额度…")
                } else if let usage = account.usage {
                    Text("剩余 \(usage.remaining) 积分")
                } else {
                    Text("查询剩余积分")
                }
            }
        }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(checkingUsage)
            .help(account.usageDate.map { "点击刷新 · 上次查询 " + $0.formatted() } ?? "向 ElevenLabs 查询额度")
    }

    private func done() {
        guard !busy else {
            work.panel = nil
            return
        }
        do {
            try script.commit(script.result(), to: work)
            if let id = script.current?.id, work.playableID(id) { work.selectCue(id) }
            work.panel = nil
        } catch { self.error = speechError(error) }
    }

    private func prepare(_ rows: [SpeechLine], force: Bool) {
        guard let catalog = account.catalog else {
            history = false
            status = "请在右侧连接 ElevenLabs。"
            return
        }
        let ids = Set(rows.filter { !$0.blank && !$0.cue.silent }.map(\.id))
        if let missing = rows.first(where: { line in
            guard let voice = script.voice(line) else { return true }
            return !catalog.voices.contains { $0.id == voice.id } || !catalog.models.contains { $0.id == voice.model }
        }) {
            script.focus(missing, scope: rows.count > 1 ? .selected : .current)
            script.scrollTo = missing.id
            history = false
            status = "请先在右侧选择音色和模型。"
            return
        }
        do {
            let next = try script.result(including: ids)
            review = try FilmSpeechBatch(
                draft: next, ids: ids, catalog: catalog, numbers: work.book.pageNumbers,
                store: work.store, forceNew: force)
        } catch { self.error = speechError(error) }
    }

    private func start(_ batch: FilmSpeechBatch, replace: Bool) {
        do {
            let ids = Set(batch.items.map(\.id))
            try script.commit(script.result(including: ids), to: work)
            work.player.stopAudition()
            status = ""
            work.startQueue(batch, replaceExisting: replace)
            let queue = work.queue
            Task {
                await queue?.value
                if work.panel == .speech { finishQueue() }
            }
        } catch { self.error = speechError(error) }
    }

    private func finishQueue() {
        status = work.message
        let pageID = script.pageID
        let id = script.current?.id
        let pending = Set(script.pages.flatMap(\.rows).filter { $0.checked }.map(\.id))
        let remaining = Set(
            work.lines.filter { pending.contains($0.id) && ($0.pending || $0.stale || work.failures[$0.id] != nil) }
                .map(\.id))
        let next = SpeechScript(work: work, selection: remaining)
        next.pageID = pageID
        next.focus(next.visible.first { $0.id == id } ?? next.visible.first)
        script = next
        if let issue = work.problem {
            error = issue
            work.problem = nil
        } else {
            history = true
        }
    }
}
