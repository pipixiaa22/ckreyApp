import CoreGraphics
import Foundation

struct StudioError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension Comparable {
    func bounded(_ lo: Self, _ hi: Self) -> Self { min(hi, max(lo, self)) }
}
extension CGPoint {
    static func + (lhs: Self, rhs: Self) -> Self { .init(x: lhs.x + rhs.x, y: lhs.y + rhs.y) }
    static func - (lhs: Self, rhs: Self) -> Self { .init(x: lhs.x - rhs.x, y: lhs.y - rhs.y) }
    static func * (lhs: Self, rhs: CGFloat) -> Self { .init(x: lhs.x * rhs, y: lhs.y * rhs) }
    var length: CGFloat { hypot(x, y) }
    var valid: Bool { abs(x) < 1e7 && abs(y) < 1e7 }
}
extension CGSize {
    var short: CGFloat { min(width, height) }
    var long: CGFloat { max(width, height) }
    func scaled(_ k: CGFloat) -> Self { .init(width: width * k, height: height * k) }
    func fit(_ box: Self) -> CGFloat { min(box.width / max(1, width), box.height / max(1, height)) }
    func cover(_ box: Self) -> CGFloat { max(box.width / max(1, width), box.height / max(1, height)) }
    var safe: Bool { short > 0 && long <= 65536 && width * height <= 150_000_000 }
}
extension CGRect {
    var center: CGPoint { .init(x: midX, y: midY) }
    init(center: CGPoint, size: CGSize) {
        self.init(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }
    func moved(_ delta: CGPoint) -> Self { offsetBy(dx: delta.x, dy: delta.y) }
    func padded(_ v: CGFloat) -> Self { insetBy(dx: -v, dy: -v) }
    func relative(_ p: CGPoint) -> CGPoint {
        CGPoint(x: minX + width * p.x, y: minY + height * p.y)
    }
    var safe: Bool { origin.valid && size.safe }
}

let movieExtensions = ["mp4", "mov", "avi", "webm", "mkv", "m4v", "flv", "wmv", "ts", "mts"]
let imageExtensions = ["jpg", "jpeg", "png", "webp", "bmp", "gif", "tif", "tiff", "heic", "heif", "avif"]

// v1 uses [x,y,w,h] for rectangles and explicit nulls for empty slots.
// Keep the portable file and database JSON identical.
@propertyWrapper struct FlatRect: Codable, Equatable {
    var wrappedValue: CGRect
    init(wrappedValue: CGRect) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws {
        let v = try [CGFloat](from: decoder)
        guard v.count == 4 else { throw StudioError("无效的矩形") }
        wrappedValue = .init(x: v[0], y: v[1], width: v[2], height: v[3])
    }
    func encode(to encoder: Encoder) throws {
        let r = wrappedValue
        try [r.origin.x, r.origin.y, r.size.width, r.size.height].encode(to: encoder)
    }
}
@propertyWrapper struct Nullable<T: Codable & Equatable>: Codable, Equatable {
    var wrappedValue: T?
    init(wrappedValue: T?) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws { wrappedValue = try T?(from: decoder) }
    func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
}

extension Nullable: Sendable where T: Sendable {}

struct AssetRef: Codable, Hashable {
    static let audioExtensions = ["wav", "m4a", "mp3", "aiff", "aif", "caf", "flac", "aac"]
    var asset: String
    init(_ asset: String) { self.asset = asset }
    var valid: Bool {
        let parts = asset.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0].utf8.count == 64
            && parts[0].utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            && (isImage || isMovie || isAudio || isTiming)
    }
    var isImage: Bool { asset.hasSuffix(".png") }
    var isMovie: Bool { movieExtensions.contains((asset as NSString).pathExtension) }
    var isAudio: Bool { Self.audioExtensions.contains((asset as NSString).pathExtension) }
    var isTiming: Bool { asset.hasSuffix(".timing") }
}

