import SwiftUI

extension EnvironmentValues {
    var studioReduceMotion: Bool {
        #if DEBUG
            if StudioMotion.testReduced { return true }
        #endif
        return accessibilityReduceMotion
    }
}

enum StudioMotion {
    @MainActor static func haptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        #if DEBUG
            if ProcessInfo.processInfo.environment["MANGA_STUDIO_TEST_ROOT"] != nil { return }
        #endif
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    #if DEBUG
        static let testReduced: Bool = {
            let env = ProcessInfo.processInfo.environment
            return env["MANGA_STUDIO_TEST_ROOT"] != nil && env["MANGA_STUDIO_TEST_REDUCED"] == "1"
        }()
    #endif
    static let micro = Animation.easeOut(duration: 0.12)
    static let smooth = Animation.spring(duration: 0.26, bounce: 0.08)
    static let tactile = Animation.spring(duration: 0.28, bounce: 0.18)
    static let pressIn = Animation.easeOut(duration: 0.06)
    static let pressOut = Animation.spring(duration: 0.22, bounce: 0.12)
    static let highlight = micro
    static let change = smooth
    static let slide = smooth
    static let release = pressOut
}

extension View {
    func studioPanel(padding: CGFloat = 12) -> some View {
        modifier(StudioPanel(inset: padding))
    }

    func studioEntrance(x: CGFloat = 0, y: CGFloat = 0, scale: CGFloat = 1, delay: Double = 0) -> some View {
        modifier(WorkspaceEntrance(offset: CGSize(width: x, height: y), scale: scale, delay: delay))
    }

    func studioScrollFade<Surface: ShapeStyle>(edgeColor: Surface = Color(nsColor: .windowBackgroundColor)) -> some View {
        modifier(ScrollFade(surface: edgeColor))
    }

    func studioAnimation<V: Equatable>(_ animation: Animation = StudioMotion.highlight, value: V) -> some View {
        modifier(StudioAnimation(animation: animation, value: value))
    }

    // Animate just the incoming presentation. Old inspectors and their editable
    // bindings can go away immediately, even if the user switches again mid-flight.
    func studioReveal<V: Equatable & SendableMetatype>(
        on value: V, x: CGFloat = 0, y: CGFloat = 0, from opacity: Double = 0.35, duration: Double = 0.17
    )
        -> some View
    {
        modifier(StudioReveal(value: value, x: x, y: y, opacity: opacity, duration: duration))
    }

    // Keep the platform bezel, focus ring, role and keyboard equivalents.
    func studioButtons<S: PrimitiveButtonStyle & SendableMetatype>(_ style: S) -> some View {
        buttonStyle(NativeFeedback(base: style))
    }

    func studioHover(_ style: HoverStyle = .control) -> some View {
        modifier(HoverPreview(style: style))
    }

    func studioNavigationFocus(onAccent: Bool = false) -> some View {
        modifier(NavigationFocus(onAccent: onAccent))
    }
}

private struct StudioPanel: ViewModifier {
    let inset: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content.frame(maxWidth: .infinity, alignment: .leading)
            .padding(inset)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(dark ? Color.white.opacity(0.045) : Color.primary.opacity(0.035))
                    .strokeBorder(dark ? Color.white.opacity(0.07) : Color.primary.opacity(0.06), lineWidth: 0.75)
            }
    }
}

// Animate presentation only. The AppKit canvas is laid out at its final
// dimensions and the previous editor never keeps live document bindings.
private struct WorkspaceEntrance: ViewModifier {
    let offset: CGSize
    let scale: CGFloat
    let delay: Double
    @Environment(\.studioReduceMotion) private var reduced
    @State private var arrived = false

    func body(content: Content) -> some View {
        let visible = arrived || reduced
        content
            .scaleEffect(visible ? 1 : scale)
            .offset(visible ? .zero : offset)
            .opacity(visible ? 1 : 0)
            .studioAnimation(StudioMotion.smooth.delay(delay), value: arrived)
            .onAppear { arrived = true }
    }
}

