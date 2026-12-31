import AppKit
import SwiftUI

struct SpeechHistory: View {
    @ObservedObject var work: FilmWorkspace
    @ObservedObject var account: SpeechAccount
    @ObservedObject var player: FilmPlayback
    let script: SpeechScript
    @State private var cloud = false
    @State private var search = ""
    @State private var voice = ""
    @State private var model = ""
    @State private var days = 0
    @State private var issue = ""
    @State private var fetching: String?
    @State private var request: Task<Void, Never>?
    @State private var pending: Entry?

    private struct Entry: Identifiable {
        let take: FilmTake?
        let remote: SpeechHistoryItem?
        let location: String
        var id: String { take?.id.uuidString ?? remote?.id ?? "" }
        var name: String { take?.voice?.name ?? remote?.voice_name ?? take?.clips.first?.source.name ?? "配音" }
        var voiceID: String { take?.voice?.id ?? remote?.voice_id ?? name }
        var text: String { take?.transcript ?? remote?.text ?? "" }
        var model: String { take?.voice?.model ?? remote?.model_id ?? "本地录音" }
        var date: Date? { take?.createdAt ?? remote?.date }
        var dateLabel: String {
            guard let date else { return "更早的版本" }
            if Calendar.current.isDateInToday(date) { return "今天" }
            if Calendar.current.isDateInYesterday(date) { return "昨天" }
            return date.formatted(date: .abbreviated, time: .omitted)
        }
    }

    private var entries: [Entry] {
        if cloud { return (account.history ?? []).map { Entry(take: nil, remote: $0, location: "ElevenLabs") } }
        var seen = Set<UUID>()
        var items = [Entry]()
        for page in script.pages {
            for (i, row) in page.rows.enumerated() {
                for take in row.cue.takes.reversed() where seen.insert(take.id).inserted {
                    items.append(Entry(take: take, remote: nil, location: "第 \(page.number) 页 · 第 \(i + 1) 句"))
                }
            }
        }
        return items.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private func matches(_ item: Entry) -> Bool {
        if !voice.isEmpty && item.name != voice || !model.isEmpty && item.model != model { return false }
        if days > 0 {
            guard let date = item.date, Date().timeIntervalSince(date) < Double(days) * 86400 else { return false }
        }
        return search.isEmpty
            || [item.text, item.name, item.location, item.model].contains {
                $0.localizedCaseInsensitiveContains(search)
            }
    }

    var body: some View {
        let all = entries
        let items = all.filter(matches)
        VStack(alignment: .leading, spacing: 12) {
            SpeechSearch(placeholder: "搜索历史…", query: $search)
            HStack(spacing: 6) {
                filter("音色", values: Set(all.map(\.name)), selection: $voice)
                filter("模型", values: Set(all.map(\.model)), selection: $model)
                Menu {
                    Button("全部日期") { days = 0 }
                    ForEach([1, 7, 30], id: \.self) { value in Button("近 \(value) 天") { days = value } }
                } label: {
                    chip("日期", selected: days != 0)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                Spacer(minLength: 1)
                if cloud && account.client != nil {
                    Button {
                        fetch()
                    } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
                    }.buttonStyle(.plain).help("刷新 ElevenLabs 历史").disabled(account.historyLoading)
                }
            }
            Picker("历史来源", selection: $cloud) {
                Text("当前项目").tag(false)
                Text("ElevenLabs").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
                .onChange(of: cloud) { _, _ in
                    request?.cancel()
                    fetching = nil
                    player.stopAudition()
                    voice = ""
                    model = ""
                    days = 0
                    issue = ""
                }
            if let page = script.focusedPage, let row = script.current,
                let index = page.rows.firstIndex(where: { $0.id == row.id })
            {
                Text("应用到第 \(page.number) 页 · 第 \(index + 1) 句").font(.caption).foregroundStyle(.secondary)
            }
            if !issue.isEmpty {
                Text(issue).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if cloud && account.history == nil {
                        remoteHint
                    } else if items.isEmpty {
                        Text(all.isEmpty ? (cloud ? "账号暂无语音历史。" : "生成或导入配音后，可在这里试听和复用。") : "没有匹配的记录。")
                            .font(.callout).foregroundStyle(.secondary).padding(.top, 36)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, entry in
                            if index == 0 || items[index - 1].dateLabel != entry.dateLabel {
                                Text(entry.dateLabel).font(.caption.weight(.medium))
                                    .padding(.horizontal, 11).padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                                    .frame(maxWidth: .infinity).padding(.top, 7)
                            }
                            row(entry)
                        }
                    }
                    if cloud && account.historyLoading {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(12)
                    } else if cloud && account.historyCursor != nil {
                        Button("加载更多") { fetch(more: true) }.buttonStyle(.link).frame(maxWidth: .infinity).padding(12)
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 21).padding(.bottom, 12)
        .alert(
            "采用这条历史配音？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { item in
            Button("取消", role: .cancel) {}
            Button("应用到当前句") { apply(item) }
        } message: { item in
            Text("会将当前句的朗读稿改为「\(item.text.prefix(80))」，保留画面文字和原录音。")
        }
        .onDisappear {
            request?.cancel()
            player.stopAudition()
        }
    }

    private var remoteHint: some View {
        VStack(spacing: 13) {
            Image(systemName: "clock.arrow.circlepath").font(.title).foregroundStyle(.secondary)
            Text(account.client == nil ? "请先在设置中连接账号。" : "按需读取账号中的文本转语音记录。需要历史读取权限，列表仅保留在本次会话中。")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if account.client != nil {
                Button("读取账号历史") { fetch() }.disabled(account.historyLoading)
            }
        }.padding(.vertical, 28).frame(maxWidth: .infinity)
    }

    private func filter(_ title: String, values: Set<String>, selection: Binding<String>) -> some View {
        Menu {
            Button("全部" + title) { selection.wrappedValue = "" }
            ForEach(values.sorted(), id: \.self) { value in
                Button {
                    selection.wrappedValue = value
                } label: {
                    if selection.wrappedValue == value { Label(value, systemImage: "checkmark") } else { Text(value) }
                }
            }
        } label: {
            chip(title, selected: !selection.wrappedValue.isEmpty)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help(selection.wrappedValue.isEmpty ? "按\(title)筛选" : selection.wrappedValue)
    }
    private func chip(_ name: String, selected: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: selected ? "checkmark" : "plus").font(.caption)
            Text(name).font(.callout.weight(.medium))
        }.padding(.horizontal, 7).frame(height: 24).speechBorder(selected, radius: 6).fixedSize()
    }

    private func row(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.text.isEmpty ? entry.name : entry.text).lineLimit(2).help(entry.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                SpeechAvatar(id: entry.voiceID, size: 14)
                Text(entry.name).lineLimit(1)
                Text("· " + entry.location).lineLimit(1)
            }.foregroundStyle(.secondary).font(.caption)
            HStack(spacing: 10) {
                if let take = entry.take {
                    SpeechAudition(player: player, store: work.store, take: take)
                    Text(FilmClock.time(take.length)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
                    Button {
                        work.exportSpeech(take, number: nil)
                    } label: {
                        Image(systemName: "arrow.down.to.line")
                    }
                    .buttonStyle(.plain).help("导出此版本 WAV")
                } else if fetching == entry.id {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        remote(entry, target: nil)
                    } label: {
                        Image(systemName: player.playingSample == entry.id ? "stop.circle.fill" : "play.circle").font(
                            .title3)
                    }.buttonStyle(.plain).help("试听这条历史语音")
                }
                Spacer(minLength: 0)
                if let current = script.current {
                    if let take = entry.take, current.cue.active?.id == take.id {
                        Text("已采用").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("应用") {
                            if current.blank || current.reading == entry.text || entry.text.isEmpty {
                                apply(entry)
                            } else {
                                pending = entry
                            }
                        }.controlSize(.small).disabled(fetching != nil)
                    }
                }
            }
        }.padding(.vertical, 9).padding(.horizontal, 3)
    }

