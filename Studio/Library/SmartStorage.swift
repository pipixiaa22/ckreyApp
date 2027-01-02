import Foundation
import Observation

@MainActor @Observable final class SmartStorage {
    struct Options: Codable, Equatable {
        var automatic = false
        var days = 7
        var history = true
        var caches = true
        var pinned: Set<String> = []
    }

    private let defaults: UserDefaults
    private let key: String
    private var job: Task<Void, Never>?
    private(set) var progress: Double?
    private(set) var message = ""
    private(set) var revision = 0
    var target: Project? {
        didSet { if oldValue?.id != target?.id && job == nil { message = "" } }
    }
    var options: Options {
        didSet {
            guard options != oldValue else { return }
            defaults.set(try? JSONEncoder().encode(options), forKey: key)
            defaults.removeObject(forKey: key + ".lastRun")
            message = ""
            cancel()
        }
    }

    init(library: Library, preferences: UserDefaults) {
        let domain = "studio.storage.v1." + library.root.standardizedFileURL.path
        defaults = preferences
        key = domain
        options = preferences.data(forKey: domain).flatMap { try? JSONDecoder().decode(Options.self, from: $0) } ?? Options()
    }

    func opened(_ id: String) {
        defaults.set(Date(), forKey: key + ".opened." + id)
    }

    func togglePin(_ id: String) {
        if options.pinned.contains(id) { options.pinned.remove(id) }
        else { options.pinned.insert(id) }
    }

    func cancel() {
        job?.cancel()
    }

    func stop() async {
        cancel()
        await job?.value
    }

    func monitor(_ studio: Studio) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            guard studio.storage === self else { return }
            guard options.automatic, !studio.editing, studio.sheet == nil, studio.busy == nil, studio.catalogTask == nil,
                  !ProcessInfo.processInfo.isLowPowerModeEnabled else { continue }
            if let previous = defaults.object(forKey: key + ".lastRun") as? Date,
               (0..<86400).contains(Date().timeIntervalSince(previous)) { continue }
            start(studio, scope: .automatic)
        }
    }

    func start(_ studio: Studio, scope: StorageRules.Scope, previewOnly: Bool = false) {
        guard job == nil, studio.busy == nil, studio.catalogTask == nil else { return }
        let library = studio.library
        var rules = StorageRules(scope: scope, days: options.days, history: options.history,
                                 caches: options.caches, protected: options.pinned)
        if let project = studio.project {
            rules.protected.insert(project.id)
            rules.excluded = Set(studio.publication.refs.map(\.asset))
        }
        if let interrupted = studio.interruptedProject { rules.protected.insert(interrupted.id) }
        for project in studio.projects {
            if let date = defaults.object(forKey: key + ".opened." + project.id) as? Date {
                rules.recent[project.id] = date.timeIntervalSince1970
            }
        }
        progress = 0
        message = previewOnly ? "正在无损试压，不会写入素材…" : "正在优化项目库…"
        job = Task { [weak self, rules] in
            guard let self else { return }
            defer {
                progress = nil
                job = nil
                if !previewOnly { revision &+= 1 }
            }
            let worker = Task.detached(priority: .utility) { [weak self] in
                try library.optimize(rules, previewOnly: previewOnly) { [weak self] done, total in
                    guard total > 0, done % max(1, total / 100) == 0 else { return }
                    Task { @MainActor [weak self] in
                        if let self, self.job != nil { self.progress = Double(done) / Double(total) }
                    }
                }
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                   onCancel: { worker.cancel() })
                try Task.checkCancellation()
                if case .automatic = scope { defaults.set(Date(), forKey: key + ".lastRun") }
                let size = ByteCountFormatter.string(fromByteCount: result.saved, countStyle: .file)
                message = result.saved == 0 ? "本次没有可节省的空间。" :
                    "\(previewOnly ? "预计可节省" : "本次减少") \(size) · \(result.images) 张图片"
                if result.thumbnails > 0 { message += " · 含重复预览" }
                if result.caches > 0 { message += " · 含转码缓存" }
                if result.failed > 0 { message += " · \(result.failed) 项未完成，请检查原件或磁盘空间。" }
                if !previewOnly && !studio.editing { library.assets.decoded.trimIdleOriginals() }
            } catch is CancellationError {
                message = previewOnly ? "已停止试压。" : "已停止，已完成的优化保留。"
            } catch {
                message = "优化未完成 · " + error.localizedDescription
            }
        }
    }
}
