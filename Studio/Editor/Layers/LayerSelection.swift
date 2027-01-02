import AppKit

extension Artwork {
    var lockedIDs: Set<UUID> {
        var ids = Set(layers.lazy.filter(\.editorLocked).map(\.id))
        if let base, base.editorLocked { ids.insert(base.id) }
        if let right = dual?.right, right.editorLocked { ids.insert(right.id) }
        for group in groups where group.locked { ids.formUnion(group.members) }
        return ids
    }

    /// Re-number only movable neighbours. A locked layer keeps its exact
    /// depth even if an earlier layer is deleted or other members cross it.
    mutating func preserveLockedDepths(from before: Artwork) {
        let fixed = before.lockedIDs
        guard !fixed.isEmpty, layers.map(\.id) != before.layers.map(\.id) else { return }
        let depths = Dictionary(
            uniqueKeysWithValues: before.layers.filter { fixed.contains($0.id) }.map { ($0.id, $0.pose.z) })
        let anchors = layers.indices.filter { depths[layers[$0].id] != nil }
        guard let first = anchors.first else { return }
        for i in anchors { layers[i].pose.z = depths[layers[i].id] ?? layers[i].pose.z }
        let firstDepth = layers[first].pose.z
        for i in 0..<first { layers[i].pose.z = firstDepth - CGFloat(first - i) * 10 }
        for (left, right) in zip(anchors, anchors.dropFirst()) {
            let start = layers[left].pose.z
            let step = (layers[right].pose.z - start) / CGFloat(right - left)
            for i in (left + 1)..<right { layers[i].pose.z = start + step * CGFloat(i - left) }
        }
        if let last = anchors.last {
            let end = layers[last].pose.z
            for i in (last + 1)..<layers.count { layers[i].pose.z = end + CGFloat(i - last) * 10 }
        }
    }

    /// The same check is used for bindings, menus, timeline edits and live
    /// canvas drags. Changing a neighbour's z-index is allowed only after the
    /// crossing preview if its relative order with a locked layer changes.
    func permits(_ next: Artwork, crossing: Bool = false) -> Bool {
        let protected = lockedIDs
        guard !protected.isEmpty else { return true }
        for group in groups where group.locked && !next.groups.contains(group) { return false }
        let oldProtected = elements.filter { protected.contains($0.id) }
        let newProtected = next.elements.filter { protected.contains($0.id) }
        guard oldProtected == newProtected else { return false }
        if !crossing {
            let common = Set(layers.map(\.id)).intersection(next.layers.map(\.id))
            let old = layers.map(\.id).filter(common.contains)
            let new = next.layers.map(\.id).filter(common.contains)
            if old != new {
                for id in protected {
                    if Set(old.prefix { $0 != id }) != Set(new.prefix { $0 != id }) { return false }
                }
            }
        }
        return true
    }
    func bounds(of ids: Set<UUID>) -> CGRect {
        layers.reduce(CGRect.null) { ids.contains($1.id) ? $0.union($1.bounds) : $0 }
    }
    func selectionUnits(_ ordered: [UUID], editing: UUID?) -> [[UUID]] {
        var visited = Set<UUID>()
        var units = [[UUID]]()
        for id in ordered where !visited.contains(id) {
            if let group = group(containing: id), group.id != editing {
                units.append(group.members)
                visited.formUnion(group.members)
            } else {
                units.append([id])
                visited.insert(id)
            }
        }
        return units
    }
    func intersectingLayers(_ box: CGRect, editing: UUID?) -> [UUID] {
        let locked = lockedIDs
        let hits = layers.filter {
            $0.pose.visible && $0.pose.opacity > 0 && !locked.contains($0.id) && $0.bounds.intersects(box)
        }.map(\.id)
        return selectionUnits(hits, editing: editing).filter { locked.isDisjoint(with: $0) }.flatMap { $0 }
    }
    mutating func shiftLayers(_ ids: Set<UUID>, by movement: CGPoint, snap: CGFloat = 0) {
        guard movement.valid, lockedIDs.isDisjoint(with: ids) else { return }
        let box = bounds(of: ids)
        guard !box.isNull else { return }
        var delta = movement
        if snap > 0 {
            let point = box.center + delta
            if abs(point.x - rect.midX) < snap { delta.x += rect.midX - point.x }
            if abs(point.y - rect.midY) < snap { delta.y += rect.midY - point.y }
        }
        if layers.contains(where: { ids.contains($0.id) && $0.kind == .bubble }) {
            // Keep the displacement identical for all members, including
            // photos, tails and rotated text near a canvas edge.
            if box.width <= rect.width { delta.x = delta.x.bounded(rect.minX - box.minX, rect.maxX - box.maxX) }
            if box.height <= rect.height { delta.y = delta.y.bounded(rect.minY - box.minY, rect.maxY - box.maxY) }
        }
        for i in layers.indices where ids.contains(layers[i].id) { layers[i].pose.pos = layers[i].pose.pos + delta }
    }
}

struct ReorderPreview: Identifiable {
    let id = UUID()
    let page: UUID
    let revision: UInt64
    let proposed: Artwork
    let crossingLock: Bool
}

