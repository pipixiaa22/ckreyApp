import CoreGraphics
import Foundation

enum ExportScope: String, CaseIterable, Identifiable {
    case current = "当前页", all = "全部", specified = "指定页面"
    var id: Self { self }
}

extension Publication {
    var pageNumbers: [UUID: Int] { Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($1.id, $0 + 1) }) }
    func pagesForExport(ids: [UUID]) throws -> [PublicationPage] {
        guard !ids.isEmpty else { throw StudioError("请至少选择一页。") }
        let byID = Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let result = ids.compactMap { byID[$0] }
        guard byID.count == pages.count, ids.count == Set(ids).count, result.count == ids.count else {
            throw StudioError("选页包含重复或失效的页面，请刷新后重新选择。")
        }
        return result
    }
}

struct ExportPlan: Equatable {
    var scope: ExportScope
    private(set) var orderedIDs: [UUID]
    private(set) var previewID: UUID?
    let revision: UInt64

    init(scope: ExportScope, orderedIDs: [UUID], revision: UInt64) {
        self.scope = scope
        self.orderedIDs = orderedIDs
        self.previewID = orderedIDs.first
        self.revision = revision
    }
    var count: Int { orderedIDs.count }
    var multiple: Bool { count > 1 }
    var previewIndex: Int { orderedIDs.firstIndex { $0 == previewID } ?? 0 }
    mutating func preview(_ index: Int) {
        if orderedIDs.indices.contains(index) { previewID = orderedIDs[index] }
    }
    mutating func replace(_ ids: [UUID]) {
        orderedIDs = ids
        previewID = ids.first
    }
    mutating func toggle(_ id: UUID) {
        if orderedIDs.contains(id) { orderedIDs.removeAll { $0 == id } } else { orderedIDs.append(id) }
        previewID = orderedIDs.first
    }
    mutating func move(_ id: UUID, to index: Int) {
        guard let i = orderedIDs.firstIndex(of: id), orderedIDs.indices.contains(index), index != i else { return }
        orderedIDs.remove(at: i)
        orderedIDs.insert(id, at: index)
        previewID = orderedIDs.first
    }
    mutating func restoreOrder(in book: Publication) {
        let subset = Set(orderedIDs)
        replace(book.pages.map(\.id).filter(subset.contains))
    }
    func resolve(in book: Publication, revision: UInt64) throws -> Publication {
        guard revision == self.revision, let previewID, orderedIDs.contains(previewID) else {
            throw StudioError("工程已变化或未选页，请刷新导出计划。")
        }
        guard scope != .all || count == book.pages.count, scope != .current || count == 1 else {
            throw StudioError("导出范围已改变，请重新选择。")
        }
        return Publication(pages: try book.pagesForExport(ids: orderedIDs))
    }
    func numbers(in book: Publication, separator: String = ",") -> String {
        let byID = book.pageNumbers
        return orderedIDs.compactMap { byID[$0].map(String.init) }.joined(separator: separator)
    }

    /// Parse an inclusive range only after checking each endpoint. Character
    /// positions are one-based so errors also make sense with Chinese commas.
    static func parse(_ input: String, in book: Publication) throws -> [UUID] {
        let chars = Array(input)
        let limit = book.pages.count
        var cursor = 0
        var result = [UUID](), seen = Set<Int>()
        func failure(_ reason: String, at: Int) -> StudioError {
            StudioError("第 \(at + 1) 个字符附近\(reason)")
        }
        @discardableResult func skip() -> Bool {
            let old = cursor
            while cursor < chars.count && chars[cursor].isWhitespace { cursor += 1 }
            return cursor != old
        }
        func number() throws -> Int {
            var value = 0
            let start = cursor
            while cursor < chars.count && chars[cursor].isASCII, let n = chars[cursor].wholeNumberValue {
                guard value < limit / 10 || (value == limit / 10 && n <= limit % 10) else {
                    throw failure("页码超出 1–\(limit) 的范围。", at: start)
                }
                value = value * 10 + n
                cursor += 1
            }
            guard cursor > start else { throw failure("需要页码，不能有空项或非法字符。", at: start) }
            guard value > 0 else { throw failure("页码应从 1 开始。", at: start) }
            return value
        }
        skip()
        repeat {
            let first = try number()
            var last = first
            var space = skip()
            if cursor < chars.count && chars[cursor] == "-" {
                let dash = cursor
                cursor += 1
                skip()
                last = try number()
                guard first <= last else { throw failure("区间不能倒序。", at: dash) }
                space = skip()
            }
            for page in first...last where seen.insert(page).inserted { result.append(book.pages[page - 1].id) }
            if cursor == chars.count { break }
            if chars[cursor] == "," || chars[cursor] == "，" {
                cursor += 1
                skip()
                guard cursor < chars.count else { throw failure("缺少页码。", at: max(0, cursor - 1)) }
            } else if !space {
                throw failure("请用逗号或空格分隔页码。", at: cursor)
            }
        } while cursor < chars.count
        return result
    }
}

