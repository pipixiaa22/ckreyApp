import CoreGraphics
import Foundation

struct ShadowStyle: Codable, Equatable {
    var enabled = false
    var color = "#ff000000"
    var blur = 12, offset_x = 4, offset_y = 4, opacity = 80
}

struct FittedLine: Codable, Equatable {
    var text: String, size: Int, justify: Bool
    init(_ text: String, _ size: Int, _ justify: Bool) {
        self.text = text
        self.size = size
        self.justify = justify
    }
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        text = try c.decode(String.self)
        size = try c.decode(Int.self)
        justify = try c.decode(Bool.self)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(text)
        try c.encode(size)
        try c.encode(justify)
    }
}

struct Balloon: Codable, Equatable {
    static let styles = [
        "oval", "round", "blob", "softbox", "wobble", "puffy", "explode", "panel", "twin", "triple",
        "cloud", "spiky", "burst", "scallop", "rect", "wobbly", "info", "text", "scrim", "caption",
    ]
    static let labels = [
        "对白", "圆形", "不规则", "柔角方框", "颤抖", "蓬松", "爆炸", "方框", "双联", "三联",
        "云朵", "星芒", "放射", "花瓣", "圆角矩形", "手绘", "人物信息框", "纯文字", "暗底字幕", "描边字幕",
    ]
    // An editor choice composed of two legacy fields. Older readers render
    // the same oval and graduated dots without a new wire-format key.
    static let choices = styles + ["thought"]
    static let choiceLabels = labels + ["内心气泡"]
    var choice: String { style == "oval" && tailVisible && tail_shape == "dots" ? "thought" : style }
    static let tailShapes = ["wedge", "curved", "line", "dots", "none", "bezier"]
    static let directions = [
        "Top Left", "Top Center", "Top Right", "Right", "Bottom Right", "Bottom Center", "Bottom Left", "Left",
    ]
    static let accentKinds = ["halftone", "ticks", "impact", "puffs", "bolt"]
    static let textPresets = ["Instagram", "简洁", "标题", "亮黄", "描边", "字幕条"]
    static let colors = [
        ("经典", "#f0ffffff", "#ff141414", "#ff0f0f0f"),
        ("反色", "#f0121212", "#ffffffff", "#fff5f5f5"),
        ("透明", "#00ffffff", "#ffffffff", "#ffffffff"),
        ("喊叫", "#ffffd800", "#ff141414", "#ff0f0f0f"),
        ("警示", "#ffd62828", "#ff141414", "#ffffffff"),
    ]
    var style = "oval"
    @FlatRect var rect = CGRect(x: -120, y: -75, width: 240, height: 150)
    var text = "输入文字…"
    var font = "Comic Neue,20,-1,5,700,1,0,0,0,0,0,0,0,0,0,1,,0,0"
    var capitalization = 0
    var text_color = "#ff0f0f0f", fill = "#f0ffffff", border = "#ff141414", outline = "#ff000000"
    var shadow = ShadowStyle()
    var accents = [String]()
    var lobes = [String]()
    var fit_display = [FittedLine]()
    @Nullable var inset: AssetRef? = nil
    var tips = [CGPoint(x: 45, y: 116)]
    var border_width: CGFloat = 2
    var tail_position = "Bottom Center"
    var tail_width = 40, tail_count = 1
    var tail_shape = "wedge"
    var tailCurves: [TailCurve]?
    var layoutOptions: LayoutOptions?
    var textRuns: [TextRun]?
    var text_alignment = 132
    var text_outline_width: CGFloat = 0
    var ink_seed: CGFloat = 1.8
    var accent_amount = 50
    var inset_spacing = 25, inset_blur = 3, inset_opacity = 100, inset_zoom = 100, inset_dx = 0, inset_dy = 0
    var font_pt = 20
    var font_locked = false, text_halo = false
    var letter_spacing: CGFloat = 0, line_spacing: CGFloat = 0
    var line_bars = false, text_manual_h = false, fit_mode = false

