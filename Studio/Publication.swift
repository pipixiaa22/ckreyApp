import Foundation

/// A publication page is an independent canvas. A comic grid (Artwork.page)
/// is a layout *inside* one canvas; it never represents other publication pages.
struct PublicationPage: Codable, Identifiable, Equatable {
    var id = UUID()
    var artwork: Artwork
    var title: String {
        if let title = artwork.pageTitle, !title.isEmpty { return title }
        if let name = artwork.base?.media.name, !name.isEmpty {
            let stem = (name as NSString).deletingPathExtension
            if !stem.isEmpty { return stem }
        }
        return artwork.modeName
    }
    init(_ artwork: Artwork) { self.artwork = artwork }
    init(_ input: Prepared) {
        artwork = Artwork()
        artwork.base = Element(.media(input.media), z: -1)
        artwork.fitMedia()
    }
}

/// Store the active page outside the versioned content, so navigation never
/// creates a version. A single canvas keeps the original v1 wire format.
struct Publication: Equatable {
    var pages: [PublicationPage]
    var film: FilmDraft?
    init(_ artwork: Artwork = Artwork()) { pages = [PublicationPage(artwork)] }
    init(pages: [PublicationPage]) { self.pages = pages }

    var cover: Artwork { pages[0].artwork }
    var isEmpty: Bool { film == nil && pages.allSatisfy { $0.artwork.isEmpty } }
    var refs: Set<AssetRef> { pages.reduce(into: film?.refs ?? []) { $0.formUnion($1.artwork.refs) } }
    var multi: Bool { pages.count > 1 }
    var wireFormat: Int { film != nil ? 4 : (pages.contains { $0.artwork.requiresV3 } ? 3 : (multi ? 2 : 1)) }

    private struct Envelope: Codable {
        var format: Int
        var pages: [PublicationPage]
        var film: FilmDraft?
    }
    private struct Header: Decodable { let format: Int }
    private func validate() throws {
        guard !pages.isEmpty, Set(pages.map(\.id)).count == pages.count else {
            throw StudioError("工程缺少画布或页面编号重复。")
        }
        for p in pages { try p.artwork.validate() }
        try film?.validate()
    }
    static func decode(_ data: Data) throws -> Publication {
        guard data.count <= Portable.maxManifest else { throw StudioError("工程描述文件过大") }
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).format
        switch version {
        case 1: return Publication(try Artwork.decode(data))
        case 2, 3, 4:
            let contents = try decoder.decode(Envelope.self, from: data)
            guard (version == 4) == (contents.film != nil) else { throw StudioError("视频草稿需要 v4 工程封装。") }
            var pub = Publication(pages: contents.pages)
            pub.film = contents.film
            try pub.validate()
            guard version == 3 || pub.wireFormat != 3 else { throw StudioError("新版数据需要 v3 工程封装。") }
            for i in pub.pages.indices { pub.pages[i].artwork.layers.sort { $0.pose.z < $1.pose.z } }
            return pub
        default: throw StudioError("此工程需要更新版本的漫格。")
        }
    }
    func encoded() throws -> Data {
        try validate()
        let version = wireFormat
        if version == 1 { return try cover.encoded() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(Envelope(format: version, pages: pages, film: film))
        guard data.count <= Portable.maxManifest else { throw StudioError("项目描述过大，请减少页面内的图层或文字。") }
        return data
    }
}

extension Publication {
    /// The library and history show a contact sheet instead of hiding edits
    /// to the second and third images behind a single cover.
    func sameCover(as old: Publication) -> Bool {
        // Structural equality avoids collisions and never encodes image data.
        pages.prefix(3).elementsEqual(old.pages.prefix(3)) { $0.artwork == $1.artwork }
    }

    func thumbnail(store: AssetStore, active: ResourceSet = .init(), validateAssets: Bool = true) async throws -> Data {
        let provider = PageResourceProvider(store: store)
        if validateAssets { try provider.validate(self) }
        let cards = pages.prefix(3)
        let tile = CGSize(width: (640 - 4 * CGFloat(cards.count - 1)) / CGFloat(cards.count), height: 426)
        let bank = try await withThrowingTaskGroup(of: ResourceSet.self) { group in
            for (number, page) in cards.enumerated() {
                let art = page.artwork
                // A simple landscape page occupies at most 211 by 211 pixels
                // in a three-column cover. Reuse its 256px source when possible.
                let compact =
                    art.rect.size.long * art.rect.size.fit(tile) <= 256
                    && art.page == nil && art.dual == nil && art.layers.allSatisfy { $0.ref == nil }
                let purpose: ResourcePurpose = !multi ? .singleCover : (compact ? .thumbnail : .cover)
                group.addTask { try await provider.resources(for: page, number: number + 1, purpose: purpose, active: active) }
            }
            var bank = ResourceSet()
            for try await part in group { bank.merge(part) }
            return bank
        }
        return try autoreleasepool { try thumbnail(sources: bank) }
    }
    func thumbnail(sources: ResourceSet) throws -> Data {
        if !multi { return try Renderer(doc: cover, sources: sources).thumbnail() }
        let visible = pages.prefix(3)
        let size = CGSize(width: 640, height: 426)
        let gutter: CGFloat = 4
        let width = (size.width - gutter * CGFloat(visible.count - 1)) / CGFloat(visible.count)
        let composite = try Raster.make(size) { c in
            c.fill(CGRect(origin: .zero, size: size), color: "#25262a".ink)
            for (i, page) in visible.enumerated() {
                let r = CGRect(x: CGFloat(i) * (width + gutter), y: 0, width: width, height: size.height)
                let img = try Renderer(doc: page.artwork, sources: sources, previewEdge: 640).image(maxEdge: 480)
                let fit = img.size.fit(r.size)
                c.picture(img, in: CGRect(center: r.center, size: img.size.scaled(fit)))
            }
        }
        return try composite.encoded(.jpeg, quality: 0.88)
    }
}
