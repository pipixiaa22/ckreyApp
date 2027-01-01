import CryptoKit
import Foundation
import Security

enum FilmCredential {
    private static var query: [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.mangastudio.elevenlabs",
        kSecAttrAccount as String: "personal-key",
    ] }
    static func read() throws -> String? {
        var options = query
        options[kSecReturnData as String] = true
        options[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let code = SecItemCopyMatching(options as CFDictionary, &value)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let data = value as? Data, let key = String(data: data, encoding: .utf8)
        else { throw StudioError("钥匙串未允许读取。请重新连接 ElevenLabs。") }
        return key
    }
    static func save(_ key: String) throws {
        guard !key.isEmpty, !key.contains(where: \.isWhitespace) else { throw StudioError("请输入有效的个人密钥。") }
        let new: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(new) { _, b in b } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StudioError("无法保存到本机钥匙串。") }
    }
    static func delete() throws {
        let code = SecItemDelete(query as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else { throw StudioError("无法删除钥匙串中的密钥。") }
    }
}

struct SpeechVoice: Codable, Identifiable, Equatable {
    let voice_id: String
    let name: String
    let preview_url: URL?
    let category: String?
    var labels: [String: String]?
    var description: String?
    var is_owner: Bool?
    var favorited_at_unix: Int?
    var id: String { voice_id }
    var categoryName: String {
        switch category {
        case "cloned": "克隆"
        case "generated": "设计"
        case "professional": "专业"
        case "premade": "预设"
        default: "账号音色"
        }
    }
    var personal: Bool { is_owner ?? (category == "cloned" || category == "generated") }
    func matches(_ query: String) -> Bool {
        query.isEmpty
            || [name, id, description ?? "", categoryName, labels?.values.joined(separator: " ") ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
extension SpeechVoice {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        voice_id = try values.decode(String.self, forKey: .voice_id)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? voice_id
        // An unavailable preview or optional label must not hide the rest
        // of the user's voice library.
        preview_url = try? values.decode(URL.self, forKey: .preview_url)
        category = try? values.decode(String.self, forKey: .category)
        description = try? values.decode(String.self, forKey: .description)
        labels = try? values.decode([String: String].self, forKey: .labels)
        is_owner = try? values.decode(Bool.self, forKey: .is_owner)
        favorited_at_unix = try? values.decode(Int.self, forKey: .favorited_at_unix)
    }
}
struct SpeechModel: Codable, Identifiable, Equatable {
    struct Language: Codable, Equatable { let language_id: String }
    let model_id: String
    let name: String
    let can_do_text_to_speech: Bool?
    let maximum_text_length_per_request: Int?
    let languages: [Language]?
    var can_use_style: Bool?
    var can_use_speaker_boost: Bool?
    var id: String { model_id }
    var chinese: Bool { languages?.contains { $0.language_id.lowercased().hasPrefix("zh") } == true }
    var tagged: Bool { id == "eleven_v3" || id == "eleven_v4" }
    var supportsSpeed: Bool { !id.hasPrefix("eleven_v4") }
    var limit: Int { max(1, min(maximum_text_length_per_request ?? 900, 5000)) }
}
extension SpeechModel {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        model_id = try values.decode(String.self, forKey: .model_id)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? model_id
        can_do_text_to_speech = try values.decodeIfPresent(Bool.self, forKey: .can_do_text_to_speech)
        maximum_text_length_per_request = try values.decodeIfPresent(Int.self, forKey: .maximum_text_length_per_request)
        languages = try values.decodeIfPresent([Language].self, forKey: .languages)
        can_use_style = try values.decodeIfPresent(Bool.self, forKey: .can_use_style)
        can_use_speaker_boost = try values.decodeIfPresent(Bool.self, forKey: .can_use_speaker_boost)
    }
}
struct SpeechCatalog: Codable, Equatable {
    let voices: [SpeechVoice]
    let models: [SpeechModel]
    let updated: Date
    var preferred: SpeechModel? {
        let chinese = models.filter(\.chinese)
        let options = chinese.isEmpty ? models : chinese
        return options.first { $0.id == "eleven_v4" } ?? options.first { $0.id == "eleven_v3" }
            ?? options.first { $0.id == "eleven_multilingual_v2" } ?? options.first
    }
}

struct SpeechHistoryItem: Decodable, Identifiable, Equatable {
    let history_item_id: String
    let date_unix: Int
    let voice_id: String?
    let voice_name: String?
    let model_id: String?
    let text: String?
    let content_type: String?
    var id: String { history_item_id }
    var date: Date { Date(timeIntervalSince1970: TimeInterval(date_unix)) }
}

struct SpeechHistoryPage: Decodable {
    let history: [SpeechHistoryItem]
    let has_more: Bool
    let last_history_item_id: String?
}

struct SpeechUsage: Decodable {
    let character_count: Int
    let character_limit: Int
    var remaining: Int { max(0, max(0, character_limit) - max(0, character_count)) }
}
struct SpeechResult {
    let data: Data
    let timing: FilmAlignment?
}
/// A timestamp provider need not expose voices, an account or synthesis.
protocol SpeechAlignmentProvider: Sendable {
    func align(_ file: URL, text: String) async throws -> FilmAlignment
}

protocol FilmSpeech: SpeechAlignmentProvider {
    func voices() async throws -> [SpeechVoice]
    func models() async throws -> [SpeechModel]
    func synthesize(_ text: String, voice: FilmVoice) async throws -> SpeechResult
}
enum SpeechIssue: LocalizedError {
    case access, quota, parameters, unknown, limited, invalid
    var errorDescription: String? {
        switch self {
        case .access: "无法访问 ElevenLabs。请检查密钥及音色权限。"
        case .quota: "当前套餐或剩余额度不足，请检查服务商账号。"
        case .parameters: "模型或请求参数不可用，请更换音色、模型或检查朗读稿。"
        case .unknown: "结果未知。请先检查 ElevenLabs 历史，再决定是否重试，以免重复计费。"
        case .limited: "服务限流，请稍后重试。"
        case .invalid: "无法读取服务响应，请检查本次任务记录。"
        }
    }
    var stopsQueue: Bool {
        switch self {
        case .access, .quota, .parameters, .limited, .unknown: true
        case .invalid: false
        }
    }
}

private final class SpeechNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// No credentials are encoded with a project. The client only accepts the
/// fixed HTTPS service origin, never URLs supplied by an imported document.
actor ElevenSpeech: FilmSpeech {
    private let credential: String
    private let session: URLSession
    private let delegate = SpeechNoRedirect()
    private var cachedVoices: [SpeechVoice]?
    private var cachedModels: [SpeechModel]?
    private var samples = [(key: String, data: Data)]()
    static let format = "mp3_44100_128"

    init(key: String, configuration: URLSessionConfiguration = .ephemeral) {
        credential = key
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 900
        session = URLSession(configuration: configuration)
    }
    deinit { session.invalidateAndCancel() }

    private func fetch(
        _ path: String, query: [URLQueryItem] = [], json: Data? = nil, file: URL? = nil,
        boundary: String? = nil, audio: Bool = false
    ) async throws -> Data {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.elevenlabs.io"
        parts.path = path
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url, !credential.isEmpty else { throw SpeechIssue.access }
        var request = URLRequest(url: url)
        request.setValue(credential, forHTTPHeaderField: "xi-api-key")
        request.setValue(audio ? "audio/*" : "application/json", forHTTPHeaderField: "Accept")
        let charged = file != nil || json != nil
        if charged {
            request.httpMethod = "POST"
            request.httpBody = json
            request.setValue(
                boundary.map { "multipart/form-data; boundary=\($0)" } ?? "application/json",
                forHTTPHeaderField: "Content-Type")
        }
        for attempt in 0...2 {
            try Task.checkCancellation()
            let response: URLResponse
            let data: Data
            do {
                if let file {
                    (data, response) = try await session.upload(for: request, fromFile: file, delegate: delegate)
                } else {
                    (data, response) = try await session.data(for: request, delegate: delegate)
                }
            } catch {
                try Task.checkCancellation()
                if charged { throw SpeechIssue.unknown }
                throw StudioError("无法连接 ElevenLabs，请检查网络。")
            }
            guard let http = response as? HTTPURLResponse else { throw SpeechIssue.invalid }
            switch http.statusCode {
            case 200..<300: return data
            case 401, 403:
                struct ErrorBody: Decodable {
                    struct Detail: Decodable { var status: String? }
                    var detail: Detail
                }
                let status = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.detail.status
                if status == "quota_exceeded" || status == "paid_plan_required" { throw SpeechIssue.quota }
                throw SpeechIssue.access
            case 402: throw SpeechIssue.quota
            case 429:
                guard attempt < 2 else { throw SpeechIssue.limited }
                let header = http.value(forHTTPHeaderField: "Retry-After")
                var retry = pow(2.0, Double(attempt))
                if let header {
                    if let delay = Double(header) {
                        retry = max(retry, delay)
                    } else {
                        let formatter = DateFormatter()
                        formatter.locale = Locale(identifier: "en_US_POSIX")
                        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
                        guard let date = formatter.date(from: header) else { throw SpeechIssue.limited }
                        retry = max(retry, date.timeIntervalSinceNow)
                    }
                }
                guard retry.isFinite, retry <= 120 else { throw SpeechIssue.limited }
                try await Task.sleep(for: .seconds(retry))
            case 400..<500: throw SpeechIssue.parameters
            default: throw charged ? SpeechIssue.unknown : SpeechIssue.invalid
            }
        }
        throw SpeechIssue.limited
    }

    func voices() async throws -> [SpeechVoice] {
        if let cachedVoices { return cachedVoices }
        let list = try await fetchVoices()
        cachedVoices = list
        return list
    }
    private func fetchVoices() async throws -> [SpeechVoice] {
        struct Page: Decodable {
            let voices: [SpeechVoice]
            let has_more: Bool
            let next_page_token: String?
        }
        var result = [SpeechVoice]()
        var token: String?
        var seen = Set<String>()
        var unique = Set<String>()
        repeat {
            var items = [
                URLQueryItem(name: "page_size", value: "100"), .init(name: "include_total_count", value: "false"),
            ]
            if let token { items.append(URLQueryItem(name: "next_page_token", value: token)) }
            let data = try await fetch("/v2/voices", query: items)
            let page = try JSONDecoder().decode(Page.self, from: data)
            result.append(contentsOf: page.voices.filter { Self.validID($0.id) && unique.insert($0.id).inserted })
            token = page.has_more ? page.next_page_token : nil
            if page.has_more {
                guard let token, !token.isEmpty, seen.insert(token).inserted, seen.count < 500 else {
                    throw SpeechIssue.invalid
                }
            }
        } while token != nil
        return result
    }
    func models() async throws -> [SpeechModel] {
        if let cachedModels { return cachedModels }
        let list = try await fetchModels()
        cachedModels = list
        return list
    }
    private func fetchModels() async throws -> [SpeechModel] {
        let data = try await fetch("/v1/models")
        var unique = Set<String>()
        return try JSONDecoder().decode([SpeechModel].self, from: data).filter {
            $0.can_do_text_to_speech == true && !$0.id.isEmpty && unique.insert($0.id).inserted
        }
    }

    // Publish both lists together. Failed refreshes leave the previous pair usable.
    func restoreCatalog(_ catalog: SpeechCatalog) {
        cachedVoices = catalog.voices
        cachedModels = catalog.models
    }

    func reloadCatalog() async throws -> SpeechCatalog {
        let voices = try await fetchVoices()
        let models = try await fetchModels()
        try Task.checkCancellation()
        guard !models.isEmpty else { throw StudioError("账号没有可用的文本转语音模型，请检查模型读取权限。") }
        cachedVoices = voices
        cachedModels = models
        samples.removeAll()
        return SpeechCatalog(voices: voices, models: models, updated: Date())
    }

    func usage() async throws -> SpeechUsage {
        try JSONDecoder().decode(SpeechUsage.self, from: await fetch("/v1/user/subscription"))
    }

    func history(after cursor: String?) async throws -> SpeechHistoryPage {
        var query = [URLQueryItem(name: "source", value: "TTS"), .init(name: "page_size", value: "50")]
        if let cursor { query.append(.init(name: "start_after_history_item_id", value: cursor)) }
        return try JSONDecoder().decode(SpeechHistoryPage.self, from: await fetch("/v1/history", query: query))
    }

    func historyAudio(_ id: String) async throws -> Data {
        guard Self.validID(id) else { throw SpeechIssue.parameters }
        let key = "history-\(id)"
        if let hit = cachedSample(key) { return hit }
        let data = try await fetch("/v1/history/\(id)/audio", audio: true)
        guard !data.isEmpty, data.count <= 128 * 1024 * 1024 else { throw SpeechIssue.invalid }
        rememberSample(data, for: key)
        return data
    }

    /// The provider's public CDN must never receive the API key.
    func preview(_ voice: SpeechVoice) async throws -> Data {
        guard let url = voice.preview_url, url.scheme == "https", url.host != nil else { throw SpeechIssue.invalid }
        let key = url.absoluteString
        if let hit = cachedSample(key) { return hit }
        let (data, response) = try await session.data(from: url)
        try Task.checkCancellation()
        guard response.url?.scheme == "https", let http = response as? HTTPURLResponse,
            (200..<300).contains(http.statusCode), !data.isEmpty, data.count <= 16 * 1024 * 1024
        else { throw SpeechIssue.invalid }
        rememberSample(data, for: key)
        return data
    }

    private func cachedSample(_ key: String) -> Data? {
        guard let index = samples.firstIndex(where: { $0.key == key }) else { return nil }
        let hit = samples.remove(at: index)
        samples.append(hit)
        return hit.data
    }

    private func rememberSample(_ data: Data, for key: String) {
        let limit = 32 * 1024 * 1024
        guard data.count <= limit else { return }
        samples.removeAll { $0.key == key }
        var total = samples.reduce(data.count) { $0 + $1.data.count }
        while samples.count >= 24 || total > limit { total -= samples.removeFirst().data.count }
        samples.append((key, data))
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128
            && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
    }

    private struct Times: Decodable {
        let characters: [String]
        let character_start_times_seconds: [Double]
        let character_end_times_seconds: [Double]
        func converted(normalized: Bool) -> FilmAlignment? {
            let starts = character_start_times_seconds
            let ends = character_end_times_seconds
            guard !characters.isEmpty, starts.count == characters.count, ends.count == starts.count else { return nil }
            var units = [FilmAlignment.Unit]()
            for i in characters.indices {
                guard (0...43200).contains(starts[i]), (starts[i]...43200).contains(ends[i]),
                    starts[i] >= (i == 0 ? 0 : starts[i - 1]), !characters[i].isEmpty
                else { return nil }
                units.append(
                    .init(text: characters[i], start: FilmClock.samples(starts[i]), end: FilmClock.samples(ends[i])))
            }
            return FilmAlignment(units: units, normalized: normalized)
        }
    }
    static func payload(_ text: String, voice: FilmVoice) throws -> Data {
        guard voice.valid, Self.validID(voice.id) else { throw SpeechIssue.parameters }
        let level = voice.model == "eleven_v3" ? (voice.stability * 2).rounded() / 2 : voice.stability
        var settings: [String: Any] = ["stability": level, "similarity_boost": voice.similarity]
        if !voice.model.hasPrefix("eleven_v4") {
            settings["speed"] = voice.speed
            settings["style"] = voice.style
            settings["use_speaker_boost"] = voice.speakerBoost
        }
        let body: [String: Any] = [
            "text": text, "model_id": voice.model,
            "voice_settings": settings,
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    func synthesize(_ text: String, voice: FilmVoice) async throws -> SpeechResult {
        let body = try Self.payload(text, voice: voice)
        let bytes = try await fetch(
            "/v1/text-to-speech/\(voice.id)/with-timestamps",
            query: [.init(name: "output_format", value: Self.format)],
            json: body)
        struct Audio: Decodable { let audio_base64: Data }
        struct Original: Decodable { let alignment: Times? }
        struct Normalized: Decodable { let normalized_alignment: Times? }
        let decoder = JSONDecoder()
        guard let audio = try? decoder.decode(Audio.self, from: bytes), !audio.audio_base64.isEmpty else {
            throw SpeechIssue.unknown
        }
        let original = (try? decoder.decode(Original.self, from: bytes))?.alignment?.converted(normalized: false)
        let normalized = (try? decoder.decode(Normalized.self, from: bytes))?.normalized_alignment?.converted(
            normalized: true)
        return SpeechResult(data: audio.audio_base64, timing: original ?? normalized)
    }
    func align(_ file: URL, text: String) async throws -> FilmAlignment {
        let boundary = "manga-" + UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".multipart")
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size < 1_000_000_000,
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw StudioError("请将所选录音裁至 1 GB 以内，并检查临时空间。") }
        defer { try? FileManager.default.removeItem(at: url) }
        let out = try FileHandle(forWritingTo: url)
        let input = try FileHandle(forReadingFrom: file)
        defer {
            try? input.close()
            try? out.close()
        }
        try out.write(
            contentsOf: Data(
                ("--\(boundary)\r\nContent-Disposition: form-data; name=\"text\"\r\n\r\n"
                    + text
                    + "\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n"
                    + "Content-Type: audio/wav\r\n\r\n").utf8))
        while let block = try input.read(upToCount: 131072), !block.isEmpty {
            try Task.checkCancellation()
            try out.write(contentsOf: block)
        }
        try out.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        try out.close()
        let data = try await fetch("/v1/forced-alignment", file: url, boundary: boundary)
        struct Word: Decodable {
            var text: String
            var start: Double
            var end: Double
            var loss: Double?
            func converted() throws -> FilmAlignment.Unit {
                guard (0...43200).contains(start), (start...43200).contains(end) else { throw SpeechIssue.invalid }
                return .init(text: text, start: FilmClock.samples(start), end: FilmClock.samples(end), loss: loss)
            }
        }
        struct Response: Decodable {
            let characters: [Word]
            let words: [Word]?
            let loss: Double?
        }
        let body = try JSONDecoder().decode(Response.self, from: data)
        return try FilmAlignment(
            units: body.characters.map { try $0.converted() },
            words: body.words?.map { try $0.converted() } ?? [], loss: body.loss)
    }
}