    var valid: Bool {
        validEditingData && Self.styles.contains(style) && Self.tailShapes.contains(tail_shape)
            && (0...3).contains(tail_count)
            && tips.count <= 3 && tips.allSatisfy(\.valid) && (1...4096).contains(font_pt)
            && (0...8192).contains(tail_width) && (0...4096).contains(border_width)
            && (0...4096).contains(text_outline_width) && (0...100).contains(accent_amount)
            && (0...100).contains(inset_opacity) && (0...90).contains(inset_spacing) && (0...40).contains(inset_blur)
            && (1...1000).contains(inset_zoom) && (-100...100).contains(inset_dx) && (-100...100).contains(inset_dy)
            && (0...100).contains(shadow.opacity) && (0...4096).contains(shadow.blur) && abs(letter_spacing) <= 4096
            && abs(line_spacing) <= 4096 && abs(ink_seed) <= 1e6 && lobes.count <= 3
            && fit_display.allSatisfy { (1...4096).contains($0.size) }
            && (inset == nil || (inset?.valid == true && inset?.isImage == true))
    }
    var label: String { Self.choiceLabels[Self.choices.firstIndex(of: choice) ?? 0] }
    var tailed: Bool { !["text", "info", "caption", "scrim"].contains(style) }
    var tailVisible: Bool { tailed && tail_count > 0 && tail_shape != "none" }
    var lobeCount: Int { style == "twin" ? 2 : (style == "triple" ? 3 : 0) }
    var fontParts: [String] { font.components(separatedBy: ",") }
    var family: String { fontParts.first ?? "PingFang SC" }
    var bold: Bool { fontParts.count > 4 && (Int(fontParts[4]) ?? 400) >= 600 }
    var italic: Bool { fontParts.count > 5 && fontParts[5] != "0" }

