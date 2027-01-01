import AppKit
import SwiftUI

struct FilmRolesSheet: View {
    let work: FilmWorkspace
    @ObservedObject var account: SpeechAccount
    init(work: FilmWorkspace) {
        self.work = work
        self.account = work.account
    }
    @State private var roleID: UUID?
    @State private var name = ""
    @State private var voiceID = ""
    @State private var modelID = ""
    @State private var focusSingle = false
    @State private var stability = 50.0
    @State private var similarity = 75.0
    @State private var search = ""
    @State private var chinese = true
    @State private var showError = ""
    @State private var status = ""
    @State private var request: Task<Void, Never>?

    private var role: FilmRole? { work.draft.roles.first { $0.id == roleID } }
    private var models: [SpeechModel] { work.models.filter { !chinese || $0.chinese } }
    private var voices: [SpeechVoice] {
        work.voices.filter { $0.matches(search) }
    }
    private var chosen: SpeechVoice? { work.voices.first { $0.id == voiceID } }
    private var targetIDs: Set<UUID> { work.checked.isEmpty ? Set([work.cueID].compactMap { $0 }) : work.checked }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("角色与音色").font(.title2.bold())
                Spacer()
                if work.service != nil {
                    SpeechAccountMenu(work: work, account: account)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("项目角色").font(.headline)
                    HStack {
                        TextField("角色名称", text: $name).textFieldStyle(.roundedBorder)
                            .onSubmit { addRole() }
                        Button("添加") { addRole() }
                    }
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(work.draft.roles) { role in
                                roleCard(role)
                            }
                        }
                    }.frame(height: 204)
                    HStack {
                        Button("指定给 \(targetIDs.count) 句") {
                            work.assign(roleID, to: targetIDs)
                            status = "已分配角色。可在右侧选音色，或直接导入录音。"
                        }.disabled(role == nil || targetIDs.isEmpty)
                        Button("点选气泡") {
                            work.ordering = nil
                            work.assigningRole = roleID
                            work.panel = nil
                        }.disabled(role == nil)
                    }
                    Button("为这个角色批量导入录音…") {
                        if let roleID { work.pickAudio(.role(roleID)) }
                    }.disabled(role == nil)
                    Text("拖入一组录音到角色卡，按文件名分配给该角色尚未配音的句子。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(width: 232)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    if work.service == nil { SpeechConnectView(account: account) } else { options }
                }.frame(width: 336, alignment: .leading)
            }.frame(height: 401, alignment: .top)
            if !showError.isEmpty {
                Text(showError).foregroundStyle(.red).lineLimit(3)
            } else if !status.isEmpty {
                Text(status).foregroundStyle(.secondary).lineLimit(2)
            }
            Divider()
            HStack {
                if account.loading || work.loading { ProgressView().controlSize(.small) }
                Button {
                    work.openSpeech()
                } label: {
                    Label("文本转语音", systemImage: "waveform")
                }
                .disabled(work.running || account.loading)
                Spacer()
                Button("完成") { work.panel = nil }.keyboardShortcut(.cancelAction)
            }
        }.padding(22)
            .task {
                chooseRole(work.cue?.role ?? work.draft.roles.first?.id)
                await account.restore()
            }
            .onChange(of: account.catalog) { _, _ in chooseRole(roleID) }
            .onDisappear { request?.cancel() }
    }

    private func roleCard(_ value: FilmRole) -> some View {
        HStack {
            Button {
                chooseRole(value.id)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(value.name).fontWeight(.medium)
                    Text(value.voice?.name ?? "本地录音或待选音色").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                Button("重命名…") {
                    if let name = work.studio?.prompt("角色名称", initial: value.name) {
                        work.edit("重命名角色") { draft in
                            if let i = draft.roles.firstIndex(where: { $0.id == value.id }) {
                                draft.roles[i].name = name
                            }
                        }
                    }
                }
                Button("移除角色并保留录音") {
                    work.edit("移除角色") { draft in
                        draft.roles.removeAll { $0.id == value.id }
                        for cue in draft.cues where cue.role == value.id { draft.edit(cue.id) { $0.role = nil } }
                    }
                    chooseRole(work.draft.roles.first?.id)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }.menuStyle(.borderlessButton).frame(width: 20)
        }
        .padding(8).background(
            roleID == value.id ? Color.accentColor.opacity(0.14) : .secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .dropDestination(for: URL.self) { urls, _ in
            work.ingest(urls, into: .role(value.id))
            return true
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("用于", selection: $focusSingle) {
                Text(role?.name ?? "所选角色").tag(false)
                Text("仅当前句").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            Toggle("仅显示支持中文的模型", isOn: $chinese)
                .onChange(of: chinese) { _, _ in modelID = models.first?.id ?? "" }
            Picker("模型", selection: $modelID) {
                Text("选择模型").tag("")
                ForEach(models) { Text($0.name).tag($0.id) }
            }
            TextField("搜索账号内的音色", text: $search).textFieldStyle(.roundedBorder)
            List(voices, selection: $voiceID) { voice in
                HStack {
                    Text(voice.name)
                    Spacer()
                    if voice.preview_url != nil {
                        Button {
                            preview(voice)
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .help("播放服务商提供的已有样本").buttonStyle(.borderless)
                    }
                }.tag(voice.id)
            }.frame(height: 120)
            FilmSlider("稳定度", initial: stability, range: 0...100, unit: "%") { stability = $0 }
            FilmSlider("相似度", initial: similarity, range: 0...100, unit: "%") { similarity = $0 }
            HStack {
                Button(focusSingle ? "指定本句" : "应用于后续") { apply(review: false) }
                    .buttonStyle(.borderedProminent)
                if !focusSingle {
                    Button("列出旧句并标记…") { apply(review: true) }
                }
            }.disabled(chosen == nil || modelID.isEmpty || (focusSingle ? work.cueID == nil : roleID == nil))
            Text("选择音色不会生成语音。用本句试音前会单独确认费用。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func chooseRole(_ id: UUID?) {
        roleID = id
        let previous = work.draft.roles.first { $0.id == id }?.voice
        voiceID = previous?.id ?? ""
        modelID =
            models.first { $0.id == previous?.model }?.id ?? models.first { $0.id == account.catalog?.preferred?.id }?
            .id ?? models.first?.id ?? ""
        stability = (previous?.stability ?? 0.5) * 100
        similarity = (previous?.similarity ?? 0.75) * 100
        focusSingle = id == nil
    }
    private func addRole() {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        let role = FilmRole(name: normalized)
        work.edit("添加角色") { $0.roles.append(role) }
        chooseRole(role.id)
        name = ""
    }
    private func apply(review: Bool) {
        guard let voice = chosen, models.contains(where: { $0.id == modelID }) else { return }
        var selection = FilmVoice(
            id: voice.id, name: voice.name, model: modelID,
            stability: stability / 100, similarity: similarity / 100)
        let previous = focusSingle ? work.cue.flatMap(work.draft.voice) : role?.voice
        if let previous, previous.model == modelID {
            selection.speed = previous.speed
            selection.style = previous.style
            selection.speakerBoost = previous.speakerBoost
        }
        if let model = models.first(where: { $0.id == modelID }) { selection.use(model) }
        if focusSingle, let id = work.cueID {
            work.editCue(id, "单句指定音色") { $0.voice = selection }
        } else if let roleID {
            let affected = work.lines.filter {
                $0.role == roleID && $0.voice == nil && $0.take?.voice != nil && $0.take?.voice != selection
            }
            if review && !affected.isEmpty {
                let text = affected.map { String($0.text.prefix(26)) }.joined(separator: "\n")
                guard
                    work.studio?.confirm(
                        "标记 \(affected.count) 句待更新？", "保留已生成的声音，不会自动计费。\n" + text,
                        action: "标记") == true
                else { return }
            }
            work.edit("指定角色音色") { draft in
                if let i = draft.roles.firstIndex(where: { $0.id == roleID }) { draft.roles[i].voice = selection }
                if review { for line in affected { draft.edit(line.id) { $0.needsReview = true } } }
            }
        }
        status = "已选用 \(voice.name)。"
    }
    private func preview(_ voice: SpeechVoice) {
        guard let client = work.service else { return }
        request?.cancel()
        request = Task {
            do {
                let data = try await client.preview(voice)
                try Task.checkCancellation()
                guard client === work.service else { return }
                try work.player.sample(data)
            } catch is CancellationError {} catch { showError = "该音色暂时没有可用的试听样本。" }
        }
    }
}

struct FilmAssignSheet: View {
    let work: FilmWorkspace
    @State private var mapping = [UUID?]()
    @State private var audition: FilmTake?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("分配已有录音").font(.title2.bold())
            Text("按文件名自然排序，逐一试听核对。没有对应台词的文件会保存在收件区。")
                .foregroundStyle(.secondary)
            List(Array(work.pendingSources.enumerated()), id: \.offset) { index, source in
                HStack {
                    Button {
                        let take = FilmTake(clips: [FilmClip(source)], transcript: "")
                        if audition?.clips.first?.source == source {
                            work.player.stopAudition()
                            audition = nil
                        } else {
                            audition = take
                            work.player.audition(take, store: work.store)
                        }
                    } label: {
                        Image(systemName: "play.circle")
                    }.buttonStyle(.borderless)
                    Text(source.name).lineLimit(1).truncationMode(.middle).frame(width: 164, alignment: .leading)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Picker(
                        "对应台词",
                        selection: Binding<UUID?>(
                            get: {
                                mapping.indices.contains(index) ? mapping[index] : nil
                            },
                            set: { value in
                                guard mapping.indices.contains(index) else { return }
                                if let value, let other = mapping.firstIndex(of: value) {
                                    mapping[other] = mapping[index]
                                }
                                mapping[index] = value
                            })
                    ) {
                        Text("保留在收件区").tag(nil as UUID?)
                        ForEach(work.mappingIDs, id: \.self) { id in
                            if let (s, c) = work.draft.location(id) {
                                let scene = work.draft.scenes[s]
                                Text(
                                    "第 \(work.book.pageNumbers[scene.page] ?? 0) 页 · \(c + 1)　"
                                        + String(scene.cues[c].text.prefix(18))
                                )
                                .tag(Optional(id))
                            }
                        }
                    }.labelsHidden()
                }
            }.frame(height: 240)
            Text(
                "未分配的文件 \(mapping.filter { $0 == nil }.count) 个　还缺 \(max(0, work.mappingIDs.count - mapping.compactMap { $0 }.count)) 句"
            )
            HStack {
                Button("取消") { work.panel = nil }.keyboardShortcut(.cancelAction)
                if work.pendingSources.count == 1 && work.mappingIDs.count > 1 {
                    Button("改用长录音分句…") { work.route(work.pendingSources, target: .split(work.mappingIDs)) }
                }
                Spacer()
                Button("确认分配") { work.applyMapping(mapping) }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 580).padding(22)
            .onAppear {
                mapping = work.pendingSources.indices.map {
                    work.mappingIDs.indices.contains($0) ? work.mappingIDs[$0] : nil
                }
            }
    }
}

/// Installed system voices are independent of the online voice catalog.
struct SystemVoicePicker: View {
    let voices: [SystemVoice]
    @Binding var selection: String
    private var language: String { voices.first { $0.id == selection }?.language ?? "" }
    var body: some View {
        let codes = Set(voices.map(\.language)).sorted()
        HStack {
            Picker("语言", selection: Binding(get: { language }, set: { code in
                if let voice = voices.first(where: { $0.language == code }) { selection = voice.id }
            })) {
                ForEach(codes, id: \.self) { code in
                    Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(code)
                }
            }
            Picker("本机音色", selection: $selection) {
                ForEach(voices.filter { $0.language == language }) { voice in
                    Text(voice.name + (voice.id.contains("super-compact") ? "（精简）" : "")).tag(voice.id)
                }
            }
        }
    }
}
