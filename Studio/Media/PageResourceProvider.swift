import CoreGraphics
import Foundation
import ImageIO

enum ResourcePurpose: Hashable {
    case editing, thumbnail, cover, singleCover, preview, output
    case film(Int), strip(Int)
    var maximum: Int? {
        switch self {
        case .editing, .output: nil
        case .thumbnail: 256
        case .cover: 640
        case .singleCover: 1024
        case .preview: 1600
        case .film(let edge), .strip(let edge): edge
        }
    }
    var priority: Int {
        switch self {
        case .editing: 4
        case .output, .preview, .film, .strip: 3
        case .singleCover, .cover: 2
        case .thumbnail: 1
        }
    }
}

/// Immutable disk identity. Never use a cached raster as proof that the asset
/// is still present. In particular, switching libraries must not reuse a file
/// with the same name from a disconnected drive.
struct ResourceKey: Hashable {
    let path: String
    let length: Int
    let modified: Date
    let purpose: ResourcePurpose
    init(_ url: URL, _ purpose: ResourcePurpose) throws {
        path = url.path
        let fields = try URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let size = fields.fileSize, size > 0, let date = fields.contentModificationDate else {
            throw StudioError("找不到素材 \(url.lastPathComponent)")
        }
        length = size
        modified = date
        self.purpose = purpose
    }
    var cacheID: String { "\(path)|\(length)|\(modified.timeIntervalSince1970)|\(purpose)" }
}

final class ImageMemory: @unchecked Sendable {
    private final class Box {
        let source: SourceImage
        let background: CanvasBackground?
        init(_ source: SourceImage, background: CanvasBackground? = nil) {
            self.source = source
            self.background = background
        }
    }
    private let images = NSCache<NSString, Box>()
    private let backgrounds = NSCache<NSString, Box>()
    private let previews = NSCache<NSString, Box>()
    private let pressure = DispatchSource.makeMemoryPressureSource(
        eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility))
    private let lock = NSLock()
    private var constrained = false
    var canPrefetch: Bool { lock.withLock { !constrained } }

    init() {
        images.totalCostLimit = 80 * 1024 * 1024
        images.countLimit = 12
        backgrounds.totalCostLimit = 16 * 1024 * 1024
        backgrounds.countLimit = 2
        previews.totalCostLimit = 64 * 1024 * 1024
        previews.countLimit = 64
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            self.handlePressure(!self.pressure.data.contains(.normal))
        }
        pressure.resume()
    }
    deinit { pressure.cancel() }
    static let purge = Notification.Name("MangaStudio.purgeDecodedImages")
    func trimIdleOriginals() { images.removeAllObjects() }

    func handlePressure(_ high: Bool) {
        lock.withLock { constrained = high }
        if high {
            images.removeAllObjects()
            previews.removeAllObjects()
            backgrounds.removeAllObjects()
            NotificationCenter.default.post(name: Self.purge, object: self)
            Filters.shared.clear()
        }
    }
    /// Window-sized backgrounds cannot evict cover and film proxies.
    func prepare(_ request: CanvasBackground, source: SourceImage) {
        guard canPrefetch, !Task.isCancelled, let version = source.version,
            let image = try? request.render(source), !Task.isCancelled, canPrefetch
        else { return }
        let small = SourceImage(image: image, version: version, previewOnly: true)
        if let last = backgrounds.object(forKey: "canvas"), last.background?.page != request.page {
            backgrounds.removeObject(forKey: "canvas")
            backgrounds.setObject(
                last, forKey: "previous-canvas",
                cost: last.source.image.bytesPerRow * last.source.image.height)
        }
        backgrounds.setObject(
            Box(small, background: request), forKey: "canvas",
            cost: image.bytesPerRow * image.height)
    }
    func background(_ request: CanvasBackground, version: String) -> CGImage? {
        for key: NSString in ["canvas", "previous-canvas"] {
            if let cached = backgrounds.object(forKey: key), cached.background == request,
                cached.source.version == version
            {
                return cached.source.image
            }
        }
        return nil
    }
    func cached(_ key: ResourceKey) -> SourceImage? {
        (key.purpose.maximum == nil ? images : previews).object(forKey: key.cacheID as NSString)?.source
    }
    /// The current canvas already owns these pixels. Count only *idle*
    /// originals against the 80 MiB limit, never both references to a page.
    func activate(_ bank: ResourceSet) {
        for source in bank.values.values where !source.previewOnly {
            if let version = source.version { images.removeObject(forKey: version as NSString) }
        }
    }
    func park(_ bank: ResourceSet, excluding required: Set<AssetRef> = []) {
        guard canPrefetch else { return }
        for (ref, source) in bank.values where !required.contains(ref) && !source.previewOnly {
            guard let version = source.version else { continue }
            let cost = source.image.bytesPerRow * source.image.height
            if cost <= images.totalCostLimit { images.setObject(Box(source), forKey: version as NSString, cost: cost) }
        }
    }
    func remember(_ source: SourceImage, key: ResourceKey) {
        // An export processes one complete page at a time. It must not keep
        // the previous full-size page alive or evict the working canvas.
        guard key.purpose != .output, canPrefetch else { return }
        let cache = key.purpose.maximum == nil ? images : previews
        let cost = source.image.bytesPerRow * source.image.height
        if cost <= cache.totalCostLimit { cache.setObject(Box(source), forKey: key.cacheID as NSString, cost: cost) }
    }

}