private struct ScrollFade<Surface: ShapeStyle>: ViewModifier {
    let surface: Surface
    @State private var edges: Edge.Set = []

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Edge.Set.self) { geometry in
                let top = geometry.contentOffset.y + geometry.contentInsets.top
                let bottom = geometry.contentSize.height + geometry.contentInsets.bottom
                    - geometry.containerSize.height - geometry.contentOffset.y
                guard top + bottom > 0.5 else { return [] }
                var result: Edge.Set = []
                if top > 0.5 { result.insert(.top) }
                if bottom > 0.5 { result.insert(.bottom) }
                return result
            } action: { _, visible in edges = visible }
            // Only composite two small strips. Masking the whole scroll view
            // also increased frame times while dragging on the adjacent canvas.
            .overlay(alignment: .top) { fade(.top, height: 10, from: .top, to: .bottom) }
            .overlay(alignment: .bottom) { fade(.bottom, height: 18, from: .bottom, to: .top) }
    }

    private func fade(_ edge: Edge.Set, height: CGFloat, from: UnitPoint, to: UnitPoint) -> some View {
        Rectangle().fill(surface)
            .frame(height: height)
            .mask(LinearGradient(colors: [.white, .clear], startPoint: from, endPoint: to))
            .opacity(edges.contains(edge) ? 1 : 0)
            .studioAnimation(value: edges.contains(edge))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// Focus can arrive after key-up on a quick tap. Ignore automatic focus
// when a sheet opens, and clicks, even if a button was focused previously.
@MainActor private func navigatingByKeyboard() -> Bool {
    guard let event = NSApp.currentEvent, event.type == .keyDown || event.type == .keyUp else { return false }
    return [48, 123, 124, 125, 126].contains(event.keyCode)
}

private struct NavigationFocus: ViewModifier {
    let onAccent: Bool
    @FocusState private var focused: Bool
    @State private var keyboard = false

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .focusEffectDisabled()
            .onChange(of: focused) { _, current in
                keyboard = current && navigatingByKeyboard()
            }
            .overlay(alignment: .bottom) {
                if keyboard && focused {
                    Capsule().fill(onAccent ? Color.white : .accentColor)
                        .frame(width: 14, height: 2).padding(.bottom, 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

enum HoverStyle {
    case control, prominent, destructive, segment, swatch, none
    case tile(CGFloat)
}

// Keep pointer state local. Crossing a grid of shapes must never publish an
// edit, invalidate the canvas, or take focus away from a text field.
private struct HoverPreview: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    #if DEBUG
        @Environment(\.inspectorTestPointer) private var testPointer
    #endif
    let style: HoverStyle

    @ViewBuilder func body(content: Content) -> some View {
        if case .none = style {
            content
        } else {
            content
                .overlay {
                    indicator
                        .opacity(hovering && enabled ? 1 : 0)
                        .studioAnimation(StudioMotion.highlight, value: hovering && enabled)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .onHover { hovering = $0 }
                #if DEBUG
                    .background {
                        if let testPointer {
                            GeometryReader { proxy in
                                Color.clear.onChange(of: testPointer, initial: true) { _, point in
                                    hovering = proxy.frame(in: .global).contains(point)
                                }
                            }.allowsHitTesting(false)
                        }
                    }
                #endif
                .onDisappear { hovering = false }
        }
    }

    @ViewBuilder private var indicator: some View {
        switch style {
        case .tile(let radius):
            RoundedRectangle(cornerRadius: radius)
                .fill(Color.accentColor.opacity(0.11))
                .strokeBorder(Color.accentColor.opacity(0.54), lineWidth: 1)
        case .segment:
            RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.16))
        case .swatch:
            Circle().strokeBorder(Color.accentColor, lineWidth: 1.5).padding(-3)
        case .prominent:
            Capsule().fill(.white.opacity(0.13))
        case .control, .destructive:
            let tint = color
            RoundedRectangle(cornerRadius: 7)
                .fill(tint.opacity(0.10))
                .strokeBorder(tint.opacity(0.34), lineWidth: 0.8)
                .padding(-1)
        case .none: EmptyView()
        }
    }

    private var color: Color {
        if case .destructive = style { return .red }
        return .accentColor
    }
}

private struct StudioAnimation<Value: Equatable>: ViewModifier {
    @Environment(\.studioReduceMotion) private var reduced
    let animation: Animation
    let value: Value

    func body(content: Content) -> some View {
        content.animation(reduced ? nil : animation, value: value)
    }
}

private struct StudioReveal<Value: Equatable & SendableMetatype>: ViewModifier {
    @Environment(\.studioReduceMotion) private var reduced
    let value: Value
    let x, y: CGFloat
    let opacity, duration: Double

    func body(content: Content) -> some View {
        let distance = reduced ? CGSize.zero : CGSize(width: x, height: y)
        let fade = reduced ? 0 : 1 - opacity
        content.keyframeAnimator(initialValue: CGFloat.zero, trigger: reduced ? nil : value) { view, phase in
            view.opacity(1 - fade * phase)
                .offset(x: distance.width * phase, y: distance.height * phase)
        } keyframes: { _ in
            MoveKeyframe(1)
            CubicKeyframe(0, duration: duration, startVelocity: -13, endVelocity: 0)
        }
    }
}

// Custom labels, tiles and swatches have no native pressed bezel.
struct PressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.studioReduceMotion) private var reduced
    var scale: CGFloat = 0.96
    var hover: HoverStyle = .tile(7)

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        configuration.label
            .opacity(enabled ? (pressed ? 0.72 : 1) : 0.42)
            .scaleEffect(pressed && !reduced ? max(scale, 0.90) : 1)
            .animation(reduced ? nil : (pressed ? StudioMotion.pressIn : StudioMotion.pressOut), value: pressed)
            .studioHover(hover)
    }
}

