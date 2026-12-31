import SwiftUI

struct SpeechPageHeader: View {
    let page: SpeechPage
    let rows: [SpeechLine]
    let script: SpeechScript
    let load: () -> Void
    var body: some View {
        HStack(spacing: 9) {
            Text("第 \(page.number) 页").font(.callout.weight(.medium))
            Text(page.page.title).lineLimit(1).foregroundStyle(.secondary).font(.callout)
            Spacer()
            if !page.extra.isEmpty {
                Button("另有 \(page.extra.count) 段文字") { load() }.buttonStyle(.link).font(.callout)
            }
            let available = rows.filter { !$0.blank && !$0.cue.silent }
            if !available.isEmpty {
                let all = available.allSatisfy(\.checked)
                Button(all ? "取消本页" : "选中本页") {
                    for row in available { row.checked = !all }
                    script.focus(available.first, scope: all ? .current : .selected)
                }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.bottom, 17)
    }
}

struct SpeechLineView: View {
    let line: SpeechLine
    let page: SpeechPage
    let script: SpeechScript
    @ObservedObject var work: FilmWorkspace
    @ObservedObject var account: SpeechAccount
    let showSettings: () -> Void
    let showHistory: () -> Void
    let generate: () -> Void
    @State private var picker = false

    private var role: FilmRole? { script.roles.first { $0.id == line.cue.role } }
    private var voice: FilmVoice? { script.voice(line) }
    private var voiceName: String {
        guard let voice else { return "选择音色" }
        return account.voices.first { $0.id == voice.id }?.name ?? voice.name
    }
    private var selected: Bool { script.current?.id == line.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                speaker
                if let role { Text(role.name).foregroundStyle(.secondary).lineLimit(1).font(.callout) }
                Spacer(minLength: 0)
                if let take = line.cue.active {
                    SpeechAudition(player: work.player, store: work.store, take: take)
                }
                Text(line.state).font(.caption)
                    .foregroundStyle(line.pending && line.cue.take != nil ? Color.orange : .secondary).fixedSize()
                actions
                Button {
                    if line.cue.silent {
                        line.cue.silent = false
                        line.checked = true
                    } else {
                        line.checked.toggle()
                    }
                    script.focus(line, scope: line.checked ? .selected : .current)
                } label: {
                    Image(systemName: line.checked && !line.cue.silent ? "checkmark.square.fill" : "square")
                        .font(.system(size: 16)).foregroundStyle(
                            line.checked && !line.cue.silent ? Color.primary : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("勾选本句参与合成")
                .accessibilityValue(line.checked ? "已勾选" : "未勾选")
                .help(line.cue.silent ? "取消静默并勾选本句" : "勾选参与生成语音")
            }
            SpeechEditor(line: line, text: line.reading) { script.focus(line) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(line.cue.silent ? 0.55 : 1)
            if let problem = work.failures[line.id] {
                Text(problem).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .overlay(alignment: .leading) {
            if selected {
                RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.19))
                    .frame(width: 2).padding(.vertical, 3).offset(x: -13)
            }
        }
        .padding(.bottom, 18)
    }

    private var speaker: some View {
        Button {
            script.focus(line)
            showSettings()
            if account.client != nil { picker = true }
        } label: {
            HStack(spacing: 7) {
                if let voice {
                    SpeechAvatar(id: voice.id, size: 16)
                } else {
                    Image(systemName: "person.crop.circle").font(.system(size: 15)).foregroundStyle(.secondary)
                }
                Text(voiceName).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 9)).foregroundStyle(.secondary)
            }.padding(.horizontal, 10).frame(height: 30).speechBorder().contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.98, hover: .none))
        .help("单独指定本句音色")
        .popover(isPresented: $picker, arrowEdge: .bottom) {
            SpeechVoicePicker(account: account, player: work.player, selected: voice?.id) { value in
                guard let catalog = account.catalog,
                    let model = catalog.models.first(where: { $0.id == script.preset.model }) ?? catalog.preferred
                else { return }
                script.choose(value, model: model, for: [line])
                if !line.cue.silent { line.checked = true }
            }
        }
    }

    private var actions: some View {
        Menu {
            Button(line.cue.take == nil ? "只生成本句…" : "本句再生成一版…") {
                script.focus(line)
                generate()
            }.disabled(line.blank || line.cue.silent)
            Button("查看配音历史") {
                script.focus(line)
                showHistory()
            }
            if let voice {
                Button("将此音色用于勾选的 \(script.selected.count) 句") {
                    script.setVoice(voice, for: script.selected)
                    script.scope = .selected
                }.disabled(script.selected.isEmpty)
            }
            Menu(role?.name ?? "指定角色") {
                Button("不指定角色") {
                    line.cue.role = nil
                    script.focus(line)
                }
                ForEach(script.roles) { item in
                    Button(item.name) {
                        script.assign(item, to: line)
                        showSettings()
                    }
                }
                Divider()
                Button("新建角色…") {
                    guard let name = work.studio?.prompt("角色名称", initial: "") else { return }
                    let role = FilmRole(name: name, voice: voice)
                    script.roles.append(role)
                    script.assign(role, to: line)
                    showSettings()
                }
            }
            if role != nil && line.cue.voice != nil {
                Button("恢复角色音色") { script.assign(role, to: line) }
            }
            Menu("插入语气标签") {
                ForEach(SpeechTags.suggestions, id: \.1) { name, tag in
                    Button("\(name)  \(tag)") {
                        script.focus(line)
                        SpeechTags.insert(tag, in: line)
                    }
                }
            }
            if line.cue.target != nil && line.reading != line.cue.text {
                Button("恢复画面原文") { line.setReading(line.cue.text) }
            }
            if let original = line.original, original.reading != line.reading {
                Button("恢复上次的朗读稿") { line.setReading(original.reading) }
            }
            Button(line.cue.silent ? "取消静默" : "设为静默") {
                line.cue.silent.toggle()
                line.checked = !line.cue.silent
            }
            if let take = line.cue.active {
                Button("导出本句 WAV…") { work.exportSpeech(take, number: page.number) }
            }
            if line.original == nil {
                Divider()
                Button("移除此段", role: .destructive) {
                    page.removeNew(line)
                    if selected { script.focus(script.visible.first) }
                }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 19, height: 23).contentShape(Rectangle())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("本句操作")
    }
}

struct SpeechAudition: View {
    @ObservedObject var player: FilmPlayback
    let store: AssetStore
    let take: FilmTake
    var body: some View {
        Button {
            player.audition(take, store: store)
        } label: {
            Image(systemName: player.playingTake == take.id ? "stop.circle.fill" : "play.circle")
                .font(.system(size: 17))
        }.buttonStyle(.plain).help("试听本句 · " + FilmClock.time(take.length))
    }
}