struct RecordedFrame {
    let clip: UUID?
    let frame: Int
}

extension PageResourceProvider {
    func renderer(_ page: PublicationPage, number: Int, playhead: RecordedFrame?, preview: Bool, active: ResourceSet = .init()) async throws
        -> Renderer
    {
        let bank = try await resources(for: page, number: number, purpose: preview ? .preview : .output, active: active)
        let videos = page.artwork.videos
        var frames = [UUID: CGImage]()
        if let active = videos.first(where: { $0.id == playhead?.clip }) ?? videos.first,
            let info = bank.movie(active.ref)
        {
            let timeline = Timeline(active.media, info)
            guard timeline.count > 0 else { throw StudioError("第 \(number) 页没有可用的视频帧。") }
            let position = (playhead?.frame ?? timeline.source(0)).bounded(0, info.count - 1)
            let seconds = timeline.position(position)
            for video in videos {
                try Task.checkCancellation()
                guard let meta = bank.movie(video.ref) else { throw StudioError("第 \(number) 页缺少视频。") }
                let plan = Timeline(video.media, meta)
                guard plan.count > 0 else { throw StudioError("第 \(number) 页没有可用的视频帧。") }
                let frame = video.id == active.id ? position : plan.frame(at: seconds)
                let decoder = MovieDecoder(meta, concurrentClips: videos.count)
                frames[video.id] = try await decoder.image(frame, reverse: plan.reverse)
            }
        }
        return Renderer(doc: page.artwork, sources: bank, frames: frames)
    }
}

struct ExportWarning: Identifiable, Equatable {
    let page: UUID
    let layer: UUID
    let number: Int
    let outputIndex: Int
    let lobe: Int
    let title: String
    let message: String
    var isOriginal = false
    var id: String { page.uuidString + layer.uuidString + (isOriginal ? "-original" : "") }

    func labeled(_ language: String, original: Bool) -> Self {
        Self(page: page, layer: layer, number: number, outputIndex: outputIndex, lobe: lobe,
             title: language + " · " + title, message: message, isOriginal: original)
    }
    static func scan(_ selected: Publication, numbers: [UUID: Int], fonts: FontInventory) -> [ExportWarning] {
        var result = [ExportWarning]()
        for (out, page) in selected.pages.enumerated() {
            for (index, element) in page.artwork.layers.reversed().enumerated() where element.pose.visible {
                guard case .bubble(let b) = element.content else { continue }
                let overflow = b.overflowingLobes
                var reasons = [String]()
                if !overflow.isEmpty {
                    let lobes = overflow.map { String($0 + 1) }.joined(separator: "、")
                    reasons.append(b.lobeCount > 0 ? "第 \(lobes) 联文字超出" : "文字超出")
                }
                if fonts.ready && !fonts.contains(b.family) { reasons.append("缺少 \(b.family)，将使用苹方（PingFang SC）") }
                if !reasons.isEmpty {
                    result.append(
                        ExportWarning(
                            page: page.id, layer: element.id, number: numbers[page.id] ?? out + 1,
                            outputIndex: out + 1, lobe: overflow.first ?? 0, title: "图层 \(index + 1) · \(b.label)",
                            message: reasons.joined(separator: "，")))
                }
            }
        }
        return result
    }
}