struct Adjustments: Codable, Equatable, Hashable {
    var darken = 0, blur = 0, contrast = 0, saturation = 0
    var levels = InputLevels()
    var exposure = 0  // Tenths of a stop.
    var highlights = 0, shadows = 0, temperature = 0, tint = 0, sepia = 0, sharpness = 0
    var valid: Bool {
        levels.valid && (-30...30).contains(exposure)
            && [darken, blur, highlights, shadows, sepia].allSatisfy { (0...100).contains($0) }
            && [contrast, saturation, temperature, tint, sharpness].allSatisfy { (-100...100).contains($0) }
    }
}

extension Adjustments {
    // Versions through 1.2 stored only darken, blur, contrast and saturation.
    // Keep their wire names and the synthesized memberwise initializer.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys) throws -> Int { try values.decodeIfPresent(Int.self, forKey: key) ?? 0 }
        self.init(
            darken: try number(.darken), blur: try number(.blur), contrast: try number(.contrast),
            saturation: try number(.saturation),
            levels: try values.decodeIfPresent(InputLevels.self, forKey: .levels) ?? InputLevels(),
            exposure: try number(.exposure), highlights: try number(.highlights), shadows: try number(.shadows),
            temperature: try number(.temperature), tint: try number(.tint), sepia: try number(.sepia),
            sharpness: try number(.sharpness))
        guard valid else { throw StudioError("调色参数或色阶范围无效。") }
    }
}

struct Pose: Codable, Equatable {
    var pos = CGPoint.zero
    var z: CGFloat = 0
    var visible = true
    var opacity: CGFloat = 1
    var scale: CGFloat = 1
    var rotation: CGFloat = 0
    var origin = CGPoint.zero
    var matrix: [CGFloat] = [1, 0, 0, 1, 0, 0]
    var transform: CGAffineTransform {
        let m = matrix
        let t = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
        return t.translatedBy(x: origin.x, y: origin.y).rotated(by: rotation * .pi / 180)
            .scaledBy(x: scale, y: scale).translatedBy(x: -origin.x, y: -origin.y)
            .concatenating(.init(translationX: pos.x, y: pos.y))
    }
    var valid: Bool {
        pos.valid && origin.valid && matrix.count == 6 && matrix.allSatisfy { abs($0) < 1e6 }
            && (0...1).contains(opacity) && (0.00001...1000).contains(abs(scale)) && abs(rotation) < 1e6
    }
}

struct Media: Codable, Equatable {
    var size = CGSize(width: 1, height: 1)
    var flip_h = false, flip_v = false, lock = true
    var name = ""
    var image: AssetRef?
    var adjustments: Adjustments?
    var video: AssetRef?
    var trim: [Int]?
    var cuts: [[Int]]?
    var reverse: Bool?
    var speed: Int?
    var muted: Bool?
    var ref: AssetRef? { image ?? video }
    var settings: Adjustments {
        get { adjustments ?? .init() }
        set { adjustments = newValue }
    }
    var valid: Bool {
        guard size.safe, settings.valid, ref?.valid == true else { return false }
        if let video {
            guard video.isMovie, image == nil, let trim, let cuts, let speed,
                reverse != nil, muted != nil, (10...100).contains(speed), cuts.count <= 10000
            else { return false }
            return ([trim] + cuts).allSatisfy { $0.count == 2 && $0[0] >= 0 && $0[0] <= $0[1] && $0[1] < 100_000_000 }
        }
        return image?.isImage == true
    }
}

struct MaskEffect: Codable, Equatable {
    @FlatRect var rect = CGRect.zero
    var mode = "blur"
    var intensity = 55
    @Nullable var panel: Int? = nil
    @FlatRect var frame = CGRect.zero
}

struct SpeedLines: Codable, Equatable {
    @FlatRect var frame = CGRect.zero
    var focus = CGPoint.zero
    var kind = "radial"
    var density = 110
    var thickness: CGFloat = 9
    var inner = 55
    var color = "#ff131313"
    var seed = Int.random(in: 0..<Int(Int32.max))
    @Nullable var panel: Int? = nil
}