/// All consumers share two decoding slots. Queued canvas requests precede
/// prefetches. Cancelling one thumbnail cannot cancel another subscriber.
private actor DecodeQueue {
    static let shared = DecodeQueue()
    private typealias Waiter = CheckedContinuation<SourceImage, Error>
    private struct Job {
        let decode: @Sendable () async throws -> SourceImage
        var waiters: [UUID: Waiter]
        var priority: Int
        var task: Task<Void, Never>?
    }
    private var jobs = [ResourceKey: Job]()
    private var pending = [ResourceKey]()
    private var active = 0
    private func enqueue(_ key: ResourceKey, priority: Int) {
        let index = pending.firstIndex { (jobs[$0]?.priority ?? 0) < priority } ?? pending.endIndex
        pending.insert(key, at: index)
    }
    func request(
        _ key: ResourceKey, speculative: Bool = false, decode: @escaping @Sendable () async throws -> SourceImage
    ) async throws
        -> SourceImage
    {
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                let priority = speculative ? 0 : key.purpose.priority
                if let job = jobs[key] {
                    jobs[key]?.waiters[id] = waiter
                    if job.priority < priority {
                        jobs[key]?.priority = priority
                        if job.task == nil {
                            pending.removeAll { $0 == key }
                            enqueue(key, priority: priority)
                        }
                    }
                } else {
                    jobs[key] = Job(decode: decode, waiters: [id: waiter], priority: priority)
                    enqueue(key, priority: priority)
                    start()
                }
            }
        } onCancel: {
            Task { await self.cancel(key, id) }
        }
    }
    private func cancel(_ key: ResourceKey, _ id: UUID) {
        jobs[key]?.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
        if jobs[key]?.waiters.isEmpty == true {
            if let task = jobs[key]?.task {
                task.cancel()
            } else {
                pending.removeAll { $0 == key }
                jobs.removeValue(forKey: key)
            }
        }
    }
    private func start() {
        while active < 2, !pending.isEmpty {
            let key = pending.removeFirst()
            guard let job = jobs[key] else { continue }
            let work = job.decode
            active += 1
            jobs[key]?.task = Task.detached(
                priority: job.priority >= 3 ? .userInitiated : (job.priority == 0 ? .medium : .utility)
            ) {
                do { await self.completed(key, .success(try await work())) } catch {
                    await self.completed(key, .failure(error))
                }
            }
        }
    }
    private func completed(_ key: ResourceKey, _ result: Result<SourceImage, Error>) {
        active -= 1
        if let job = jobs.removeValue(forKey: key) {
            if job.task?.isCancelled == true, !job.waiters.isEmpty {
                jobs[key] = Job(decode: job.decode, waiters: job.waiters, priority: job.priority)
                enqueue(key, priority: job.priority)
            } else {
                for waiter in job.waiters.values { waiter.resume(with: result) }
            }
        }
        start()
    }
}

extension Artwork {
    var visibleRefs: Set<AssetRef> {
        var refs = Set(layers.lazy.filter { $0.pose.visible }.compactMap(\.ref))
        if let page {
            refs.formUnion(page.panels.compactMap(\.image))
        } else {
            for element in [base, dual?.right].compactMap({ $0 }) where element.pose.visible {
                if let ref = element.ref { refs.insert(ref) }
            }
        }
        return refs
    }
    func displayName(for ref: AssetRef) -> String {
        if let name = elements.first(where: { $0.ref == ref && $0.kind == .media })?.media.name, !name.isEmpty {
            return name
        }
        return ref.asset
    }
}