    mutating func setFont(
        _ name: String? = nil, size: Int? = nil, bold isBold: Bool? = nil, italic isItalic: Bool? = nil
    ) {
        font_pt = (size ?? font_pt).bounded(1, 4096)
        let weight = (isBold ?? bold) ? 700 : 400
        let slant = (isItalic ?? italic) ? 1 : 0
        font = "\(name ?? family),\(font_pt),-1,5,\(weight),\(slant),0,0,0,0,0,0,0,0,0,1,,0,0"
        if size != nil { font_locked = true }
        if let lower = layoutOptions?.minimumSize, lower > CGFloat(font_pt) {
            layoutOptions?.minimumSize = CGFloat(font_pt)
        }
    }
    mutating func storeText(_ value: String, lobe: Int) {
        if lobeCount > 0 {
            while lobes.count < lobeCount { lobes.append("") }
            if lobes.indices.contains(lobe) { lobes[lobe] = value }
            text = lobes.joined(separator: "\n")
        } else {
            text = value
        }
        fit_display = []
    }
    func string(_ lobe: Int) -> String {
        lobeCount == 0 ? text : (lobes.indices.contains(lobe) ? lobes[lobe] : "")
    }
    mutating func textPreset(_ i: Int) {
        setFont([2, 3].contains(i) ? "Anton" : "Inter", bold: ![2, 3].contains(i), italic: false)
        text_color = i == 3 ? "#ffffd600" : "#ffffffff"
        fill = i == 0 ? "#cd000000" : (i == 5 ? "#a5000000" : "#00000000")
        text_halo = i == 3 || i == 4
        line_bars = i == 0
        text_alignment = i == 0 ? 1 : 132
    }
    mutating func setTails(_ count: Int, reset: Bool = false) {
        tail_count = count.bounded(0, 3)
        syncCurves()
        if reset { tips = [] }
        if tips.count > tail_count { tips = Array(tips.prefix(max(1, tail_count))) }
        while tips.count < max(1, tail_count) {
            let index = Self.directions.firstIndex(of: tail_position) ?? 5
            let angle = (CGFloat(index) - 3) * .pi / 4 + [0, 0.84, -0.84][tips.count]
            let reach: CGFloat = style == "oval" && tail_shape == "dots" ? 1.7 : 1
            tips.append(rect.center + CGPoint(x: cos(angle) * rect.width * 0.78, y: sin(angle) * rect.height * 0.94) * reach)
        }
    }
    mutating func changeStyle(_ value: String, canvas: CGRect) {
        let before = self
        let old = style
        let previousLobes = lobeCount
        let k = Self.canvasScale(canvas.size)
        if previousLobes > 0 { text = lobes.prefix(previousLobes).joined(separator: "\n") }
        if !tailed && !["text", "scrim", "caption", "info"].contains(value) {
            text_color = "#ff0f0f0f"
            fill = "#f0ffffff"
            border_width = 2 * k
            line_bars = false
            text_halo = false
            capitalization = 0
            if old == "scrim" { rect = CGRect(center: .zero, size: CGSize(width: 220, height: 130).scaled(k)) }
        }
        style = value == "thought" ? "oval" : value
        switch value {
        case "thought":
            setTailShape("dots")
            setTails(1)
            if !before.tailVisible || rect.padded(rect.size.short * 0.55).contains(tips[0]) {
                tail_position = "Bottom Right"
                setTails(1, reset: true)
            }
        case "oval":
            if before.tail_shape == "dots" { setTailShape("wedge") }
        case "cloud": if tail_shape == "wedge" { tail_shape = "dots" }
        case "info":
            fill = "#ffffffff"
            border = "#ff262626"
            border_width = 2 * k
            text_alignment = 1
            text_color = "#ff202020"
            capitalization = 0
            setFont("PingFang SC", size: max(6, Int(20 * k)), bold: false, italic: false)
            if text == "输入文字…" {
                text = "人物姓名\n身份与背景\n在这里填写人物介绍"
                rect = CGRect(center: .zero, size: CGSize(width: 340, height: 190).scaled(k))
            }
        case "scrim":
            fill = "#c8000000"
            border_width = 0
            text_color = "#ffffffff"
            let h = max(44, canvas.height * 0.07)
            rect = CGRect(center: .zero, size: CGSize(width: canvas.width, height: h))
            setFont("Montserrat", size: max(10, Int(h * 0.34)), bold: true, italic: false)
        case "caption":
            fill = "#00000000"
            border = "#ff000000"
            border_width = 3 * k
            text_color = "#ffffffff"
            setFont("Montserrat", size: max(6, Int(34 * k)), bold: true, italic: false)
            capitalization = 1
            shadow = .init(enabled: true, blur: 10, offset_x: 2, offset_y: 3, opacity: 75)
        case "text":
            textPreset(0)
            setFont(size: max(6, Int(32 * k)))
            rect = CGRect(center: .zero, size: CGSize(width: min(520 * k, canvas.width * 0.9), height: 95 * k))
        default: break
        }
        if value != "text" {
            text_halo = false
            line_bars = false
            fit_mode = false
            fit_display = []
        }
        if lobeCount > 0 {
            if previousLobes == 0 {
                lobes = text == "输入文字…" ? [] : text.split(separator: "\n", maxSplits: lobeCount - 1).map(String.init)
                rect.size.height = max(rect.height, rect.width * (lobeCount == 2 ? 0.94 : 1.24))
                rect.origin.y = -rect.height / 2
            }
            while lobes.count < lobeCount { lobes.append("") }
        }
        migrateLobes(from: before)
    }
    static func canvasScale(_ size: CGSize) -> CGFloat {
        max(0.18, min(sqrt(size.width * size.height) * 0.21 / 220, size.height * 0.24 / 130, 12))
    }
    static func make(style: String?, canvas: CGRect, preset: Balloon? = nil) -> Balloon {
        var b = preset ?? Balloon()
        let choice = style ?? b.style
        let k = canvasScale(canvas.size)
        b.style = "oval"
        b.rect = CGRect(center: .zero, size: CGSize(width: 220, height: 130).scaled(k))
        b.text = "输入文字…"
        b.inset = nil
        b.lobes = []
        b.ink_seed = .random(in: 0...6.28)
        if preset == nil {
            b.setFont(size: max(6, Int((20 * k).rounded())))
            b.font_locked = false
            b.tail_width = max(6, Int(40 * k))
            b.border_width = max(1, 2 * k)
            b.shadow.blur = max(1, Int(12 * k))
            b.shadow.offset_x = Int(4 * k)
            b.shadow.offset_y = Int(4 * k)
        }
        b.changeStyle(choice, canvas: canvas)
        if let preset, choice == preset.style {
            let dimensions = b.rect
            let content = b.text
            let lobes = b.lobes
            let ink = b.ink_seed
            b = preset
            b.rect = dimensions
            b.text = content
            b.lobes = lobes
            b.ink_seed = ink
            b.inset = nil
            b.fit_display = []
            b.text_manual_h = false
        }
        b.runs = []
        b.enableLayout()
        b.setTails(b.tail_count, reset: true)
        return b
    }
}