extension Studio {
    var primaryID: UUID? {
        guard case .layer(let id) = selection else { return nil }
        return id
    }
    var selectionUnits: [[UUID]] {
        let selected = Set(selectedIDs)
        return doc.selectionUnits(selectedIDs, editing: editingGroup).map { $0.filter(selected.contains) }
    }

    func selectAllVisibleLayers() {
        let locked = doc.lockedIDs
        let group = doc.groups.first { $0.id == editingGroup }.map { Set($0.members) }
        let ids = doc.layers.filter {
            $0.pose.visible && $0.pose.opacity > 0 && !locked.contains($0.id) && (group?.contains($0.id) ?? true)
        }.map(\.id)
        guard let primary = ids.last else { select(.none, openTab: false); return }
        // Don't expand a partial group back to its hidden or locked members.
        select(.layer(primary), openTab: false)
        selectedIDs = ids
        canvas?.redrawGuides()
    }
    var selectedGroup: LayerGroup? {
        guard let id = primaryID, let group = doc.group(containing: id), group.id != editingGroup,
            Set(group.members) == Set(selectedIDs)
        else { return nil }
        return group
    }
    var selectionLocked: Bool {
        if selectedIDs.isEmpty { return current?.editorLocked ?? false }
        return !doc.lockedIDs.isDisjoint(with: selectedIDs)
    }
    var canGroup: Bool {
        selectedIDs.count > 1 && editingGroup == nil && !selectionLocked
            && doc.groups.allSatisfy { Set($0.members).isDisjoint(with: selectedIDs) }
    }
    var canUngroup: Bool { selectedGroup?.locked == false }
    var canEditOne: Bool { selectedIDs.count <= 1 && !selectionLocked }

    func selectLayers(_ ordered: [UUID], primary: UUID? = nil, openTab: Bool = false) {
        let valid = Set(doc.layers.map(\.id))
        var seen = Set<UUID>()
        let ids = doc.selectionUnits(ordered.filter(valid.contains), editing: editingGroup)
            .flatMap { $0 }.filter { seen.insert($0).inserted }
        guard let target = primary.flatMap({ seen.contains($0) ? $0 : nil }) ?? ids.last else {
            select(.none, openTab: openTab)
            return
        }
        select(.layer(target), openTab: openTab)
        selectedIDs = ids
        canvas?.redrawGuides()
    }
    func toggleSelection(_ id: UUID) {
        let unit = doc.selectionUnits([id], editing: editingGroup).flatMap { $0 }
        if selectedIDs.contains(id) {
            selectLayers(selectedIDs.filter { !unit.contains($0) })
        } else {
            selectLayers(selectedIDs + unit, primary: id)
        }
    }
    func selectRange(to id: UUID) {
        guard let primaryID, let start = doc.layers.firstIndex(where: { $0.id == primaryID }),
            let end = doc.layers.firstIndex(where: { $0.id == id })
        else { selectLayers([id]); return }
        let range = doc.layers[min(start, end)...max(start, end)].map(\.id)
        selectLayers(start <= end ? range : Array(range.reversed()), primary: primaryID)
    }
    func enterGroup(at id: UUID) {
        guard let group = doc.group(containing: id), !group.locked else { return }
        editingGroup = group.id
        selectLayers([id], openTab: inspector != .layers)
    }
    func leaveGroup() {
        guard let group = doc.groups.first(where: { $0.id == editingGroup }) else { editingGroup = nil; return }
        editingGroup = nil
        selectLayers(group.members, primary: primaryID)
    }
    func tidySelection() {
        if let editingGroup, !doc.groups.contains(where: { $0.id == editingGroup }) { self.editingGroup = nil }
        if let selected = textSelection,
            textTarget(selected.target.lobe) != selected.target
                || current?.bubble.string(selected.target.lobe).containsTextRange(selected.range) != true
        {
            textSelection = nil
        }
        guard let primaryID else {
            if !selectedIDs.isEmpty { selectedIDs = [] }
            return
        }
        let valid = Set(doc.layers.map(\.id))
        let kept = selectedIDs.filter(valid.contains)
        if !valid.contains(primaryID) { selectLayers(kept); return }
        if kept != selectedIDs { selectedIDs = kept }
    }
    func groupSelection() {
        guard canGroup else { status = "请先解锁或解组，再选择至少两个图层。"; return }
        let chosen = Set(selectedIDs)
        let members = doc.layers.filter { chosen.contains($0.id) }.map(\.id)
        let group = LayerGroup(name: "图层组 \(doc.groups.count + 1)", members: members)
        if change("编组", { $0.groups.append(group) }) {
            selectLayers(members, primary: primaryID)
        }
    }
    func ungroupSelection() {
        guard let group = selectedGroup, !group.locked else { return }
        if change("解组", { $0.groups.removeAll { $0.id == group.id } }) {
            selectLayers(group.members, primary: primaryID)
        }
    }
    func setLock(_ locked: Bool, ids: [UUID], individual: Bool = false) {
        guard !ids.isEmpty else { return }
        canvas?.finishText()
        endGroup()
        let chosen = Set(ids)
        let units = doc.groups.filter { !individual && $0.id != editingGroup && Set($0.members).isSubset(of: chosen) }
        let affected = Set(units.map(\.id))
        let members = chosen.subtracting(units.flatMap(\.members))
        if doc.groups.contains(where: { $0.locked && !Set($0.members).isDisjoint(with: members) }) {
            status = "请先解锁图层组。"
            return
        }
        change(locked ? "锁定图层" : "解锁图层", permission: .lock) { art in
            art.groups = art.groups.map { old in
                var group = old
                if affected.contains(group.id) { group.locked = locked }
                return group
            }
            for i in art.layers.indices where members.contains(art.layers[i].id) {
                art.layers[i].editorLocked = locked
            }
        }
    }
    func align(_ mode: Int) {
        guard !selectedIDs.isEmpty, !selectionLocked else { return }
        let units = selectionUnits
        let target = units.count == 1 ? doc.rect : doc.bounds(of: Set(selectedIDs))
        change("对齐") { art in
            for unit in units {
                let members = Set(unit)
                let box = art.bounds(of: members)
                var delta = CGPoint.zero
                switch mode {
                case 0: delta.x = target.minX - box.minX
                case 1: delta.x = target.midX - box.midX
                case 2: delta.x = target.maxX - box.maxX
                case 3: delta.y = target.minY - box.minY
                case 4: delta.y = target.midY - box.midY
                default: delta.y = target.maxY - box.maxY
                }
                art.shiftLayers(members, by: delta)
            }
        }
    }
    func distribute(horizontal: Bool) {
        guard !selectionLocked else { return }
        let units = selectionUnits
        guard units.count >= 3 else { return }
        let boxes = units.map { doc.bounds(of: Set($0)) }
        func start(_ r: CGRect) -> CGFloat { horizontal ? r.minX : r.minY }
        func length(_ r: CGRect) -> CGFloat { horizontal ? r.width : r.height }
        let indices = boxes.indices.sorted { start(boxes[$0]) < start(boxes[$1]) }
        guard let first = indices.first, let last = indices.last else { return }
        let span = start(boxes[last]) + length(boxes[last]) - start(boxes[first])
        let gap = (span - boxes.reduce(CGFloat.zero) { $0 + length($1) }) / CGFloat(units.count - 1)
        var cursor = start(boxes[first]) + length(boxes[first]) + gap
        change(horizontal ? "水平等距分布" : "垂直等距分布") { art in
            for i in indices.dropFirst().dropLast() {
                let delta = cursor - start(boxes[i])
                art.shiftLayers(Set(units[i]), by: CGPoint(x: horizontal ? delta : 0, y: horizontal ? 0 : delta))
                cursor += length(boxes[i]) + gap
            }
        }
    }
    func moveSelection(_ delta: CGPoint) {
        guard !selectionLocked else { return }
        let ids = Set(selectedIDs)
        change("移动图层", merge: "arrows") { $0.shiftLayers(ids, by: delta) }
    }
}

