import AppKit
import SwiftUI

struct KeyChord: Codable, Hashable {
    let key: String
    private let flags: UInt
    private static let modifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    private var modifiers: NSEvent.ModifierFlags { .init(rawValue: flags) }

    init(_ key: String, _ modifiers: NSEvent.ModifierFlags = []) {
        self.key = key.lowercased()
        flags = modifiers.intersection(Self.modifiers).rawValue
    }

    init?(_ event: NSEvent) {
        guard event.type == .keyDown, let key = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers
        else { return nil }
        self.init(key, event.modifierFlags)
        guard supported else { return nil }
    }

    var supported: Bool {
        guard key.unicodeScalars.count == 1, let n = key.unicodeScalars.first?.value,
            modifiers.isSubset(of: Self.modifiers) else { return false }
        return (32...126).contains(n) || (0xF704...0xF717).contains(n)
    }

    var label: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        if key == " " { return result + "空格" }
        if let code = key.unicodeScalars.first?.value, (0xF704...0xF717).contains(code) {
            return result + "F" + String(code - 0xF704 + 1)
        }
        return result + key.uppercased()
    }

    // Plain keys and Option-composed characters stay in the canvas responder.
    // Registering those as global menu equivalents would steal text input.
    var menuShortcut: KeyboardShortcut? {
        guard !modifiers.intersection([.command, .control]).isEmpty, let first = key.first else { return nil }
        var mask = EventModifiers()
        if modifiers.contains(.control) { mask.insert(.control) }
        if modifiers.contains(.option) { mask.insert(.option) }
        if modifiers.contains(.shift) { mask.insert(.shift) }
        if modifiers.contains(.command) { mask.insert(.command) }
        return KeyboardShortcut(KeyEquivalent(first), modifiers: mask)
    }

    static let reserved: Set<KeyChord> = Set(["q", "w", "m", "h", "a", "c", "x", "v", "z", "y", ",", "/", " ", "`"]
        .map { KeyChord($0, .command) } + [
            KeyChord("z", [.command, .shift]), KeyChord("h", [.command, .option]),
            KeyChord("f", [.command, .control]), KeyChord(" ", .control),
        ])
}

enum ShortcutGroup: String, CaseIterable {
    case tools = "常用工具", effects = "效果与版式", canvas = "图层与画布", file = "项目与页面", video = "视频"
}

enum ShortcutAction: String, CaseIterable, Identifiable {
    case select, move, bubble, info, text, overlay, crop, rotate, adjust
    case lines, blur, mosaic, manga, collage, dual, meme
    case duplicate, groupLayers, ungroupLayers, copyStyle, pasteStyle, fit, actual, zoomIn, zoomOut
    case newProject, open, home, search, save, export, archive, append, previous, next
    case play, markIn, markOut, fullScreen, recordLine

    var id: String { rawValue }
    var group: ShortcutGroup {
        switch self {
        case .select, .move, .bubble, .info, .text, .overlay, .crop, .rotate, .adjust: .tools
        case .lines, .blur, .mosaic, .manga, .collage, .dual, .meme: .effects
        case .duplicate, .groupLayers, .ungroupLayers, .copyStyle, .pasteStyle, .fit, .actual, .zoomIn, .zoomOut:
            .canvas
        case .newProject, .open, .home, .search, .save, .export, .archive, .append, .previous, .next: .file
        case .play, .markIn, .markOut, .fullScreen, .recordLine: .video
        }
    }

    var title: String { details.0 }
    var initial: KeyChord? { details.1 }
    private var details: (String, KeyChord?) {
        switch self {
        case .select: ("选择", KeyChord("v"))
        case .move: ("移动画布", KeyChord("m"))
        case .bubble: ("添加对白气泡", KeyChord("b", .command))
        case .info: ("添加人物信息框", KeyChord("i", .command))
        case .text: ("添加文字", KeyChord("t"))
        case .overlay: ("添加图层", KeyChord("l", .command))
        case .crop: ("裁剪", KeyChord("c"))
        case .rotate: ("顺时针旋转", KeyChord("r"))
        case .adjust: ("调色与模糊", KeyChord("u", .command))
        case .lines: ("速度线", nil)
        case .blur: ("局部模糊", nil)
        case .mosaic: ("马赛克", nil)
        case .manga: ("漫画", nil)
        case .collage: ("拼图", nil)
        case .dual: ("双图", nil)
        case .meme: ("表情包", nil)
        case .duplicate: ("复制图层", KeyChord("d", .command))
        case .groupLayers: ("编组", KeyChord("g", .command))
        case .ungroupLayers: ("解组", KeyChord("g", [.command, .shift]))
        case .copyStyle: ("复制气泡样式", KeyChord("c", [.command, .option]))
        case .pasteStyle: ("粘贴气泡样式", KeyChord("v", [.command, .option]))
        case .fit: ("适应窗口", KeyChord("0", .command))
        case .actual: ("实际大小", KeyChord("1", .command))
        case .zoomIn: ("放大", KeyChord("=", .command))
        case .zoomOut: ("缩小", KeyChord("-", .command))
        case .newProject: ("新建项目", KeyChord("n", .command))
        case .open: ("打开素材或工程", KeyChord("o", .command))
        case .home: ("返回项目库", KeyChord("o", [.command, .shift]))
        case .search: ("搜索项目或对白", KeyChord("f", .command))
        case .save: ("保存项目", KeyChord("s", .command))
        case .export: ("导出成品", KeyChord("e", .command))
        case .archive: ("导出工程文件", KeyChord("s", [.command, .shift]))
        case .append: ("批量添加图片", KeyChord("i", [.command, .shift]))
        case .previous: ("上一页", KeyChord("[", [.command, .shift]))
        case .next: ("下一页", KeyChord("]", [.command, .shift]))
        case .play: ("播放或暂停", KeyChord(" "))
        case .markIn: ("设为入点", KeyChord("["))
        case .markOut: ("设为出点", KeyChord("]"))
        case .fullScreen: ("全屏", KeyChord("f"))
        case .recordLine: ("为本句录音", KeyChord("r", [.command, .shift]))
        }
    }
}

