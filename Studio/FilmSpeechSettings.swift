import SwiftUI

struct SpeechSettings: View {
    @ObservedObject var work: FilmWorkspace
    @ObservedObject var account: SpeechAccount
    @Bindable var script: SpeechScript
    @State private var picker = false

    private var settings: FilmVoice {
        if script.scope == .role { return script.role?.voice ?? script.preset }
        return script.targets.first.flatMap(script.voice) ?? script.preset
    }
    private var voice: SpeechVoice? {
        let id = settings.id
        return account.voices.first { $0.id == id }
    }
    private var model: SpeechModel? {
        let id = settings.model
        return account.models.first { $0.id == id } ?? account.catalog?.preferred
    }
    private var mixed: Bool {
        let ids = Set(script.targets.map { script.voice($0)?.id })
        return ids.count > 1
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 21) {
                if account.client == nil {
                    SpeechConnectView(account: account)
                } else {
                    range
                    voiceControl
                    if let model {
                        modelControl(model)
                        parameters(model)
                    }
                    Divider()
                    cacheStatus
                }
            }
            .padding(.horizontal, 21).padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var range: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("应用范围").fontWeight(.medium)
                Spacer()
                Text(rangeName).lineLimit(1).foregroundStyle(.secondary).font(.callout)
            }
            HStack(spacing: 3) {
                ForEach(SpeechScript.Scope.allCases, id: \.self) { scope in
                    Button {
                        script.scope = scope
                        script.preset = settings
                    } label: {
                        Text(scope.rawValue).font(.callout.weight(script.scope == scope ? .semibold : .regular))
                            .frame(maxWidth: .infinity).frame(height: 27)
                            .background(
                                script.scope == scope ? Color(nsColor: .textBackgroundColor) : .clear,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(scope == .role && script.role == nil || scope == .selected && script.selected.isEmpty)
                    .accessibilityAddTraits(script.scope == scope ? .isSelected : [])
                }
            }.padding(3).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
        }
    }
    private var rangeName: String {
        switch script.scope {
        case .selected: return "已勾选 \(script.selected.count) 句"
        case .current: return script.focusedPage.map { "第 \($0.number) 页" } ?? ""
        case .role: return (script.role?.name ?? "") + " · 全片"
        }
    }

    private var voiceControl: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("音色").fontWeight(.medium)
            Button {
                picker = true
            } label: {
                HStack(spacing: 9) {
                    if mixed {
                        Image(systemName: "person.2")
                    } else if let voice {
                        SpeechAvatar(id: voice.id, size: 24)
                    } else {
                        Image(systemName: "person.wave.2").foregroundStyle(.secondary)
                    }
                    Text(mixed ? "多种音色" : voice?.name ?? "选择音色").lineLimit(1)
                    Spacer(minLength: 3)
                    Image(systemName: "chevron.up.chevron.down").foregroundStyle(.secondary).font(.caption)
                }.padding(.horizontal, 12).frame(height: 43).speechBorder().contentShape(Rectangle())
            }.buttonStyle(.plain)
                .disabled(script.current == nil || model == nil || account.voices.isEmpty)
                .popover(isPresented: $picker, arrowEdge: .leading) {
                    SpeechVoicePicker(account: account, player: work.player, selected: mixed ? nil : voice?.id) {
                        value in
                        if let model { script.choose(value, model: model) }
                    }
                }
            if account.voices.isEmpty {
                Text("账号内暂无音色。添加音色后，请刷新列表。").foregroundStyle(.orange).font(.callout)
            } else if !mixed && voice == nil && !settings.id.isEmpty {
                Text("原音色不在当前账号中，请重新选择。").foregroundStyle(.orange).font(.callout)
            } else if script.scope == .current, let voice, let model {
                let missing = script.selected.filter { script.voice($0) == nil }
                if !missing.isEmpty {
                    Button("也用于其余 \(missing.count) 句未选音色的台词") {
                        script.choose(voice, model: model, for: missing)
                    }.buttonStyle(.link).font(.callout)
                }
            } else if script.scope == .role {
                Text("为该角色设置默认音色。其他单独指定音色的句子会保留。")
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary).font(.caption)
            }
        }
    }

    private func modelControl(_ model: SpeechModel) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("模型").fontWeight(.medium)
            Menu {
                ForEach(account.models) { item in
                    Button {
                        script.adjust { $0.use(item) }
                    } label: {
                        let title = item.name + (item.chinese ? " · 中文" : "")
                        if item.id == model.id { Label(title, systemImage: "checkmark") } else { Text(title) }
                    }
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "waveform").font(.title3)
                    Text(model.name).lineLimit(1)
                    Spacer(minLength: 2)
                    if model.tagged {
                        Text("标签").font(.caption2.weight(.medium)).foregroundStyle(Color.purple)
                            .padding(.horizontal, 6).padding(.vertical, 3).background(
                                .purple.opacity(0.09), in: Capsule())
                    }
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 12).frame(height: 41).speechBorder()
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            if !model.chinese && model.languages?.isEmpty == false {
                Text("模型未列出中文支持。").font(.caption).foregroundStyle(.orange)
            }
            if !account.models.contains(where: { $0.id == settings.model }) && !settings.model.isEmpty {
                Text("原模型不可用，请重新指定模型。").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private func parameters(_ model: SpeechModel) -> some View {
        if model.supportsSpeed {
            parameter("语速", value: settings.speed ?? 1, range: 0.7...1.2, low: "慢", high: "快") { speed in
                script.adjust { if !$0.model.hasPrefix("eleven_v4") { $0.speed = speed == 1 ? nil : speed } }
            }
        }
        if model.id == "eleven_v3" {
            VStack(alignment: .leading, spacing: 10) {
                Text("稳定性").fontWeight(.medium)
                Picker(
                    "稳定性",
                    selection: Binding(
                        get: { (settings.stability * 2).rounded() / 2 },
                        set: { value in
                            script.adjust { $0.stability = value }
                        })
                ) {
                    Text("创意").tag(0.0)
                    Text("自然").tag(0.5)
                    Text("稳健").tag(1.0)
                }.labelsHidden().pickerStyle(.segmented)
            }
        } else {
            parameter("稳定性", value: settings.stability, low: "更多变化", high: "更稳定") { level in
                script.adjust { $0.stability = $0.model == "eleven_v3" ? (level * 2).rounded() / 2 : level }
            }
        }
        parameter("相似度", value: settings.similarity, low: "低", high: "高") { level in
            script.adjust { $0.similarity = level }
        }
        if model.supportsSpeed && model.can_use_style == true {
            parameter("风格夸张度", value: settings.style ?? 0, low: "无", high: "强烈") { level in
                script.adjust { $0.style = level == 0 ? nil : level }
            }
        }
        if model.supportsSpeed && model.can_use_speaker_boost == true {
            Toggle(
                "增强说话者相似度",
                isOn: Binding(
                    get: { settings.speakerBoost ?? true },
                    set: { enabled in
                        script.adjust { $0.speakerBoost = enabled }
                    })
            ).toggleStyle(.switch).controlSize(.small)
        }
        Button {
            script.adjust {
                $0.stability = 0.5
                $0.similarity = 0.75
                $0.speed = nil
                $0.style = nil
                $0.speakerBoost = nil
            }
        } label: {
            Label("重置参数", systemImage: "arrow.counterclockwise").foregroundStyle(.secondary)
        }.buttonStyle(.plain).font(.callout)
    }

    private func parameter(
        _ name: String, value: Double, range: ClosedRange<Double> = 0...1, low: String, high: String,
        set: @escaping (Double) -> Void
    ) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(name).fontWeight(.medium)
                Spacer()
                Text(
                    String(
                        format: range.lowerBound == 0 ? "%.0f%%" : "%.2f×", range.lowerBound == 0 ? value * 100 : value)
                )
                .monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { value }, set: { set(($0 * 100).rounded() / 100) }), in: range)
                .tint(.primary).accessibilityLabel(name)
            HStack {
                Text(low)
                Spacer()
                Text(high)
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private var cacheStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let catalog = account.catalog {
                Text("\(catalog.voices.count) 个音色 · \(catalog.models.count) 个模型")
                Text(
                    (account.cached ? "本机缓存 · " : "更新于 ")
                        + catalog.updated.formatted(date: .abbreviated, time: .shortened))
                Text("点击顶部刷新按钮更新列表。")
            }
            if !account.notice.isEmpty { Text(account.notice).foregroundStyle(.orange) }
        }.font(.caption).foregroundStyle(.secondary)
    }
}
