import Combine
import CryptoKit
import Foundation

/// One encrypted catalog for the key saved on this Mac. The key itself, provider
/// history, audio and project text never enter the cache. Opening a different
/// account cannot expose the previous catalog, even after an interrupted save.
struct SpeechCatalogCache: Sendable {
    static let standardURL = URL.cachesDirectory.appendingPathComponent("MangaStudio/ElevenLabs/catalog-v1")
    let url: URL

    static func secret(for key: String) -> SymmetricKey {
        SymmetricKey(data: SHA256.hash(data: Data(("mangastudio.catalog.v1\u{0}" + key).utf8)))
    }

    func read(using secret: SymmetricKey) throws -> SpeechCatalog {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, (1...64 * 1024 * 1024).contains(size)
        else { throw SpeechIssue.invalid }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
        let data = try AES.GCM.open(box, using: secret)
        return try JSONDecoder().decode(SpeechCatalog.self, from: data)
    }

    func save(_ catalog: SpeechCatalog, using secret: SymmetricKey) throws {
        let folder = url.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(catalog)
        guard let encrypted = try AES.GCM.seal(data, using: secret).combined, encrypted.count <= 64 * 1024 * 1024
        else { throw SpeechIssue.invalid }
        try encrypted.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func remove() throws {
        do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
    }
}

/// Shared by this studio's video projects. Loading the editor can restore a
/// saved connection, but only an explicit connect/refresh can call the network.
@MainActor final class SpeechAccount: ObservableObject {
    struct Credentials: Sendable {
        var read: @Sendable () throws -> String? = { try PersonalAPIKey.elevenLabs.read() }
        var save: @Sendable (String) throws -> Void = { try PersonalAPIKey.elevenLabs.save($0) }
        var delete: @Sendable () throws -> Void = { try PersonalAPIKey.elevenLabs.delete() }
    }

    @Published private(set) var client: ElevenSpeech?
    @Published private(set) var catalog: SpeechCatalog?
    @Published private(set) var loading = false
    @Published private(set) var cached = false
    @Published private(set) var notice = ""
    @Published private(set) var usage: SpeechUsage?
    @Published private(set) var usageDate: Date?
    @Published private(set) var history: [SpeechHistoryItem]?
    @Published private(set) var historyCursor: String?
    @Published private(set) var historyLoading = false
    private var secret: SymmetricKey?
    private let cache: SpeechCatalogCache
    private let keys: Credentials
    private let makeClient: (String) -> ElevenSpeech
    private var attemptedRestore = false
    var remembered: Bool { secret != nil }
    var voices: [SpeechVoice] { catalog?.voices ?? [] }
    var models: [SpeechModel] { catalog?.models ?? [] }

    init(
        url: URL = SpeechCatalogCache.standardURL, keys: Credentials = Credentials(),
        makeClient: @escaping (String) -> ElevenSpeech = { ElevenSpeech(key: $0) }
    ) {
        cache = SpeechCatalogCache(url: url)
        self.keys = keys
        self.makeClient = makeClient
    }

    func restore() async {
        guard client == nil, !loading, !attemptedRestore, FileManager.default.fileExists(atPath: cache.url.path)
        else { return }
        attemptedRestore = true
        do { try await connect("", remember: true, offline: true) } catch is CancellationError {
            attemptedRestore = false
        } catch { notice = "无法恢复上次的音色，请使用已保存的密钥重新连接。" }
    }

    func connect(_ input: String, remember: Bool, offline: Bool = false) async throws {
        guard !loading else { return }
        loading = true
        notice = ""
        defer { loading = false }
        let key: String
        if input.isEmpty {
            let stored = try await Task.detached { [keys] in try keys.read() }.value
            guard let stored else { throw StudioError("未找到已保存的密钥，请输入个人 API Key。") }
            key = stored
        } else {
            key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw StudioError("请输入有效的个人 API Key。")
        }
        try Task.checkCancellation()
        let client = makeClient(key)
        let secret = remember || input.isEmpty ? SpeechCatalogCache.secret(for: key) : nil
        let existing = await Task.detached { [cache] in secret.flatMap { try? cache.read(using: $0) } }.value
        let result: SpeechCatalog
        if let existing {
            await client.restoreCatalog(existing)
            result = existing
        } else {
            guard !offline else { throw SpeechIssue.invalid }
            result = try await client.reloadCatalog()
        }
        try Task.checkCancellation()
        if remember && !input.isEmpty {
            try await Task.detached { [keys] in try keys.save(key) }.value
        }
        clearRemoteData()
        self.secret = secret
        self.client = client
        catalog = result
        cached = existing != nil
        if existing == nil { await persist(result) }
    }

    func refresh() async throws {
        guard let client, !loading else { return }
        loading = true
        notice = ""
        defer { loading = false }
        let result = try await client.reloadCatalog()
        try Task.checkCancellation()
        catalog = result
        cached = false
        await persist(result)
    }

    private func persist(_ value: SpeechCatalog) async {
        guard let secret else { return }
        do {
            try await Task.detached(priority: .utility) { [cache] in try cache.save(value, using: secret) }.value
        } catch {
            notice = "已连接，未能在本机缓存音色。请检查磁盘空间和权限。"
        }
    }

    func fetchUsage() async throws {
        guard let client else { return }
        let result = try await client.usage()
        try Task.checkCancellation()
        guard client === self.client else { return }
        usage = result
        usageDate = Date()
    }

    func invalidateUsage() {
        guard usage != nil else { return }
        usage = nil
        usageDate = nil
    }

    func fetchHistory(more: Bool = false) async throws {
        guard let client, !historyLoading, !more || historyCursor != nil else { return }
        let cursor = more ? historyCursor : nil
        historyLoading = true
        defer { if client === self.client { historyLoading = false } }
        let page = try await client.history(after: cursor)
        try Task.checkCancellation()
        guard client === self.client else { return }
        var seen = Set<String>()
        let previous = more ? history ?? [] : []
        history = (previous + page.history).filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        historyCursor = page.has_more && page.last_history_item_id != cursor ? page.last_history_item_id : nil
    }

    private func clearRemoteData() {
        invalidateUsage()
        history = nil
        historyCursor = nil
        historyLoading = false
    }

    func disconnect(removeSaved: Bool) throws {
        guard !loading else { return }
        if removeSaved { try keys.delete() }
        client = nil
        catalog = nil
        secret = nil
        cached = false
        attemptedRestore = true
        notice = ""
        clearRemoteData()
        if removeSaved { try cache.remove() }
    }
}
