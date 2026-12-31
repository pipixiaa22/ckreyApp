import AppKit
import SwiftUI

struct SpeechPrimary: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(scheme == .dark ? Color.black : .white)
            .padding(.horizontal, 15).frame(height: 35)
            .background(scheme == .dark ? Color.white : Color(white: 0.07), in: RoundedRectangle(cornerRadius: 10))
            .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.68 : 1)
            .contentShape(Rectangle())
    }
}

extension View {
    func speechBorder(_ selected: Bool = false, radius: CGFloat = 9) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(Color.primary.opacity(selected ? 0.54 : 0.14), lineWidth: 1).allowsHitTesting(false)
        }
    }
}

struct SpeechAvatar: View {
    let id: String
    var size: CGFloat = 19
    var body: some View {
        let seed = id.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
        let hue = Double((seed * 137) % 360) / 360
        Circle()
            .fill(
                RadialGradient(
                    colors: [
                        Color(hue: hue, saturation: 0.18, brightness: 1),
                        Color(hue: hue, saturation: 0.57, brightness: 0.86),
                        Color(hue: (hue + 0.1).truncatingRemainder(dividingBy: 1), saturation: 0.59, brightness: 0.48),
                        Color(white: 0.13),
                    ],
                    center: .topLeading, startRadius: 0, endRadius: size)
            )
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.06)))
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct SpeechSearch: View {
    let placeholder: String
    @Binding var query: String
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(placeholder, text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help("清除搜索")
            }
        }.padding(.horizontal, 10).frame(height: 32).speechBorder()
    }
}

struct SpeechConnectView: View {
    @ObservedObject var account: SpeechAccount
    @State private var key = ""
    @State private var remember = true
    @State private var error = ""
    @State private var request: Task<Void, Never>?
    @State private var removing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Image(systemName: "waveform").font(.title3.weight(.medium))
                Text("连接 ElevenLabs").font(.headline)
                Spacer()
                if account.loading { ProgressView().controlSize(.small) }
            }
            Text("使用个人 API Key 读取账号中的音色和模型。连接后就能试听并为台词选音色。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("输入 ElevenLabs API Key", text: $key)
                .textFieldStyle(.plain).padding(10).speechBorder()
                .onSubmit { if !key.isEmpty && !account.loading { connect(saved: false) } }
            Toggle("保存至此 Mac 的钥匙串", isOn: $remember).controlSize(.regular)
            Button {
                connect(saved: false)
            } label: {
                Text("连接账号").frame(maxWidth: .infinity)
            }
            .buttonStyle(SpeechPrimary()).disabled(account.loading || key.isEmpty)
            Button {
                connect(saved: true)
            } label: {
                Label("使用已保存的密钥", systemImage: "key").frame(maxWidth: .infinity).frame(height: 33).speechBorder()
            }.buttonStyle(.plain).disabled(account.loading)
            if !error.isEmpty || !account.notice.isEmpty {
                Text(error.isEmpty ? account.notice : error)
                    .foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Link("获取 API Key ↗", destination: URL(string: "https://elevenlabs.io/app/settings/api-keys")!)
                Spacer()
                Button("删除本机密钥") { removing = true }.buttonStyle(.plain).disabled(account.loading)
            }.font(.callout).foregroundStyle(.secondary)
            Divider()
            Label {
                Text(remember ? "密钥只存入钥匙串，音色和模型加密缓存在本机。生成前可核对发送内容。" : "仅本次会话使用密钥和音色列表。不会覆盖已保存的密钥。")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lock")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .alert("删除此 Mac 的密钥和音色缓存？", isPresented: $removing) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                do {
                    try account.disconnect(removeSaved: true)
                    key = ""
                    error = ""
                } catch { self.error = error.localizedDescription }
            }
        } message: {
            Text("项目里的配音和朗读稿会保留。")
        }
        .onDisappear {
            key = ""
            request?.cancel()
        }
    }
    private func connect(saved: Bool) {
        error = ""
        request = Task {
            do {
                try await account.connect(saved ? "" : key, remember: saved || remember)
                key = ""
            } catch is CancellationError {} catch { self.error = speechError(error) }
        }
    }
}

func speechError(_ error: Error) -> String {
    if error is DecodingError { return "无法读取服务返回的数据，请稍后刷新。" }
    return error.localizedDescription
}

