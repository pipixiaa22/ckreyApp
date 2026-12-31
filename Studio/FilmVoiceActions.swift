import AppKit
import UniformTypeIdentifiers

extension FilmWorkspace {
    var selectedLines: [FilmCue] { lines.filter { checked.contains($0.id) } }

    func pickAudio(_ target: FilmImport) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = AssetRef.audioExtensions.compactMap { UTType(filenameExtension: $0) }
        switch target {
        case .role, .cue, .effect: panel.allowsMultipleSelection = true
        default: panel.allowsMultipleSelection = false
        }
        panel.prompt = "导入"
        guard panel.runModal() == .OK else { return }
        ingest(panel.urls, into: target)
    }
    func ingest(_ urls: [URL], into target: FilmImport) {
        guard !urls.isEmpty, !loading else { return }
        player.pause()
        let sorted = urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        loading = true
        loadingAudio = Task { [weak self, store] in
            defer { self?.loading = false }
            do {
                let task = Task.detached(priority: .userInitiated) {
                    try sorted.map { url in
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        return try FilmAudio.ingest(url, into: store)
                    }
                }
                let recordings = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                try Task.checkCancellation()
                self?.route(recordings, target: target)
            } catch is CancellationError {} catch { self?.problem = error.localizedDescription }
        }
    }
    func cancelImport() { loadingAudio?.cancel() }

    func route(_ recordings: [FilmSource], target: FilmImport) {
        guard let first = recordings.first else { return }
        modeHint = false
        switch target {
        case .effect:
            let at = player.head
            let items = recordings.map { FilmEffect(clip: FilmClip($0), offset: at) }
            edit("添加音效") { $0.effects = ($0.effects ?? []) + items }
            effectID = items.first?.id
            showTimeline = true
            showEffects = true
            panel = .effects
        case .music:
            edit("添加配乐") { $0.music = FilmMusic(clip: FilmClip(first)) }
            showTimeline = true
            panel = .music
        case .split(let ids):
            splitIDs = ids
            splitSource = first
            panel = .split
        case .replace(let id, let index):
            guard let old = draft.cues.first(where: { $0.id == id })?.take else { return }
            do {
                let version = try FilmRecording.replace(first, in: old, index: index)
                editCue(id, "替换录音片段") { $0.adopt(version) }
            } catch { problem = error.localizedDescription }
        case .append(let id, let offset):
            guard var cue = draft.cues.first(where: { $0.id == id }) else { return }
            do {
                try FilmRecording.append(FilmClip(first), at: offset, to: &cue)
                editCue(id, "追加分段配音") { $0 = cue }
            } catch { problem = error.localizedDescription }
        case .role(let role):
            mappingIDs = lines.filter { $0.role == role && $0.pending }.map(\.id)
            pendingSources = recordings
            panel = .assign
        case .cue(let selected):
            if let selected, recordings.count == 1, playableID(selected) {
                editCue(selected, "绑定配音") { FilmRecording.bind(first, to: &$0) }
                selectCue(selected, seek: false)
                if let version = cue?.take { player.audition(version, store: store) }
                return
            }
            let eligible = checked.isEmpty ? lines : selectedLines
            let drop = selected.flatMap { id in eligible.firstIndex { $0.id == id } } ?? 0
            mappingIDs = eligible.dropFirst(drop).filter(\.pending).map(\.id)
            pendingSources = recordings
            panel = .assign
        }
    }

    func playableID(_ id: UUID) -> Bool {
        lines.contains { $0.id == id }
    }
    func applyMapping(_ assignments: [UUID?]) {
        let sources = pendingSources
        guard assignments.compactMap({ $0 }).count == Set(assignments.compactMap { $0 }).count else {
            problem = "每句只能选一段录音。需要多段时，请在句内追加。"
            return
        }
        edit("分配录音") { next in
            for (i, source) in sources.enumerated() {
                if assignments.indices.contains(i), let id = assignments[i], playableID(id) {
                    next.edit(id) { FilmRecording.bind(source, to: &$0) }
                    next.inbox.removeAll { $0.ref == source.ref }
                } else if !next.inbox.contains(where: { $0.ref == source.ref }) {
                    next.inbox.append(source)
                }
            }
        }
        pendingSources = []
        panel = nil
    }

    func swap(_ a: UUID, _ b: UUID) {
        guard let first = draft.cues.first(where: { $0.id == a }), let second = draft.cues.first(where: { $0.id == b }),
            let left = first.take, let right = second.take
        else { return }
        edit("交换录音") { value in
            value.edit(a) { $0.adopt(right) }
            value.edit(b) { $0.adopt(left) }
        }
    }

    func openSpeech(ids: Set<UUID>? = nil) {
        guard queue == nil else { return }
        speechSelection = ids ?? (checked.isEmpty ? nil : checked)
        ordering = nil
        assigningRole = nil
        player.stopAudition()
        panel = .speech
    }

    /// Single-line shortcut. If anything needs configuring, keep the intended
    /// selection and open the full editor instead of dropping lines silently.
    func requestJobs(ids: Set<UUID> = [], newVersion: Bool = false) {
        guard queue == nil else { return }
        let targets = Set(lines.filter { !$0.silent && (ids.isEmpty ? $0.pending : ids.contains($0.id)) }.map(\.id))
        guard !targets.isEmpty else {
            message = "没有需要生成的对白。"
            return
        }
        guard let catalog = account.catalog, service != nil else {
            openSpeech(ids: targets)
            return
        }
        do {
            speechBatch = try FilmSpeechBatch(
                draft: draft, ids: targets, catalog: catalog, numbers: book.pageNumbers, store: store,
                forceNew: newVersion)
            panel = .generate
        } catch { openSpeech(ids: targets) }
    }

    func startQueue(_ review: FilmSpeechBatch? = nil, replaceExisting: Bool = false) {
        guard let service, let batch = review ?? speechBatch, queue == nil else { return }
        if panel == .generate { panel = nil }
        speechBatch = nil
        modeHint = false
        message = ""
        problem = nil
        voiceTaskLabel = "准备配音…"
        let ids = Set(batch.items.map(\.id))
        failures = failures.filter { !ids.contains($0.key) }
        queue = Task { [weak self, store] in
            guard let self else { return }
            defer {
                self.voiceTaskLabel = nil
                self.queue = nil
            }
            var rendered = [UUID: FilmTake]()
            var applied = 0
            var candidates = 0
            for (index, item) in batch.items.enumerated() {
                if Task.isCancelled { break }
                self.sync()
                let job = item.job
                self.voiceTaskLabel = "配音 \(index + 1) / \(batch.items.count) · \(item.location)"
                guard let at = self.draft.location(job.id),
                    self.playable(item.original), self.draft.scenes[at.scene].cues[at.cue] == item.original,
                    self.draft.voice(item.original) == item.voice
                else {
                    self.failures[job.id] = "发送前台词或音色已变更，已跳过。"
                    continue
                }
                do {
                    switch item.source {
                    case .cached(let hit): rendered[job.id] = hit
                    case .duplicate(let id):
                        guard let hit = rendered[id] else {
                            throw StudioError("相同台词未完成，本句未重复发送。")
                        }
                        rendered[job.id] = hit
                    case .send:
                        self.account.invalidateUsage()
                        rendered[job.id] = try await job.render(service, into: store)
                    }
                } catch is CancellationError {
                    break
                } catch {
                    self.failures[job.id] = error.localizedDescription
                    if let issue = error as? SpeechIssue, issue.stopsQueue {
                        self.problem = issue.localizedDescription
                        break
                    }
                }
            }
            // A batch (including any responses received before cancellation)
            // is one undo step. Keep later edits and previous recordings intact.
            self.sync()
            let items = Dictionary(uniqueKeysWithValues: batch.items.map { ($0.id, $0) })
            if !rendered.isEmpty {
                self.edit("应用配音") { draft in
                    for i in draft.scenes.indices {
                        for j in draft.scenes[i].cues.indices {
                            var cue = draft.scenes[i].cues[j]
                            guard let take = rendered[cue.id], let item = items[cue.id] else { continue }
                            if cue == item.original && draft.voice(cue) == item.voice && self.playable(cue)
                                && (cue.take == nil || replaceExisting)
                            {
                                cue.adopt(take)
                                applied += 1
                            } else if !cue.takes.contains(where: { $0.id == take.id }) {
                                cue.takes.append(take)
                                candidates += 1
                            }
                            draft.scenes[i].cues[j] = cue
                        }
                    }
                }
            }
            let remaining = batch.items.count - applied - candidates
            var parts = ["已应用 \(applied) 句"]
            if candidates > 0 { parts.append("已保留 \(candidates) 条候选") }
            if remaining > 0 { parts.append("\(remaining) 句未应用") }
            if Task.isCancelled { parts.append("已停止，已提交的请求可能计费") }
            self.message = parts.joined(separator: " · ")
            if batch.items.count == 1, applied == 1, self.active, !Task.isCancelled, let take = rendered.values.first {
                // A pending plan reload resets the player. Start only once it is ready.
                await self.auditionAfterReload(take)
            }
        }
    }

    func stopQueue() {
        queue?.cancel()
        message = "正在停止，已提交的请求可能计费。"
    }
}

extension FilmWorkspace {
    func exportSpeech(_ take: FilmTake? = nil, number: Int? = nil) {
        let snapshot = plan
        guard take != nil || snapshot?.sounds.isEmpty == false else {
            problem = "当前没有可导出的配音。"
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        let title = number.map { "第\($0)页" } ?? (take == nil ? "全片" : "单句")
        panel.nameFieldStringValue = title + "配音.wav"
        panel.prompt = "保存配音"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { [weak self, store] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try atomicOutput(url) { file in
                        if let take {
                            try FilmAudio.writeWAV(take.clips, from: store, to: file)
                        } else if let snapshot {
                            try FilmAudio.writeVoices(snapshot, from: store, to: file)
                        }
                    }
                }.value
                self?.message = "已导出 " + url.lastPathComponent
            } catch { self?.problem = error.localizedDescription }
        }
    }
}
