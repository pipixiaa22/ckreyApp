import Foundation

/// Cloud Translation Basic v2. Never put a credential or manuscript in a URL.
struct GoogleTranslation: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let transport: Transport
    init(transport: @escaping Transport = { try await GoogleTranslation.send($0) }) { self.transport = transport }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 90
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request, delegate: NoRedirect())
    }

    private struct Response: Decodable {
        struct Body: Decodable {
            struct Translation: Decodable { let translatedText: String }
            let translations: [Translation]
        }
        let data: Body
    }

    func translate(_ texts: [String], key: String) async throws -> [String] {
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw StudioError("请填写有效的 Google Cloud API 密钥。")
        }
        var request = URLRequest(url: URL(string: "https://translation.googleapis.com/language/translate/v2")!)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "source": "zh-CN", "target": "en", "format": "text", "q": texts
        ])
        let data: Data, response: URLResponse
        do {
            try Task.checkCancellation()
            (data, response) = try await transport(request)
            try Task.checkCancellation()
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw StudioError("无法连接 Google 翻译，请检查网络或手动填写英文。")
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 400, 401, 403: throw StudioError("Google 拒绝了请求，请检查密钥、Cloud Translation API 和结算设置。")
        case 429: throw StudioError("Google 翻译额度或频率已达上限，请稍后重试。")
        default: throw StudioError("Google 翻译服务暂不可用，请稍后重试。")
        }
        guard let json = try? JSONDecoder().decode(Response.self, from: data),
              json.data.translations.count == texts.count else { throw StudioError("译文数量不匹配，未应用本批结果。") }
        let result = json.data.translations.map(\.translatedText)
        guard !result.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw StudioError("Google 返回了空译文，未应用本批结果。")
        }
        return result
    }
}
