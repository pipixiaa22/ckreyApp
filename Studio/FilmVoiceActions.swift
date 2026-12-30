import AppKit
import UniformTypeIdentifiers

extension FilmWorkspace {
    var selectedLines: [FilmCue] { lines.filter { checked.contains($0.id) } }

    func pickAudio(_ target: FilmImport) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = AssetRef.audioExtensions.compactMap { UTType(filenameExtension: $0) }
        switch target {
        case .role, .cue: panel.allowsMultipleSelection = true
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

    func requestJobs(ids: Set<UUID> = [], newVersion: Bool = false) {
        guard service != nil, !voices.isEmpty else {
            panel = .roles
            message = "先连接个人账号并指定角色音色。"
            return
        }
        guard queue == nil else { return }
        let eligible = lines.filter { ids.isEmpty ? $0.pending : ids.contains($0.id) }
        let here = Set(scene.cues.map(\.id))
        let ordered = eligible.filter { here.contains($0.id) } + eligible.filter { !here.contains($0.id) }
        if ordered.isEmpty {
            message = "没有需要生成的对白。"
            return
        }
        do {
            jobs = try ordered.compactMap { cue in
                guard let voice = draft.voice(cue), let model = models.first(where: { $0.id == voice.model }),
                    voices.contains(where: { $0.id == voice.id })
                else { return nil }
                return try FilmSpeechJob(cue, role: draft.role(cue), voice: voice, limit: model.limit)
            }
            guard !jobs.isEmpty else {
                panel = .roles
                message = "请为待配音的角色或单句指定可用的音色。"
                return
            }
            message = ordered.count > jobs.count ? "已跳过 \(ordered.count - jobs.count) 句未指定可用音色的对白。" : ""
            forceNew = newVersion
            panel = .generate
        } catch { problem = error.localizedDescription }
    }

    func reusable(_ job: FilmSpeechJob) -> FilmTake? {
        guard !forceNew else { return nil }
        for cue in draft.cues {
            if let version = cue.take, version.requestKey == job.key { return version }
        }
        return nil
    }
    func startQueue() {
        guard let service, queue == nil else { return }
        panel = nil
        modeHint = false
        let pending = jobs
        voiceTaskLabel = "准备配音…"
        queue = Task { [weak self, store] in
            guard let self else { return }
            defer {
                self.voiceTaskLabel = nil
                self.queue = nil
            }
            for (index, job) in pending.enumerated() {
                if Task.isCancelled { break }
                self.sync()
                self.voiceTaskLabel = "配音 \(index + 1) / \(pending.count) · \(job.roleName)"
                guard let original = self.draft.cues.first(where: { $0.id == job.id }),
                    self.playable(original), original.reading == job.reading,
                    original.chosen == job.expectedTake, original.silent == job.silent,
                    self.draft.voice(original) == job.voice
                else {
                    self.failures[job.id] = "发送前台词或音色已变更，已跳过。"
                    continue
                }
                do {
                    let take: FilmTake
                    if let hit = self.reusable(job) {
                        take = hit
                    } else {
                        take = try await job.render(service, into: store)
                    }
                    self.sync()
                    guard let current = self.draft.cues.first(where: { $0.id == job.id }) else { continue }
                    let apply =
                        current == original && self.draft.voice(current) == job.voice && current.take == nil
                        && self.playable(current) && !Task.isCancelled
                    self.editCue(job.id, apply ? "生成配音" : "保存候选配音") { line in
                        if apply {
                            line.adopt(take)
                        } else if !line.takes.contains(where: { $0.id == take.id }) {
                            line.takes.append(take)
                        }
                    }
                    self.failures[job.id] = nil
                    if pending.count == 1 && !Task.isCancelled {
                        self.message = apply ? "本句已生成，试听后可继续编辑。" : "新结果已放入候选，请试听后选择。"
                        if self.active && apply { self.player.audition(take, store: store) }
                    }
                } catch is CancellationError {
                    self.message = "已停止新请求，已提交的请求可能计费。"
                    break
                } catch {
                    self.failures[job.id] = error.localizedDescription
                    if let issue = error as? SpeechIssue, issue.stopsQueue {
                        self.problem = issue.localizedDescription
                        break
                    }
                }
            }
            if pending.count > 1 && !Task.isCancelled {
                self.message = "本次配音队列已结束，仍有 \(self.lines.filter(\.pending).count) 句待处理。"
            }
        }
    }
    func stopQueue() {
        queue?.cancel()
        message = "正在停止，已提交的请求可能计费。"
    }

    func connect(_ input: String, remember: Bool) async throws {
        let key: String
        if input.isEmpty {
            guard let stored = try FilmCredential.read() else { throw StudioError("请输入个人密钥，或取消并使用本地录音。") }
            key = stored
        } else {
            key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let client = ElevenSpeech(key: key)
        let voiceList = try await client.voices()
        let modelList = try await client.models()
        try Task.checkCancellation()
        if remember && !input.isEmpty { try FilmCredential.save(key) }
        voices = voiceList
        models = modelList
        service = client
    }
    func disconnect() {
        do {
            try FilmCredential.delete()
            service = nil
            voices = []
            models = []
        } catch { problem = error.localizedDescription }
    }
}