struct Element: Identifiable, Codable, Equatable {
    enum Content: Equatable {
        case bubble(Balloon)
        case media(Media)
        case lines(SpeedLines)
        case redaction(MaskEffect)
    }
    enum Kind: String, Codable { case bubble, media, lines, redaction }
    var id = UUID()
    var pose = Pose()
    var editorLocked = false
    var content: Content
    var kind: Kind {
        switch content {
        case .bubble: .bubble
        case .media: .media
        case .lines: .lines
        case .redaction: .redaction
        }
    }
    init(_ content: Content, at point: CGPoint = .zero, z: CGFloat = 0) {
        self.content = content
        pose.pos = point
        pose.z = z
    }
    var media: Media {
        get {
            if case .media(let m) = content { return m }
            return Media()
        }
        set { content = .media(newValue) }
    }
    var bubble: Balloon {
        get {
            if case .bubble(let b) = content { return b }
            return Balloon()
        }
        set { content = .bubble(newValue) }
    }
    var lines: SpeedLines {
        get {
            if case .lines(let s) = content { return s }
            return SpeedLines()
        }
        set { content = .lines(newValue) }
    }
    var mask: MaskEffect {
        get {
            if case .redaction(let m) = content { return m }
            return MaskEffect()
        }
        set { content = .redaction(newValue) }
    }
    var ref: AssetRef? {
        switch content {
        case .bubble(let b): b.inset
        case .media(let m): m.ref
        default: nil
        }
    }
    var localRect: CGRect {
        switch content {
        case .bubble(let b): b.rect
        case .media(let m): CGRect(origin: .zero, size: m.size)
        case .lines(let s): s.frame
        case .redaction(let r): r.rect
        }
    }
    var bounds: CGRect { localRect.applying(pose.transform) }
    var title: String {
        switch content {
        case .bubble(let b): b.label
        case .media(let m): m.name.isEmpty ? (m.video == nil ? "图片" : "视频") : m.name
        case .lines: "速度线"
        case .redaction(let m): m.mode == "blur" ? "局部模糊" : "马赛克"
        }
    }
    var symbol: String {
        switch content {
        case .bubble(let b): b.style == "info" ? "person.text.rectangle" : (b.tailed ? "bubble.left" : "textformat")
        case .media(let m): m.video == nil ? "photo" : "film"
        case .lines: "rays"
        case .redaction(let e): e.mode == "blur" ? "drop" : "square.grid.3x3.fill"
        }
    }

    private enum Keys: String, CodingKey { case type, id, editorLocked }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        editorLocked = try c.decodeIfPresent(Bool.self, forKey: .editorLocked) ?? false
        pose = try Pose(from: decoder)
        switch try c.decodeIfPresent(Kind.self, forKey: .type) ?? .media {
        case .media: content = .media(try Media(from: decoder))
        case .bubble: content = .bubble(try Balloon(from: decoder))
        case .lines: content = .lines(try SpeedLines(from: decoder))
        case .redaction: content = .redaction(try MaskEffect(from: decoder))
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(kind, forKey: .type)
        try c.encode(id, forKey: .id)
        if editorLocked { try c.encode(true, forKey: .editorLocked) }
        try pose.encode(to: encoder)
        switch content {
        case .media(let m): try m.encode(to: encoder)
        case .bubble(let b): try b.encode(to: encoder)
        case .lines(let s): try s.encode(to: encoder)
        case .redaction(let r): try r.encode(to: encoder)
        }
    }
    func valid(panelCount: Int) -> Bool {
        guard pose.valid, localRect.safe else { return false }
        func panelOK(_ p: Int?) -> Bool { p.map { (0..<panelCount).contains($0) } ?? true }
        switch content {
        case .bubble(let b): return b.valid
        case .media(let m): return m.valid
        case .lines(let s):
            return (4...320).contains(s.density) && (5...90).contains(s.inner) && (0...8192).contains(s.thickness)
                && s.focus.valid && panelOK(s.panel) && ["radial", "burst", "streak"].contains(s.kind)
        case .redaction(let m):
            return (1...100).contains(m.intensity) && ["blur", "pixelate"].contains(m.mode) && panelOK(m.panel)
        }
    }
}

struct Dual: Codable, Equatable {
    @Nullable var right: Element? = nil
    var gap = 4
    var color = "#ff485d76"
    var width: CGFloat = 0
    var feather = 0
}