struct PageResourceProvider: Sendable {
    let store: AssetStore
    func validate(_ book: Publication) throws {
        var checked = Set<AssetRef>()
        for ref in book.film?.refs ?? [] {
            do { _ = try ResourceKey(store.url(ref), .editing) }
            catch { throw StudioError("找不到视频草稿使用的声音或时间数据 \(ref.asset)。") }
        }
        for (index, page) in book.pages.enumerated() {
            try Task.checkCancellation()
            for ref in page.artwork.refs where checked.insert(ref).inserted {
                do { _ = try ResourceKey(store.url(ref), .editing) } catch {
                    throw missing(page, index + 1, ref, error)
                }
            }
        }
    }
    private func missing(_ page: PublicationPage, _ number: Int, _ ref: AssetRef, _ error: Error) -> StudioError {
        StudioError(
            "第 \(number) 页「\(page.title)」的素材“\(page.artwork.displayName(for: ref))”不可用。请恢复素材后重试。\n\(error.localizedDescription)"
        )
    }
    func cachedPreview(_ art: Artwork) -> ResourceSet? {
        var bank = ResourceSet()
        for ref in art.visibleRefs {
            guard let key = try? ResourceKey(store.url(ref), .thumbnail),
                let small = store.decoded.cached(key)
            else { return nil }
            bank.values[ref] = small
        }
        return bank
    }
    func cached(_ art: Artwork, using active: ResourceSet = .init()) -> ResourceSet? {
        var result = ResourceSet()
        for ref in art.refs {
            guard let key = try? ResourceKey(store.url(ref), .editing) else { return nil }
            if let source = active.values[ref], !source.previewOnly, source.version == key.cacheID {
                result.values[ref] = source
            } else if let source = store.decoded.cached(key) {
                result.values[ref] = source
            } else {
                return nil
            }
        }
        return result
    }
    func resources(
        for page: PublicationPage, number: Int, purpose: ResourcePurpose, cache: Bool = true, speculative: Bool = false,
        active: ResourceSet = .init()
    ) async throws -> ResourceSet {
        let refs = purpose == .editing ? page.artwork.refs : page.artwork.visibleRefs
        var result = ResourceSet()
        var remaining = refs.makeIterator()
        try await withThrowingTaskGroup(of: (AssetRef, SourceImage).self) { group in
            func add(_ ref: AssetRef) {
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        if let loaded = active.values[ref], !loaded.previewOnly,
                           loaded.originalSize == loaded.image.size,
                           let key = try? ResourceKey(store.url(ref), .editing), key.cacheID == loaded.version {
                            return (ref, loaded)
                        }
                        let source = try await load(ref, purpose, cache: cache, speculative: speculative)
                        try Task.checkCancellation()
                        return (ref, source)
                    } catch is CancellationError { throw CancellationError() } catch {
                        throw missing(page, number, ref, error)
                    }
                }
            }
            for _ in 0..<2 { if let ref = remaining.next() { add(ref) } }
            for try await (ref, source) in group {
                try Task.checkCancellation()
                result.values[ref] = source
                if let next = remaining.next() { add(next) }
            }
        }
        return result
    }
    /// A speculative decode must leave half of the idle budget for back
    /// navigation. Source pixels, not the transformed layer, determine cost.
    func warm(_ ref: AssetRef, background: CanvasBackground? = nil) async {
        guard !ref.isMovie, store.decoded.canPrefetch, !Task.isCancelled,
              let url = try? store.url(ref), let key = try? ResourceKey(url, .editing) else { return }
        if url.pathExtension == CompactPNG.suffix {
            if let source = try? await load(ref, .editing, cache: true, speculative: true), let background {
                store.decoded.prepare(background, source: source)
            }
            return
        }
        guard
            store.decoded.cached(key) == nil, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int,
            CGSize(width: width, height: height).safe
        else { return }
        let stride = (props[kCGImagePropertyDepth] as? Int ?? 8) > 8 ? 8 : 4
        guard width * height * stride <= 40 * 1024 * 1024 else { return }
        guard let image = try? await load(ref, .editing, cache: true, speculative: true) else { return }
        if let background { store.decoded.prepare(background, source: image) }
    }

    private func load(
        _ ref: AssetRef, _ purpose: ResourcePurpose, cache: Bool,
        speculative: Bool = false
    ) async throws -> SourceImage {
        let url = try store.url(ref)
        let key = try ResourceKey(url, purpose)
        if let hit = store.decoded.cached(key) { return hit }
        if purpose == .output, let key = try? ResourceKey(url, .editing),
            let hit = store.decoded.cached(key), !hit.previewOnly
        {
            return hit
        }
        return try await DecodeQueue.shared.request(key, speculative: speculative) {
            try Task.checkCancellation()
            if let hit = store.decoded.cached(key) { return hit }
            var source: SourceImage
            if ref.isMovie {
                source = try await MediaImport.playable(ref, store: store, maximum: purpose.maximum)
            } else {
                source = try autoreleasepool { try Raster.source(url, maximum: purpose.maximum) }
            }
            try Task.checkCancellation()
            guard try ResourceKey(url, purpose) == key else { throw StudioError("读取期间文件发生变化。") }
            source.version = key.cacheID
            source.previewOnly = purpose.maximum != nil
            if cache { store.decoded.remember(source, key: key) }
            return source
        }
    }
}

extension ResourceSet {
    func originals(for page: PublicationPage, number: Int, provider: PageResourceProvider?) async throws -> ResourceSet
    {
        if let provider {
            let bank = try await provider.resources(for: page, number: number, purpose: .output, active: self)
            try bank.requireOriginals(for: page.artwork)
            return bank
        }
        try requireOriginals(for: page.artwork, number: number)
        return selected(page.artwork)
    }
    func requireOriginals(for artwork: Artwork, number: Int? = nil) throws {
        for ref in artwork.visibleRefs {
            guard let source = values[ref], !source.previewOnly, source.image.size == source.originalSize,
                !ref.isMovie || source.movie != nil
            else {
                let scope = number.map { "第 \($0) 页" } ?? ""
                throw StudioError(scope + "缺少原始素材“\(artwork.displayName(for: ref))”。")
            }
        }
    }
}
