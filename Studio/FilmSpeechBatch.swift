import Foundation

/// Freeze the send list at review time. If the source of a duplicate is
/// changed or skipped during rendering, never turn it into an unreviewed POST.
struct FilmSpeechBatch: Identifiable {
    enum Source {
        case send
        case cached(FilmTake)
        case duplicate(UUID)
    }
    struct Item: Identifiable {
        let job: FilmSpeechJob
        let original: FilmCue
        let voice: FilmVoice
        let location: String
        let source: Source
        var id: UUID { job.id }
        var outgoing: Bool {
            if case .send = source { return true }
            return false
        }
    }

    let id = UUID()
    let items: [Item]
    var outgoing: [Item] { items.filter(\.outgoing) }
    var characters: Int { outgoing.reduce(0) { $0 + $1.job.characters } }
    var requests: Int { outgoing.reduce(0) { $0 + $1.job.chunks.count } }
    var replacing: Int { items.filter { $0.job.expectedTake != nil }.count }
    var unsupportedTags: Bool {
        items.contains {
            $0.outgoing && !$0.job.voice.usesTags && !SpeechTags.ranges($0.job.reading).isEmpty
        }
    }

    init(
        draft: FilmDraft, ids: Set<UUID>, catalog: SpeechCatalog, numbers: [UUID: Int],
        store: AssetStore, forceNew: Bool = false
    ) throws {
        guard !ids.isEmpty else { throw StudioError("请勾选要生成语音的台词。") }
        let voices = Set(catalog.voices.map(\.id))
        let models = Dictionary(uniqueKeysWithValues: catalog.models.map { ($0.id, $0) })
        var reusable = [String: [FilmTake]]()
        if !forceNew {
            for cue in draft.cues {
                for take in cue.takes.reversed() {
                    if let key = take.requestKey { reusable[key, default: []].append(take) }
                }
            }
        }
        func match(_ job: FilmSpeechJob, in cue: FilmCue) -> FilmTake? {
            guard let versions = reusable[job.key] else { return nil }
            func usable(_ take: FilmTake) -> Bool {
                guard take.requestKey == job.key, take.transcript == job.reading,
                    var voice = take.voice
                else { return false }
                voice.name = job.voice.name
                return voice == job.voice
                    && take.refs.allSatisfy { ref in
                        guard let url = try? store.url(ref) else { return false }
                        return FileManager.default.isReadableFile(atPath: url.path)
                    }
            }
            if let chosen = cue.take, usable(chosen) { return chosen }
            return versions.first(where: usable)
        }
        var result = [Item]()
        var sent = [String: UUID]()
        for scene in draft.scenes {
            for (index, cue) in scene.cues.enumerated() where ids.contains(cue.id) && !cue.silent {
                let location = "第 \(numbers[scene.page] ?? 0) 页 · 第 \(index + 1) 句"
                guard let selected = draft.voice(cue), let model = models[selected.model], voices.contains(selected.id)
                else {
                    throw StudioError("\(location)还没有可用的音色或模型。请先选择音色。")
                }
                var voice = selected
                voice.use(model)
                let job = try FilmSpeechJob(cue, role: draft.role(cue), voice: voice, limit: model.limit)
                let source: Source
                if let take = match(job, in: cue) {
                    source = .cached(take)
                } else if let first = sent[job.key], !forceNew {
                    source = .duplicate(first)
                } else {
                    source = .send
                    sent[job.key] = cue.id
                }
                result.append(Item(job: job, original: cue, voice: selected, location: location, source: source))
            }
        }
        guard result.count == ids.count else { throw StudioError("所选台词包含静默或已移除的句子，请重新选择。") }
        items = result
    }
}