enum BubbleWheelAction: String, CaseIterable {
    case size, font
    var title: String { self == .size ? "调整气泡大小" : "调整气泡字号" }
    var standard: WheelModifier { self == .size ? .option : .command }
}

enum WheelModifier: String, CaseIterable, Codable {
    case option, command, shiftOption, shiftCommand, disabled

    var flags: NSEvent.ModifierFlags {
        switch self {
        case .option: .option
        case .command: .command
        case .shiftOption: [.shift, .option]
        case .shiftCommand: [.shift, .command]
        case .disabled: []
        }
    }
    var label: String {
        switch self {
        case .option: "⌥ + 滚轮"
        case .command: "⌘ + 滚轮"
        case .shiftOption: "⇧⌥ + 滚轮"
        case .shiftCommand: "⇧⌘ + 滚轮"
        case .disabled: "未设置"
        }
    }
}

struct Shortcuts: Equatable {
    private static let key = "studio-shortcuts-v1"
    private var values = [String: KeyChord]()
    private var wheel = [String: WheelModifier]()

    subscript(_ action: BubbleWheelAction) -> WheelModifier {
        wheel[action.rawValue] ?? action.standard
    }

    func wheelAction(for flags: NSEvent.ModifierFlags) -> BubbleWheelAction? {
        let keys = flags.intersection([.command, .option, .control, .shift])
        guard !keys.isEmpty else { return nil }
        return BubbleWheelAction.allCases.first { self[$0].flags == keys }
    }

    // Reassign the old modifier to the other row when swapping the two gestures.
    mutating func setWheel(_ modifier: WheelModifier, for action: BubbleWheelAction) {
        if let other = wheelAction(for: modifier.flags), other != action {
            wheel[other.rawValue] = self[action]
        }
        wheel[action.rawValue] = modifier
    }

    init() {
        for action in ShortcutAction.allCases { values[action.rawValue] = action.initial }
        for action in BubbleWheelAction.allCases { wheel[action.rawValue] = action.standard }
    }

    init(preferences: UserDefaults) {
        self.init()
        guard let data = preferences.data(forKey: Self.key),
            let map = try? JSONDecoder().decode([String: KeyChord].self, from: data) else { return }
        var loaded = Shortcuts()
        loaded.values.removeAll()
        for action in ShortcutAction.allCases {
            do { try loaded.set(map[action.rawValue], for: action) } catch { return }
        }
        // New commands are installed only into unoccupied slots. An explicit
        // unbinding in the current version remains unbound after relaunch.
        if !preferences.bool(forKey: Self.key + "-layers") {
            for action in [ShortcutAction.groupLayers, .ungroupLayers, .copyStyle, .pasteStyle]
            where map[action.rawValue] == nil {
                try? loaded.set(action.initial, for: action)
            }
        }
        if !preferences.bool(forKey: Self.key + "-record"), map[ShortcutAction.recordLine.rawValue] == nil {
            try? loaded.set(ShortcutAction.recordLine.initial, for: .recordLine)
        }
        if let bytes = preferences.data(forKey: Self.key + "-wheel"),
           let map = try? JSONDecoder().decode([String: WheelModifier].self, from: bytes) {
            for action in BubbleWheelAction.allCases {
                if let modifier = map[action.rawValue] { loaded.setWheel(modifier, for: action) }
            }
        }
        self = loaded
    }

    func store(in preferences: UserDefaults) {
        preferences.set(try? JSONEncoder().encode(values), forKey: Self.key)
        preferences.set(try? JSONEncoder().encode(wheel), forKey: Self.key + "-wheel")
        preferences.set(true, forKey: Self.key + "-layers")
        preferences.set(true, forKey: Self.key + "-record")
    }

    subscript(_ action: ShortcutAction) -> KeyChord? { values[action.rawValue] }

