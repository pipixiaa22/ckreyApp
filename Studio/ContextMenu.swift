import AppKit

@MainActor private final class MenuAction: NSObject {
    let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
    @objc func performAction(_ sender: NSMenuItem) { body() }
}
@MainActor extension NSMenu {
    fileprivate func action(_ title: String, checked: Bool = false, _ body: @escaping () -> Void) {
        let handler = MenuAction(body)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.performAction(_:)), keyEquivalent: "")
        item.state = checked ? .on : .off
        item.target = handler
        item.representedObject = handler
        addItem(item)
    }
    fileprivate func branch(_ title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let child = NSMenu(title: title)
        item.submenu = child
        addItem(item)
        return child
    }
}

extension StudioCanvas {
    override func menu(for event: NSEvent) -> NSMenu? {
        finishText()
        focus()
        let p = world(location(event))
        let selection = hit(p)
        let m = studio
        if case .layer(let id) = selection, m.selectedIDs.contains(id) {
            // Preserve a group when invoking the menu on any of its members.
        } else {
            m.select(selection)
        }
        let menu = NSMenu()
        let current = m.current
        if case .layer = selection {
            menu.action("复制图层") { m.copyLayers() }
            if m.canCopyStyle { menu.action("复制气泡样式") { m.copyBalloonStyle() } }
            if m.canPasteStyle { menu.action("粘贴气泡样式") { m.pasteBalloonStyle() } }
            if m.canGroup { menu.action("编组") { m.groupSelection() } }
            if m.canUngroup { menu.action("解组") { m.ungroupSelection() } }
            let locked = m.selectedGroup?.locked ?? m.selectionLocked
            menu.action(locked ? "解锁" : "锁定") { m.setLock(!locked, ids: m.selectedIDs) }
        }
        if m.layerClipboard != nil { menu.action("粘贴图层") { m.pasteLayers() } }
        if m.selectionLocked { return menu }
        if m.canEditOne, let e = current {
            switch e.kind {
            case .bubble:
                let b = e.bubble
                menu.action("编辑文字") { [weak self] in self?.startText(m.selectedLobe) }
                menu.action("复制文字") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(b.text, forType: .string)
                }
                menu.action("粘贴文字") {
                    if let value = NSPasteboard.general.string(forType: .string) {
                        let lobe = m.selectedLobe
                        m.editBubble("粘贴文字") { $0.setText(value, lobe: lobe) }
                    }
                }
                let styles = menu.branch("更改气泡形状")
                for key in m.bubbleOrder.keys {
                    styles.action(Balloon.choiceLabel(key), checked: b.choice == key) { m.setStyle(key) }
                }
                let presets = menu.branch("文字预设")
                for (i, name) in Balloon.textPresets.enumerated() {
                    presets.action(name) {
                        if b.style != "text" { m.setStyle("text") }
                        m.editBubble("应用文字预设") { $0.textPreset(i) }
                    }
                }
                if let options = b.layoutOptions {
                    menu.action("优先扩大气泡", checked: options.growFirst) {
                        m.editBubble("调整文字适配") { $0.layoutOptions?.growFirst.toggle() }
                    }
                    menu.action("按文字扩框") { m.growTextBox() }
                } else {
                    menu.action("启用新版排版…") {
                        if let target = m.textTarget(m.selectedLobe) { m.sheet = .upgradeLayout(target) }
                    }
                    menu.action("文字适应文本框", checked: b.fit_mode) {
                        m.editBubble {
                            $0.fit_mode.toggle()
                            $0.fit_display = []
                        }
                    }
                }
                if b.style == "scrim" {
                    menu.action("吸附到上边缘") { m.align(3) }
                    menu.action("吸附到下边缘") { m.align(5) }
                    menu.action("铺满宽度") {
                        let box = m.doc.rect
                        m.edit("铺满宽度") {
                            $0.pose.pos.x = box.midX
                            $0.bubble.rect.origin.x = -box.width / 2
                            $0.bubble.rect.size.width = box.width
                        }
                    }
                }
            case .media:
                if e.media.image != nil { menu.action("在属性栏调色") { m.showAdjust() } }
                menu.action("锁定宽高比", checked: e.media.lock) { m.edit("锁定宽高比") { $0.media.lock.toggle() } }
                menu.action("水平翻转") { m.flip(true) }
                menu.action("垂直翻转") { m.flip(false) }
                if selection == .right { menu.action("替换素材…") { m.pick(.right) } }
                if selection == .base && m.canCrop { menu.action("裁剪…") { m.sheet = .crop } }
            case .redaction:
                for kind in ["blur", "pixelate"] {
                    menu.action(kind == "blur" ? "模糊模式" : "马赛克模式", checked: e.mask.mode == kind) {
                        m.edit("修改效果") { $0.mask.mode = kind }
                    }
                }
            case .lines:
                menu.action("速度线设置") { m.tab(.effects) }
            }
        }
        switch selection {
        case .panel(let i):
            menu.action("打开分格图片…") { m.pick(.panels(i)) }
            if m.currentPanel?.image != nil {
                menu.action("在属性栏调色") { m.showAdjust() }
                menu.action("适应分格") { m.fitPanel(i) }
                menu.action("填满分格") { m.editPage(rebuild: false) { $0.panels[i].crop = [1, 0, 0] } }
                menu.action("清空图片") { m.deleteSelection() }
            }
            if m.doc.page?.split == true {
                menu.action("交换上下") { m.editPage("交换上下", rebuild: false) { $0.swap(0, 1) } }
            }
            menu.action("版式设置") { m.tab(.page) }
        case .right where current == nil: menu.action("打开右侧素材…") { m.pick(.right) }
        case .layer:
            menu.addItem(.separator())
            menu.action("复制到新图层") { m.duplicate() }
            menu.action("置于顶层") { m.raise(10000) }
            menu.action("上移一层") { m.raise(1) }
            menu.action("下移一层") { m.raise(-1) }
            menu.action("置于底层") { m.raise(-10000) }
            menu.addItem(.separator())
            menu.action("删除") { m.deleteSelection() }
        default: break
        }
        if case .layer = selection { return menu }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.action(m.bubbleShelf.hasDefault ? "添加默认气泡" : "添加对白气泡") { m.addBubble(at: p, type: true) }
        menu.action("添加内心气泡") { m.addBubble("thought", at: p, type: true) }
        menu.action("添加人物信息框") { m.addBubble("info", at: p) }
        menu.action("添加文字") { m.addBubble("text", at: p) }
        menu.action("添加图片或视频图层…") { m.pick(.overlay) }
        return menu
    }
}
