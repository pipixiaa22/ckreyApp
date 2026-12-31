import AppKit
import Combine
import CoreText

struct FontInventory: Equatable, Sendable {
    static let fallback = "PingFang SC"
    let families: [String]
    private let known: Set<String>
    var ready: Bool { !families.isEmpty }

    init(families: [String], aliases: [String] = []) {
        self.families = families
        known = Set((families + aliases).map(Self.normalize))
    }
    private static func normalize(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }
    func contains(_ name: String) -> Bool { known.contains(Self.normalize(name)) }
    func resolved(_ name: String) -> String { !ready || contains(name) ? name : Self.fallback }

    static func read() -> FontInventory {
        let families = (CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []).sorted()
        var aliases = CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? []
        let collection = CTFontCollectionCreateFromAvailableFonts(nil)
        let descriptors = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] ?? []
        for descriptor in descriptors {
            for attribute in [kCTFontFamilyNameAttribute, kCTFontDisplayNameAttribute, kCTFontNameAttribute] {
                if let name = CTFontDescriptorCopyAttribute(descriptor, attribute) as? String { aliases.append(name) }
                if let localized = CTFontDescriptorCopyLocalizedAttribute(descriptor, attribute, nil) as? String {
                    aliases.append(localized)
                }
            }
        }
        // Some descriptors omit the localized family when the Mac is set to
        // another language. Only admit known aliases of installed families.
        if families.contains("PingFang SC") { aliases += ["苹方-简", "苹方简体", "苹方 SC"] }
        if families.contains("Songti SC") { aliases += ["宋体-简", "宋体 SC"] }
        return FontInventory(families: families, aliases: aliases)
    }
}

/// Synchronous Core Text drawing can run on several export/preview queues.
/// A font notification replaces this immutable lookup and invalidates layout.
final class RenderFonts: @unchecked Sendable {
    static let shared = RenderFonts()
    private let lock = NSLock()
    private var inventory = FontInventory(families: [])
    func replace(_ value: FontInventory) {
        lock.withLock { inventory = value }
        TextLayoutCache.shared.invalidate()
    }
    func resolved(_ name: String) -> String { lock.withLock { inventory.resolved(name) } }
    var snapshot: FontInventory { lock.withLock { inventory } }
}

@MainActor final class FontCatalog: ObservableObject {
    static let shared = FontCatalog()
    @Published private(set) var inventory = FontInventory(families: [])
    @Published private(set) var version = 0
    var families: [String] { inventory.families }
    private var observation: AnyCancellable?
    private var scan: Task<Void, Never>?
    private init() {
        Lettering.registerFonts()
        let changed = Notification.Name(kCTFontManagerRegisteredFontsChangedNotification as String)
        observation = NotificationCenter.default.publisher(for: changed)
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in Task { @MainActor in self?.refresh() } }
        // Delay only the initial scan until the editor's first presentation.
        // Font-change notifications request an immediate scan.
        scan = Task {
            try? await Task.sleep(for: .milliseconds(240))
            if !Task.isCancelled { refresh() }
        }
    }
    func refresh() {
        scan?.cancel()
        scan = Task {
            let result = await Task.detached(priority: .utility) { FontInventory.read() }.value
            guard !Task.isCancelled else { return }
            install(result)
        }
    }
    func install(_ result: FontInventory) {
        RenderFonts.shared.replace(result)
        inventory = result
        version &+= 1
    }
}

struct FontUse: Identifiable, Equatable {
    struct ID: Hashable { let page: UUID; let layer: UUID }
    let id: ID
    let pageNumber: Int
    let balloon: Balloon
    let hidden: Bool
    let locked: Bool
    var name: String { balloon.family }
    func replacing(with family: String) -> Balloon {
        var b = balloon
        var parts = b.fontParts
        parts[0] = family
        b.font = parts.joined(separator: ",")
        return b
    }
}

extension Publication {
    func missingFonts(in inventory: FontInventory, pageID: UUID? = nil, includeHidden: Bool = true) -> [FontUse] {
        guard inventory.ready else { return [] }
        var checked = [String: Bool](), missing = [FontUse]()
        for (i, page) in pages.enumerated() where pageID == nil || pageID == page.id {
            let locked = page.artwork.lockedIDs
            for item in page.artwork.layers where includeHidden || item.pose.visible {
                guard case .bubble(let b) = item.content else { continue }
                let family = b.family
                let available = checked[family] ?? inventory.contains(family)
                checked[family] = available
                if !available {
                    missing.append(
                        FontUse(
                            id: .init(page: page.id, layer: item.id), pageNumber: i + 1,
                            balloon: b, hidden: !item.pose.visible, locked: locked.contains(item.id)))
                }
            }
        }
        return missing
    }
}

struct FontRepair {
    let project: String
    let revision: UInt64
    let scope: UUID?
    let choices: [String: String]
    let expected: [FontUse]

    func validated(in book: Publication, projectID: String?, currentRevision: UInt64, inventory: FontInventory)
        throws -> ([FontPatch], Int)
    {
        guard project == projectID, currentRevision == revision, inventory.ready, !choices.isEmpty else {
            throw StudioError("项目或字体目录已变更，请重新检查。")
        }
        let current = book.missingFonts(in: inventory, pageID: scope).filter { choices[$0.name] != nil }
        guard current == expected.filter({ choices[$0.name] != nil }),
            Set(current.map(\.name)) == Set(choices.keys),
            choices.allSatisfy({
                !inventory.contains($0.key) && inventory.contains($0.value) && !$0.value.contains(",")
            })
        else { throw StudioError("字体可用性发生变化，请重新检查替代字体。") }
        var patches = [FontPatch](), skipped = 0
        for use in current {
            if use.locked { skipped += 1; continue }
            guard let name = choices[use.name] else { throw StudioError("请选择替代字体。") }
            patches.append(
                FontPatch(
                    page: use.id.page, layer: use.id.layer,
                    from: use.balloon.font, to: use.replacing(with: name).font))
        }
        return (patches, skipped)
    }
}

extension Studio {
    @discardableResult
    func repairFonts(_ proposal: FontRepair, inventory: FontInventory) throws -> Int {
        if let page = proposal.scope, page != currentPage.id { throw StudioError("当前页已改变，请重新选择修复范围。") }
        let (patches, skipped) = try proposal.validated(
            in: publication, projectID: project?.id,
            currentRevision: revision, inventory: inventory)
        guard !patches.isEmpty else { throw StudioError("勾选的对象均已锁定。") }
        if case .fonts = sheet { sheet = nil }
        let message = "已替换 \(patches.count) 处，跳过 \(skipped) 个锁定对象"
        guard applyProjectChange(.fonts(patches), name: "替换缺失字体", applied: { self.status = message }) else {
            throw StudioError("页面已变化，本次未替换字体。")
        }
        return patches.count
    }
}