enum ChangePermission { case normal, lock, confirmedReorder }

extension Studio {
    func reorder(_ id: UUID, to index: Int) {
        guard let from = doc.layers.firstIndex(where: { $0.id == id }), !doc.isLocked(id) else { return }
        let unit =
            selectedIDs.contains(id) && selectedIDs.count > 1
            ? selectedIDs : (doc.selectionUnits([id], editing: editingGroup).first ?? [id])
        let moving = Set(unit)
        guard doc.lockedIDs.isDisjoint(with: moving) else { status = "组内有锁定图层，无法调整顺序。"; return }
        let block = doc.layers.filter { moving.contains($0.id) }
        var preview = doc
        preview.layers.removeAll { moving.contains($0.id) }
        let target = index > from ? index + 1 - unit.count : index
        preview.layers.insert(contentsOf: block, at: target.bounded(0, preview.layers.count))
        guard preview.layers.map(\.id) != doc.layers.map(\.id) else { return }
        preview.reorder()
        preview.preserveLockedDepths(from: doc)
        let crossing = !doc.permits(preview)
        if crossing || unit.count > 1 {
            sheet = .reorder(
                ReorderPreview(page: currentPage.id, revision: revision, proposed: preview, crossingLock: crossing))
        } else {
            change("调整图层顺序") { $0 = preview }
        }
    }
    func commitReorder(_ preview: ReorderPreview) {
        sheet = nil
        guard preview.page == currentPage.id, preview.revision == revision else {
            status = "页面已改变，请重新排序。"
            return
        }
        change("调整图层顺序", permission: .confirmedReorder) { $0 = preview.proposed }
    }
    func raise(_ amount: Int) {
        guard let id = primaryID, !selectionLocked else { return }
        let unit = Set(selectedIDs)
        let indices = doc.layers.indices.filter { unit.contains(doc.layers[$0].id) }
        if let i = amount > 0 ? indices.last : indices.first { reorder(id, to: i + amount) }
    }
}