    func action(for chord: KeyChord) -> ShortcutAction? {
        ShortcutAction.allCases.first { self[$0] == chord }
    }

    mutating func set(_ chord: KeyChord?, for action: ShortcutAction) throws {
        if let chord {
            guard chord.supported else { throw StudioError("请使用字母、数字、标点、空格或功能键。") }
            guard !KeyChord.reserved.contains(chord) else {
                throw StudioError("“\(chord.label)”已用于系统或编辑操作，请换一个快捷键。")
            }
            if let other = self.action(for: chord), other != action {
                throw StudioError("“\(chord.label)”已用于“\(other.title)”。请先清除原绑定或换一个快捷键。")
            }
            if (action.group == .file || action == .recordLine) && chord.menuShortcut == nil {
                throw StudioError("画布外的命令请同时按住 ⌘ 或 ⌃。")
            }
        }
        values[action.rawValue] = chord
    }

    func help(_ action: ShortcutAction, _ title: String? = nil) -> String {
        (title ?? action.title) + (self[action].map { "  " + $0.label } ?? "")
    }
}

extension Studio {
    func available(_ action: ShortcutAction) -> Bool {
        if isGuidePractice && ![ShortcutAction.bubble, .select, .move, .text, .previous, .next].contains(action) { return false }
        return busy == nil && sheet == nil && introduction == nil && supports(action)
    }

    func supports(_ action: ShortcutAction) -> Bool {
        if showingFilm {
            if filmSession?.panel != nil { return false }
            if action == .recordLine {
                guard let filmSession, let cue = filmSession.cue else { return false }
                return filmSession.playable(cue) && !filmSession.loading && filmSession.voiceTaskLabel == nil
            }
            return [.save, .home, .archive, .export, .play, .previous, .next].contains(action)
        }
        switch action {
        case .recordLine: return false
        case .newProject, .open, .append: return true
        case .search: return true
        case .save: return editing && !publication.isEmpty
        case .export: return editing && !doc.isEmpty
        case .archive: return editing && !publication.isEmpty
        case .previous: return pageIndex > 0
        case .next: return pageIndex + 1 < pageCount
        case .crop, .rotate: return canCrop
        case .dual, .meme: return doc.base != nil && doc.page == nil
        case .groupLayers: return canGroup
        case .ungroupLayers: return canUngroup
        case .copyStyle: return canCopyStyle
        case .pasteStyle: return canPasteStyle
        case .duplicate: return current != nil
        case .play, .markIn, .markOut: return !doc.videos.isEmpty
        default: return editing
        }
    }

    func performShortcut(_ action: ShortcutAction) {
        guard available(action) else { return }
        if showingFilm, let session = filmSession {
            switch action {
            case .save: session.save()
            case .recordLine:
                guard !(NSApp?.keyWindow?.firstResponder is NSTextView), let cue = session.cueID else { return }
                session.openLocalVoice(cue)
            case .home: returnToComic()
            case .archive: exportProject()
            case .export: session.panel = .export
            case .play: session.player.toggle()
            case .previous, .next:
                if let i = session.draft.scenes.firstIndex(where: { $0.id == session.sceneID }) {
                    let j = i + (action == .previous ? -1 : 1)
                    if session.draft.scenes.indices.contains(j) { session.selectScene(session.draft.scenes[j].id) }
                }
            default: break
            }
            return
        }
        switch action {
        case .select: tool = .select; canvas?.focus()
        case .move: tool = .move; canvas?.focus()
        case .bubble: addBubble()
        case .info: addBubble("info")
        case .text: addBubble("text")
        case .overlay: pick(.overlay)
        case .crop: sheet = .crop
        case .rotate: applyCrop(nil, turns: 1)
        case .adjust: showAdjust()
        case .lines: addEffect("lines")
        case .blur: addEffect("blur")
        case .mosaic: addEffect("pixelate")
        case .manga: pageMode(true)
        case .collage: pageMode(false)
        case .dual: toggleDual()
        case .meme: toggleMeme()
        case .duplicate: duplicate()
        case .groupLayers: groupSelection()
        case .ungroupLayers: ungroupSelection()
        case .copyStyle: copyBalloonStyle()
        case .pasteStyle: pasteBalloonStyle()
        case .fit: fit()
        case .actual: canvas?.setZoom(1)
        case .zoomIn: canvas?.zoom(by: 1.25)
        case .zoomOut: canvas?.zoom(by: 0.8)
        case .newProject: newProject()
        case .open: pick()
        case .home: Task { await home() }
        case .search: findDialogue()
        case .save: Task { await save() }
        case .export: showExport()
        case .archive: exportProject()
        case .append: pick(.appendPages)
        case .previous: goToPage(pageIndex - 1)
        case .next: goToPage(pageIndex + 1)
        case .play: player.toggle()
        case .markIn: player.mark(true)
        case .markOut: player.mark(false)
        case .fullScreen: canvas?.window?.toggleFullScreen(nil)
        case .recordLine: break
        }
    }
}
