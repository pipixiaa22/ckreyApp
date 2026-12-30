import Foundation

struct Snapshot: Equatable {
    let document: Artwork
    let selection: Selection
    let selectedIDs: [UUID]
    let editingGroup: UUID?
    let action: String
}

/// An insertion slot recorded *without* the page being moved. A surviving
/// neighbour is a better anchor than an index after another page was removed.
struct PageSlot {
    let previous: UUID?
    let next: UUID?
    let index: Int

    init(_ pages: [PublicationPage], at index: Int) {
        self.index = index
        previous = pages.indices.contains(index - 1) ? pages[index - 1].id : nil
        next = pages.indices.contains(index) ? pages[index].id : nil
    }

    func resolve(in pages: [PublicationPage]) -> Int {
        if let next, let i = pages.firstIndex(where: { $0.id == next }) { return i }
        if let previous, let i = pages.firstIndex(where: { $0.id == previous }) { return i + 1 }
        return index.bounded(0, pages.count)
    }
}

struct FontPatch {
    let page: UUID
    let layer: UUID
    let from: String
    let to: String
    var inverse: FontPatch { FontPatch(page: page, layer: layer, from: to, to: from) }
}

enum ProjectChange {
    case film(FilmDraft?)
    case insert([PublicationPage], PageSlot)
    case remove([UUID])
    case move(UUID, PageSlot)
    case rename(UUID, String?)
    case fonts([FontPatch])

    var pageIDs: Set<UUID> {
        switch self {
        case .film: []
        case .insert(let pages, _): Set(pages.map(\.id))
        case .remove(let ids): Set(ids)
        case .move(let id, _), .rename(let id, _): [id]
        case .fonts(let edits): Set(edits.map(\.page))
        }
    }

    // Always apply to a copy. Construct the inverse from live values, including
    // edits made to a duplicated page since the original duplicate command.
    func apply(to book: inout Publication) throws -> ProjectChange {
        let stale = StudioError("页面或图层已改变，未执行此操作。")
        switch self {
        case .film(let draft):
            let old = book.film
            book.film = draft
            return .film(old)
        case .insert(let pages, let slot):
            guard !pages.isEmpty, pageIDs.count == pages.count, pageIDs.isDisjoint(with: book.pages.map(\.id))
            else { throw stale }
            book.pages.insert(contentsOf: pages, at: slot.resolve(in: book.pages))
            return .remove(pages.map(\.id))
        case .remove(let ids):
            guard let index = book.pages.firstIndex(where: { $0.id == ids.first }), ids.count < book.pages.count,
                book.pages.dropFirst(index).prefix(ids.count).map(\.id) == ids
            else { throw stale }
            let range = index..<(index + ids.count)
            let removed = Array(book.pages[range])
            book.pages.removeSubrange(range)
            return .insert(removed, PageSlot(book.pages, at: index))
        case .move(let id, let slot):
            guard let index = book.pages.firstIndex(where: { $0.id == id }) else { throw stale }
            let page = book.pages.remove(at: index)
            let previous = PageSlot(book.pages, at: index)
            book.pages.insert(page, at: slot.resolve(in: book.pages))
            return .move(id, previous)
        case .rename(let id, let title):
            guard let i = book.pages.firstIndex(where: { $0.id == id }) else { throw stale }
            let old = book.pages[i].artwork.pageTitle
            book.pages[i].artwork.pageTitle = title
            return .rename(id, old)
        case .fonts(let patches):
            let indices = Dictionary(uniqueKeysWithValues: book.pages.enumerated().map { ($1.id, $0) })
            for (id, changes) in Dictionary(grouping: patches, by: \.page) {
                guard let i = indices[id] else { throw stale }
                var art = book.pages[i].artwork
                let layers = Dictionary(uniqueKeysWithValues: art.layers.enumerated().map { ($1.id, $0) })
                for change in changes {
                    guard let j = layers[change.layer], art.layers[j].kind == .bubble,
                        art.layers[j].bubble.font == change.from
                    else { throw stale }
                    art.layers[j].bubble.font = change.to
                }
                book.pages[i].artwork = art
            }
            return .fonts(patches.map(\.inverse))
        }
    }
}

/// Page edits and project commands have independent stacks. The original
/// sequence decides undo. The order in which commands were undone decides
/// redo, even after navigating through other pages.
struct HistoryCoordinator {
    enum Operation {
        case content(UUID, Snapshot)
        case structure(ProjectChange)
    }
    struct Entry {
        let sequence: Int
        let order: Int
        let action: String
        let operation: Operation
        let restoreFocus: UUID?
        let navigation: Int