struct SpeechAccountMenu: View {
    @ObservedObject var work: FilmWorkspace
    @ObservedObject var account: SpeechAccount
    @State private var request: Task<Void, Never>?
    @State private var error = ""
    @State private var removing = false
    private var busy: Bool { account.loading || work.voiceTaskLabel != nil }
    var body: some View {
        HStack(spacing: 7) {
            if account.loading {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    refresh()
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 25, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(busy).help("从 ElevenLabs 刷新音色和模型")
                    .accessibilityLabel("刷新音色和模型")
            }
            Circle().fill(.green).frame(width: 7, height: 7)
            Menu {
                if let catalog = account.catalog {
                    Text("\(catalog.voices.count) 个音色 · \(catalog.models.count) 个合成模型")
                    Text("上次更新 " + catalog.updated.formatted(date: .abbreviated, time: .shortened))
                }
                Button("刷新音色和模型") { refresh() }
                Divider()
                Button("断开连接") { disconnect(remove: false) }
                if account.remembered {
                    Button("断开并删除本机密钥…", role: .destructive) { removing = true }
                }
            } label: {
                Text("ElevenLabs").fontWeight(.medium)
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(busy)
        }
        .alert("断开并删除本机密钥？", isPresented: $removing) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { disconnect(remove: true) }
        } message: {
            Text("删除本机钥匙串中的 API Key 和音色缓存。已应用的配音仍能离线使用。")
        }
        .alert("ElevenLabs", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("知道了") { error = "" }
        } message: {
            Text(error)
        }
        .onDisappear { request?.cancel() }
    }
    private func disconnect(remove: Bool) {
        do {
            work.player.stopAudition()
            try account.disconnect(removeSaved: remove)
        } catch { self.error = error.localizedDescription }
    }
    private func refresh() {
        request = Task {
            do { try await account.refresh() } catch is CancellationError {} catch {
                self.error = speechError(error) + "\n仍在使用上次的音色和模型。"
            }
        }
    }
}

struct SpeechVoicePicker: View {
    @ObservedObject var account: SpeechAccount
    @ObservedObject var player: FilmPlayback
    let selected: String?
    let choose: (SpeechVoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var filter = 0
    @State private var loading: String?
    @State private var task: Task<Void, Never>?
    @State private var issue = ""
    @FocusState private var searching: Bool

    private var voices: [SpeechVoice] {
        account.voices.filter { voice in
            voice.matches(query)
                && (filter == 0 || (filter == 1 && voice.personal)
                    || (filter == 2 && voice.category == "premade") || (filter == 3 && voice.favorited_at_unix != nil))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("选择音色").font(.headline)
                Spacer()
                Text("\(voices.count) 个音色").font(.callout).foregroundStyle(.secondary)
            }
            SpeechSearch(placeholder: "搜索名称、语言或音色 ID", query: $query).focused($searching)
            Picker("分类", selection: $filter) {
                Text("全部").tag(0)
                Text("我的音色").tag(1)
                Text("预设").tag(2)
                Text("收藏").tag(3)
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(voices) { voice in
                        HStack(spacing: 8) {
                            Button {
                                choose(voice)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    SpeechAvatar(id: voice.id, size: 28)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(voice.name).fontWeight(.medium).lineLimit(1)
                                        let detail = ["language", "gender", "accent"].compactMap { voice.labels?[$0] }
                                        Text(([voice.categoryName] + detail).joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    if voice.id == selected { Image(systemName: "checkmark").fontWeight(.semibold) }
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(voice.description ?? voice.name)
                            if voice.preview_url?.scheme == "https" {
                                Button {
                                    preview(voice)
                                } label: {
                                    if loading == voice.id {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(
                                            systemName: player.playingSample == voice.id ? "stop.circle" : "play.circle"
                                        ).font(.title3)
                                    }
                                }.buttonStyle(.plain).help("试听\(voice.name)的已有样本").frame(width: 24)
                            }
                        }
                        .padding(9).background(
                            Color.primary.opacity(voice.id == selected ? 0.06 : 0),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .studioHover(.tile(8))
                    }
                }
            }.frame(height: 275)
                .overlay {
                    if voices.isEmpty { Text("没有匹配的音色").foregroundStyle(.secondary) }
                }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).font(.caption) }
        }
        .padding(17).frame(width: 342)
        .onAppear { searching = true }
        .onDisappear {
            task?.cancel()
            player.stopAudition()
        }
    }

    private func preview(_ voice: SpeechVoice) {
        guard let client = account.client else { return }
        task?.cancel()
        let stop = player.playingSample == voice.id || loading == voice.id
        player.stopAudition()
        loading = nil
        guard !stop else { return }
        loading = voice.id
        issue = ""
        task = Task {
            defer { if !Task.isCancelled { loading = nil } }
            do {
                let data = try await client.preview(voice)
                try Task.checkCancellation()
                guard client === account.client else { return }
                try player.sample(data, id: voice.id)
            } catch {
                if !Task.isCancelled { issue = "此音色暂时没有可用的试听样本。" }
            }
        }
    }
}