private struct NativeFeedback<Base: PrimitiveButtonStyle & SendableMetatype>: PrimitiveButtonStyle {
    let base: Base
    func makeBody(configuration: Configuration) -> some View {
        FeedbackButton(base: base, configuration: configuration)
    }

    private struct FeedbackButton: View {
        let base: Base
        let configuration: PrimitiveButtonStyleConfiguration
        @State private var activations = 0
        @Environment(\.studioReduceMotion) private var reduced

        var body: some View {
            Button(role: configuration.role) {
                if !reduced { activations &+= 1 }
                configuration.trigger()
            } label: {
                configuration.label
            }
            .buttonStyle(base)
            .studioHover(configuration.role == .destructive ? .destructive :
                (base is BorderedProminentButtonStyle ? .prominent : .control))
            .keyframeAnimator(initialValue: CGFloat(1), trigger: activations) { [reduced] view, scale in
                view.scaleEffect(reduced ? 1 : scale)
            } keyframes: { _ in
                MoveKeyframe(0.975)
                SpringKeyframe(1, duration: 0.18, spring: Spring(duration: 0.18, bounce: 0.10))
            }
        }
    }
}

enum TabStyle { case neutral, accent }

// A single, non-interactive highlight travels behind the labels. The active
// page changes on the click itself, without waiting for the highlight to arrive.
struct StudioTabs<Value: Hashable>: View {
    let title: String
    let options: [Value]
    @Binding var selection: Value
    var style: TabStyle = .neutral
    var showsTitle = false
    var symbol: ((Value) -> String)? = nil
    var onReselect: ((Value) -> Void)? = nil
    let label: (Value) -> String
    @FocusState private var focus: Value?
    @State private var keyboardFocus = false
    @Environment(\.layoutDirection) private var direction
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var highlight: some View {
        let dark = scheme == .dark
        let fill = dark ? Color.white.opacity(0.14) : Color(nsColor: .controlBackgroundColor)
        return RoundedRectangle(cornerRadius: 6)
            .fill(style == .accent ? Color.accentColor : fill)
            .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.55 : (dark ? 0.16 : 0.08)), lineWidth: 0.5)
            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }

    var body: some View {
        HStack {
            if showsTitle { Text(title).frame(minWidth: 44, alignment: .leading) }
            HStack(spacing: 0) {
                ForEach(options, id: \.self) { option in
                    let active = option == selection
                    Button {
                        if NSApp.currentEvent?.type != .keyDown { keyboardFocus = false }
                        if active { onReselect?(option) } else { selection = option }
                    } label: {
                        Group {
                            if let symbol {
                                Image(systemName: symbol(option)).accessibilityLabel(label(option))
                            } else {
                                Text(label(option)).lineLimit(1).minimumScaleFactor(0.8).contentTransition(.identity)
                            }
                        }
                        .font(.callout.weight(active ? .semibold : .medium))
                        .foregroundStyle(active ? (style == .accent ? Color.white : Color.primary) : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .contentShape(Rectangle())
                        .studioAnimation(value: active)
                    }
                    .buttonStyle(PressStyle(scale: 0.93, hover: active ? .prominent : .segment))
                    .focused($focus, equals: option)
                    .focusEffectDisabled()
                    .overlay(alignment: .bottom) {
                        if keyboardFocus && focus == option {
                            Capsule().fill(active && style == .accent ? Color.white : .accentColor)
                                .frame(width: 14, height: 2).padding(.bottom, 2).allowsHitTesting(false)
                        }
                    }
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .background {
                GeometryReader { proxy in
                    if let index = options.firstIndex(of: selection) {
                        let width = proxy.size.width / CGFloat(options.count)
                        highlight
                            .frame(width: width)
                            .offset(x: CGFloat(index) * width * (direction == .rightToLeft ? -1 : 1))
                            .studioAnimation(StudioMotion.slide, value: index)
                            .studioAnimation(StudioMotion.slide, value: options.count)
                    }
                }.allowsHitTesting(false)
            }
            .padding(2)
            .background(Color.primary.opacity(scheme == .dark ? 0.07 : 0.06), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
            .onChange(of: focus) { _, next in
                keyboardFocus = next != nil && navigatingByKeyboard()
            }
            .onMoveCommand { move in
                guard let focus, let current = options.firstIndex(of: focus), move == .left || move == .right else {
                    return
                }
                let step = (move == .right) == (direction == .leftToRight) ? 1 : -1
                guard options.indices.contains(current + step) else { return }
                keyboardFocus = true
                selection = options[current + step]
                self.focus = options[current + step]
            }
        }
    }
}
