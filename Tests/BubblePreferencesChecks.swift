import Foundation

extension Checks {
    @MainActor static func bubblePreferences(_ root: URL) throws {
        let domain = "local.mangastudio.bubble-settings.\(UUID())"
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        let order = BubbleShapeOrder()
        try check(!order.isCustom && order.keys.count == Balloon.choices.count)
        try check(Set(order.keys) == Set(Balloon.choices))
        try check(
            Array(order.keys.prefix(8)) == ["oval", "thought", "rect", "cloud", "explode", "twin", "info", "text"])
        try check(order.displayOrder(revealing: "blob")[7] == "blob")
        let first = order.moving("blob", to: 0).moving("caption", to: 1)
        try check(first.isCustom && first.displayOrder(revealing: "scrim") == first.keys)
        try check(first.keys.prefix(3) == ["blob", "caption", "oval"] && first.keys.count == order.keys.count)
        try check(first.moving("blob", to: 20).keys.last == "blob")
        try check(first.moving("caption", to: -1) == first && first.moving("bogus", to: 2) == first)
        first.persist(preferences)
        try check(BubbleShapeOrder(preferences: preferences) == first)
        preferences.set(["unknown", "blob", "blob", "text"], forKey: BubbleShapeOrder.preferenceKey)
        let recovered = BubbleShapeOrder(preferences: preferences)
        try check(
            recovered.keys.prefix(2) == ["blob", "text"] && Set(recovered.keys) == Set(order.keys)
                && recovered.keys.count == order.keys.count)
        order.persist(preferences)
        try check(BubbleShapeOrder(preferences: preferences) == order)
        for width in [240.0, 255.5, 273.0] {
            let grid = BubbleGridLayout(width: width, count: order.keys.count)
            for i in order.keys.indices {
                try check(grid.slot(at: grid.rect(i).center, dropping: false) == i)
                try check(grid.slot(at: grid.rect(i).center, dropping: true) == i)
            }
            try check(grid.slot(at: .init(x: -2, y: 12), dropping: true) == nil)
            try check(grid.slot(at: grid.rect(23).center, dropping: false) == nil)
            try check(grid.slot(at: grid.rect(23).center, dropping: true) == 20)
            try check(grid.slot(at: CGPoint(x: grid.cellWidth + 1, y: 10), dropping: false) == nil)
            try check(grid.slot(at: CGPoint(x: 8, y: grid.rect(20).maxY + 4), dropping: true) == nil)
        }

        let rect = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let library = try Library(root: root.appendingPathComponent("bubble-settings"))
        let studio = Studio(library: library, preferences: preferences)
        var item = Balloon.make(style: "thought", canvas: rect)
        item.setText("这段文字必须留在原稿。")
        item.fill = "#ffccbbaa"
        var art = Artwork()
        art.layers = [Element(.bubble(item), at: rect.center)]
        let original = Publication(art)
        studio.enter(Project(name: "自定义气泡"), original, .init())
        studio.select(.layer(art.layers[0].id))
        let revision = studio.revision
        let previous = studio.bubbleShelf
        studio.bubbleOrder = first
        var edited = previous
        edited.setCreation(.irregular)
        try check(!studio.bubbleShelf.hasDefault, "取消设置不得覆盖默认值")
        studio.applySettings(studio.shortcuts, location: nil, bubbles: edited)
        try check(studio.revision == revision && studio.publication == original && !studio.canUndo)
        let next = Studio(library: library, preferences: preferences)
        try check(next.bubbleOrder == first && next.bubbleShelf.creation == .irregular)
        try check(
            next.bubbleShelf.defaultLook?.choice == "blob" && next.bubbleShelf.defaultLook?.tail_shape == "curved")
        studio.addBubble()
        try check(studio.current?.bubble.choice == "blob" && studio.current?.bubble.tail_shape == "curved")
        try check(studio.current?.bubble.tailVisible == true && studio.current?.bubble.text == "输入文字…")
        try check(try Publication.decode(studio.publication.encoded()) == studio.publication)
        studio.undo()
        try check(studio.publication == original && studio.bubbleOrder == first && studio.bubbleShelf == edited)
        studio.select(.none)
        studio.setStyle("blob")
        try check(studio.current?.bubble.choice == "blob" && studio.current?.bubble.tail_shape == "curved", "星标图标新建")
        studio.undo()
        try check(studio.insertDialogue("给不规则气泡的台词", new: true))
        try check(
            studio.current?.bubble.choice == "blob" && studio.current?.bubble.tail_shape == "curved"
                && studio.current?.bubble.text == "给不规则气泡的台词")
        studio.undo()
        for explicit in ["thought", "oval", "info", "text", "caption", "twin"] {
            try check(edited.makeBubble(explicit, in: rect).choice == explicit)
        }
        let small = edited.makeBubble(in: rect.insetBy(dx: 300, dy: 600))
        let large = edited.makeBubble(in: rect)
        try check(
            large.font_pt > small.font_pt && large.tail_width > small.tail_width && large.rect.width > small.rect.width)

        for key in BubbleCreation.shapes {
            var defaults = BubbleCreation()
            defaults.choose(key)
            try check(defaults.make(in: rect).choice == key)
            for tail in Balloon.tailShapes {
                defaults.tail = tail
                for count in 1...3 {
                    defaults.count = count
                    defaults.direction = Balloon.directions[count * 2]
                    let bubble = defaults.make(in: rect)
                    try check(bubble.valid && bubble.choice == defaults.choice && bubble.tail_shape == tail)
                    try check(bubble.tailVisible == (tail != "none") && bubble.tail_position == defaults.direction)
                    if tail != "none" { try check(bubble.tail_count == count && bubble.tips.count == count) }
                    if tail == "bezier" {
                        try check(bubble.tailCurves?.count == count)
                    } else {
                        try check(bubble.tailCurves == nil)
                    }
                }
            }
        }
        edited.setCreation(.init(shape: "bogus"))
        try check(edited.creation == .irregular)
        edited.save(item, name: "心声")
        edited.defaultID = edited.slots[0].id
        try check(edited.creation == nil && edited.makeBubble(in: rect).choice == "thought")
        try check(edited.makeBubble(in: rect).fill == item.fill && edited.makeBubble(in: rect).text != item.text)
        edited.persist(preferences)
        try check(BubbleShelf.load(preferences) == edited)
        edited.setCreation(.irregular)
        try check(edited.defaultID == nil && edited.slots.count == 1 && edited.makeBubble(in: rect).choice == "blob")
        edited.setCreation(BubbleCreation())
        try check(!edited.hasDefault && edited.slots.count == 1 && edited.makeBubble(in: rect).choice == "oval")
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edited)) as! [String: Any]
        old["defaultID"] = edited.slots[0].id.uuidString
        old.removeValue(forKey: "creation")
        preferences.set(try JSONSerialization.data(withJSONObject: old), forKey: "studio-bubble-presets")
        let legacy = BubbleShelf.load(preferences)
        try check(legacy.defaultID == edited.slots[0].id && legacy.makeBubble(in: rect).choice == "thought")
        try check(BubbleShapeOrder(preferences: preferences) == first && studio.publication == original)
        print("✓ 气泡排序、首八项固定、偏好修复、跨画布缩放、尾巴组合、对白插入、撤销与旧预设兼容")
    }
}
