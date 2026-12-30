import AppKit

extension Checks {
    @MainActor static func fitting(_ root: URL) async throws {
        let studio = Studio(library: try Library(root: root.appendingPathComponent("box-fit")))
        var book = Artwork()
        book.rect = CGRect(x: 0, y: 0, width: 520, height: 400)
        var b = Balloon.make(style: "oval", canvas: book.rect)
        b.setFont("PingFang SC", size: 28, bold: false, italic: false)
        b.layoutOptions?.minimumSize = 20
        b.setText("短句")
        b.rect = CGRect(center: .zero, size: CGSize(width: 160, height: 100))
        b.setTailShape("bezier")
        b.tips = [CGPoint(x: -100, y: -135)]
        let item = Element(.bubble(b), at: CGPoint(x: 430, y: 350))
        book.layers = [item]
        studio.enter(Project(name: "扩框"), Publication(book), .init())
        studio.select(.layer(item.id))
        studio.editBubble("输入长句") { $0.setText("她说：“等一下！”然后跑开了……") }
        let expanded = studio.current!
        try check(expanded.bounds.height > item.bounds.height && expanded.bounds.width == item.bounds.width)
        try check(book.rect.padded(0.01).contains(expanded.bounds))
        try check(
            (expanded.bubble.tips[0].applying(expanded.pose.transform) - b.tips[0].applying(item.pose.transform)).length
                < 0.01)
        try check(Lettering.composed(expanded.bubble, lobe: 0).bodySize == 28)
        studio.editBubble { $0.setText("短句") }
        try check(studio.current?.bounds == expanded.bounds)
        studio.undo()
        studio.undo()
        try check(studio.doc == book)
        studio.editBubble { value in
            value.layoutOptions?.direction = .verticalRL
            value.setText("今天一起回家好吗？")
        }
        try check(
            studio.current!.bounds.width > item.bounds.width && studio.current!.bounds.height == item.bounds.height)
        studio.undo()
        studio.editBubble { $0.setText(String(repeating: "太长的文字！", count: 48)) }
        let full = studio.current!
        let layout = Lettering.composed(full.bubble, lobe: 0)
        try check(layout.overflow && abs(layout.bodySize - 20) < 0.01)
        try check(full.bubble.text.count == 288 && book.rect.padded(0.01).contains(full.bounds))
        studio.undo()
        try check(studio.doc == book && !studio.canUndo)
        studio.editBubble {
            $0.layoutOptions?.growFirst = false; $0.setText("一二三四五六七八九十")
        }
        try check(studio.current?.bounds == item.bounds)
        studio.growTextBox()
        try check(studio.current!.bounds.height > item.bounds.height)
        studio.undo()
        studio.setLock(true, ids: [item.id])
        let locked = studio.doc
        studio.growTextBox()
        try check(studio.doc == locked)
        print("✓ T06 Edge-aware horizontal and vertical growth, fixed tips, minimum size, overflow, lock and undo")
    }
}
