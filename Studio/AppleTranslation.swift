import Foundation
import Translation

enum EnglishEngine: String, CaseIterable {
    case apple = "Apple 本地翻译"
    case google = "Google 翻译"
}

struct EnglishTranslationJob: Identifiable {
    let id = UUID()
    let lines: [EnglishLine]

    static func batches(_ inputs: [String]) throws -> [[String]] {
        var batches = [[String]](), chunk = [String](), seen = Set<String>(), length = 0
        for text in inputs where seen.insert(text).inserted {
            let count = text.unicodeScalars.count
            guard count <= 5000 else { throw StudioError("单条文字超过 5000 字符，请手动填写这一条译文。") }
            if chunk.count == 128 || length + count > 5000 {
                batches.append(chunk)
                chunk.removeAll(keepingCapacity: true)
                length = 0
            }
            chunk.append(text)
            length += count
        }
        if !chunk.isEmpty { batches.append(chunk) }
        return batches
    }
}

/// Only used inside the lifetime of the SwiftUI translation task.
struct AppleTranslation {
    static let source = Locale.Language(identifier: "zh-Hans")
    static let target = Locale.Language(identifier: "en")
    let status: () async -> LanguageAvailability.Status
    let prepare: () async throws -> Void
    let responses: ([String]) async throws -> [TranslationSession.Response]

    static func availability() async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: source, to: target)
    }

    static func local(_ session: TranslationSession) -> Self {
        Self(status: availability, prepare: { try await session.prepareTranslation() },
             responses: { texts in
                 let requests = texts.enumerated().map {
                     TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
                 }
                 return try await session.translations(from: requests)
             })
    }

    // A single line break inside a Chinese sentence often just fits the
    // original balloon. Keep paragraph breaks and sentence boundaries.
    static func input(_ source: String) -> String {
        source.replacingOccurrences(
            of: #"(?<=[\p{Han}，、])\h*(?:\r\n|\n|\r)\h*(?=\p{Han})"#,
            with: "", options: .regularExpression)
    }

    @MainActor func translate(_ texts: [String]) async throws -> [String] {
        let results = try await responses(texts.map(Self.input))
        // Never attach a partial or reordered response to the wrong bubble.
        var ordered = Array(repeating: "", count: texts.count)
        let mismatch = StudioError("Apple 返回的译文与原句不匹配，未应用本批结果。请重试。")
        guard results.count == texts.count else { throw mismatch }
        for result in results {
            guard let id = result.clientIdentifier, let i = Int(id), texts.indices.contains(i),
                  ordered[i].isEmpty, !result.targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw mismatch }
            ordered[i] = result.targetText
        }
        return ordered
    }
}