struct Artwork: Codable, Equatable {
    var format = 1
    var pageTitle: String?
    @FlatRect var rect = CGRect(x: 0, y: 0, width: 1080, height: 1920)
    @Nullable var base: Element? = nil
    var layers = [Element]()
    var layerGroups: [LayerGroup]?
    var dual: Dual?
    var meme: [String]?
    var page: Page?

    var elements: [Element] { [base, dual?.right].compactMap { $0 } + layers }
    var videos: [Element] {
        // This query runs during editor updates and playback. Avoid copying all
        // layers into a temporary display list just to find the visible movies.
        func movie(_ e: Element) -> Bool {
            if e.pose.visible, case .media(let m) = e.content { return m.video != nil }
            return false
        }
        var result = [Element]()
        if page == nil, let base, movie(base) { result.append(base) }
        if let right = dual?.right, movie(right) { result.append(right) }
        for layer in layers where movie(layer) { result.append(layer) }
        return result
    }
    var refs: Set<AssetRef> { Set(elements.compactMap(\.ref) + (page?.panels.compactMap(\.image) ?? [])) }
    var isEmpty: Bool { base == nil && page == nil && layers.isEmpty }
    var modeName: String {
        if let page { return page.split ? "竖屏双格" : (page.manga ? "多格漫画" : "照片拼图") }
        if dual != nil { return "双图" }
        if meme != nil { return "表情包" }
        return videos.isEmpty ? "图片" : "视频"
    }
    var rightRect: CGRect {
        guard let base, let dual else { return .zero }
        if let right = dual.right { return right.bounds }
        return base.bounds.offsetBy(dx: base.bounds.width + CGFloat(dual.gap), dy: 0)
    }
    var memeRects: [CGRect] {
        guard meme != nil, let base else { return [] }
        let h = max(1, base.media.size.height * 0.065)
        return [
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: h),
            CGRect(x: rect.minX, y: rect.maxY - h, width: rect.width, height: h),
        ]
    }
    mutating func fitMedia() {
        guard let base, page == nil else { return }
        let size = base.media.size
        var box = CGRect(origin: base.pose.pos, size: size)
        if let dual {
            if var r = dual.right {
                box.size.height = max(size.height, r.media.size.height)
                r.pose.pos = CGPoint(x: box.maxX + CGFloat(dual.gap), y: box.minY)
                self.dual?.right = r
            }
            box.size.width += CGFloat(dual.gap) + (self.dual?.right?.media.size.width ?? size.width)
        }
        if meme != nil { box = box.insetBy(dx: 0, dy: -max(1, size.height * 0.065)) }
        rect = box
    }
    mutating func reorder() {
        for i in layers.indices { layers[i].pose.z = CGFloat(100 + i * 10) }
    }
    func validate() throws {
        guard format == 1, validGroups, rect.safe, rect.size.short >= 1, layers.count <= 2000,
            base == nil || base?.kind == .media, dual?.right == nil || dual?.right?.kind == .media,
            dual == nil && meme == nil || (base != nil && page == nil),
            (meme?.count ?? 2) == 2, (0...8192).contains(dual?.gap ?? 0),
            (0...8192).contains(dual?.width ?? 0), (0...8192).contains(dual?.feather ?? 0),
            page?.valid ?? true, Set(elements.map(\.id)).count == elements.count,
            elements.allSatisfy({ $0.valid(panelCount: page?.panels.count ?? 0) })
        else {
            throw StudioError("工程包含不支持的版本或无效的画布、图层参数。")
        }
    }
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 16 * 1024 * 1024 else { throw StudioError("工程描述文件过大") }
        var doc = try JSONDecoder().decode(Self.self, from: data)
        try doc.validate()
        guard !doc.requiresV3 else { throw StudioError("新版图层或排版数据必须使用 v3 工程封装。") }
        doc.layers.sort { $0.pose.z < $1.pose.z }
        return doc
    }
    func encoded() throws -> Data {
        try validate()
        guard !requiresV3 else { throw StudioError("新版图层或排版数据须使用 v3 工程保存。") }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try e.encode(self)
        guard data.count <= 16 * 1024 * 1024 else { throw StudioError("工程描述文件过大") }
        return data
    }
}