        var affectedFonts: Set<UUID> {
            if case .structure(let change) = operation, case .fonts = change { return change.pageIDs }
            return []
        }
    }
    private struct Stack {
        var undo = [Entry]()
        var redo = [Entry]()
    }
    private var sequence = 0
    private var project = Stack()
    private var pages = [UUID: Stack]()
    private(set) var navigation = 0
    mutating func navigated() { navigation += 1 }
    func editCount(_ page: UUID) -> Int { pages[page]?.undo.count ?? 0 }

    func candidate(_ page: UUID, forward: Bool) -> Entry? {
        let local = forward ? pages[page]?.redo.last : pages[page]?.undo.last
        let global = forward ? project.redo.last : project.undo.last
        guard let local, let global else { return local ?? global }
        return local.order > global.order ? local : global
    }

    // A font operation is a shared boundary. A whole-page content snapshot on
    // either side must first be brought back to its side of that boundary.
    func dependency(_ entry: Entry, forward: Bool, in book: Publication) -> UUID? {
        let affected = entry.affectedFonts
        guard !affected.isEmpty else { return nil }
        return book.pages.first { page in
            guard affected.contains(page.id), let stack = pages[page.id] else { return false }
            if let edit = stack.undo.last, edit.sequence > entry.sequence { return true }
            return forward && (stack.redo.last?.sequence ?? Int.max) < entry.sequence
        }?.id
    }

    mutating func record(_ operation: Operation, action: String, focus: UUID? = nil) {
        sequence += 1
        let entry = Entry(
            sequence: sequence, order: sequence, action: action, operation: operation,
            restoreFocus: focus, navigation: navigation)
        switch operation {
        case .content(let page, _):
            pages[page, default: Stack()].redo.removeAll()
            pages[page, default: Stack()].undo.append(entry)
            if editCount(page) > 100 { pages[page]?.undo.removeFirst() }
            // Changing an unrelated page doesn't invalidate a future move,
            // rename or insertion. Invalidate dependent commands only.
            var invalid: Set<UUID> = [page]
            var kept = [Entry]()
            for item in project.redo.reversed() {
                guard case .structure(let change) = item.operation else { continue }
                let conflict: Bool
                switch change {
                case .fonts, .remove: conflict = !change.pageIDs.isDisjoint(with: invalid)
                default: conflict = false
                }
                if conflict {
                    invalid.formUnion(change.pageIDs)
                    discardFontDependents(of: item)
                } else {
                    kept.append(item)
                }
            }
            project.redo = Array(kept.reversed())
        case .structure:
            for item in project.redo { discardFontDependents(of: item) }
            project.redo.removeAll()
            for page in entry.affectedFonts { pages[page]?.redo.removeAll() }
            project.undo.append(entry)
            if project.undo.count > 32 {
                let retired = project.undo.removeFirst()
                for id in retired.affectedFonts {
                    pages[id]?.undo.removeAll { $0.sequence < retired.sequence }
                }
            }
        }
    }

    private mutating func discardFontDependents(of entry: Entry) {
        for id in entry.affectedFonts { pages[id]?.redo.removeAll { $0.sequence > entry.sequence } }
    }

    mutating func finish(_ entry: Entry, inverse: Operation, forward: Bool, focus: UUID? = nil) {
        sequence += 1
        let back = Entry(
            sequence: entry.sequence, order: forward ? entry.sequence : sequence,
            action: entry.action, operation: inverse, restoreFocus: focus, navigation: navigation)
        func transfer(_ stack: inout Stack) {
            if forward {
                stack.redo.removeLast()
                stack.undo.append(back)
            } else {
                stack.undo.removeLast()
                stack.redo.append(back)
            }
        }
        switch entry.operation {
        case .content(let id, _): transfer(&pages[id, default: Stack()])
        case .structure: transfer(&project)
        }
    }

    mutating func retainPages(in book: Publication) -> Set<UUID> {
        var ids = Set(book.pages.map(\.id))
        for item in project.undo + project.redo {
            if case .structure(.insert(let pages, _)) = item.operation { ids.formUnion(pages.map(\.id)) }
        }
        pages = pages.filter { ids.contains($0.key) }
        return ids
    }
}