    private func fetch(more: Bool = false) {
        issue = ""
        request?.cancel()
        fetching = nil
        request = Task {
            do { try await account.fetchHistory(more: more) } catch {
                if !Task.isCancelled { issue = "读取失败，请检查网络和密钥的历史读取权限。" }
            }
        }
    }

    private func apply(_ entry: Entry) {
        guard let target = script.current else { return }
        if let take = entry.take { target.use(take) } else { remote(entry, target: target) }
    }

    private func remote(_ entry: Entry, target: SpeechLine?) {
        guard let client = account.client, let item = entry.remote else { return }
        let reading = target?.reading
        let version = target?.cue
        if let target, target.blank, entry.text.isEmpty {
            issue = "这条历史语音没有朗读稿，请先为当前句输入文字。"
            return
        }
        request?.cancel()
        fetching = nil
        let stop = target == nil && player.playingSample == entry.id
        player.stopAudition()
        if stop { return }
        fetching = entry.id
        issue = ""
        request = Task {
            defer { if !Task.isCancelled { fetching = nil } }
            do {
                let data = try await client.historyAudio(item.id)
                try Task.checkCancellation()
                guard client === account.client else { return }
                guard let target else {
                    try player.sample(data, id: entry.id)
                    return
                }
                let source = try await Self.ingest(data, store: work.store)
                try Task.checkCancellation()
                guard client === account.client, target === script.current, reading == target.reading,
                    version == target.cue
                else {
                    issue = "当前句已改变，请重新应用。"
                    return
                }
                var take = FilmTake(
                    clips: [FilmClip(source)], transcript: entry.text.isEmpty ? target.reading : entry.text,
                    createdAt: item.date)
                if let id = item.voice_id, let model = item.model_id, !id.isEmpty && !model.isEmpty {
                    take.voice = FilmVoice(id: id, name: entry.name, model: model)
                }
                target.use(take)
            } catch { if !Task.isCancelled { issue = speechError(error) } }
        }
    }

    nonisolated static func ingest(_ data: Data, store: AssetStore) async throws -> FilmSource {
        let ext = data.starts(with: Data("RIFF".utf8)) ? "wav" : "mp3"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).\(ext)")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url, options: .withoutOverwriting)
        var source = try FilmAudio.ingest(url, into: store)
        source.name = "ElevenLabs 历史配音.\(ext)"
        return source
    }
}
