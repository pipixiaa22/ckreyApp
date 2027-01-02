#if DEBUG
    import AppKit
    import SwiftUI

    extension EnvironmentValues {
        @Entry var inspectorTestPointer: CGPoint? = nil
    }

    // Simulate a pointer over this one inspector, without repositioning the
    // system pointer or activating another application's window.
    private final class InspectorTestWindow: NSWindow {
        var pointer = CGPoint.zero
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
        override var isKeyWindow: Bool { true }
    }

    extension DebugTour {
        static func checkSampleArt() throws {
            for kind in 0..<3 {
                func pixels(_ lift: CGFloat) throws -> Data {
                    let view = SampleArt(kind: kind, lift: lift).frame(width: 300, height: 126)
                    guard let image = ImageRenderer(content: view).cgImage,
                        image.bitsPerComponent == 8, let bytes = image.dataProvider?.data else {
                        throw StudioError("首页插画无法渲染")
                    }
                    return bytes as Data
                }
                let idle = try pixels(0)
                // Anti-aliased edges can round by one channel value between
                // two identical renders. Apply the same bound in both directions.
                func matchesIdle(_ bytes: Data) -> Bool {
                    idle.count == bytes.count && zip(idle, bytes).allSatisfy { abs(Int($0) - Int($1)) <= 1 }
                }
                guard try !matchesIdle(pixels(1)), try matchesIdle(pixels(0)) else {
                    throw StudioError("首页插画悬停或复位异常 · \(kind)")
                }
            }
            print("✓ 三个首页入口插画悬停变化和复位")
        }

        static func checkHover(_ studio: Studio, dark: Bool) async throws {
            let rect = CGRect(x: 10, y: 40, width: 305, height: 618)
            let window = InspectorTestWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            // While locked, AppKit suppresses pointer tracking even in a private
            // inspector window. Exercise the same hover state and real geometry
            // without moving the system cursor or requiring an unlocked desktop.
            let locked =
                (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
            if locked { print("Locked session · isolated SwiftUI hover geometry simulation") }
            @MainActor func inspector(at point: CGPoint?) -> some View {
                Inspector(studio: studio).frame(width: rect.width, height: rect.height)
                    .environment(\.inspectorTestPointer, point)
            }
            let host = NSHostingView(rootView: inspector(at: nil))
            window.contentView = host
            window.orderFront(nil)
            defer { window.orderOut(nil) }

            @MainActor func snapshot(_ name: String, at point: CGPoint) async throws -> CGImage {
                window.pointer = host.convert(point, to: nil)
                guard let event = NSEvent.mouseEvent(
                    with: .mouseMoved, location: window.pointer, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
                else { throw StudioError("预选测试事件无效") }
                host.mouseExited(with: event)
                host.mouseEntered(with: event)
                host.mouseMoved(with: event)
                if locked { host.rootView = inspector(at: point) }
                for _ in 0..<14 {
                    try await Task.sleep(for: .milliseconds(20))
                    window.displayIfNeeded()
                    CATransaction.flush()
                }
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw StudioError("预选测试窗口不可用")
                }
                host.cacheDisplay(in: host.bounds, to: rep)
                guard let image = rep.cgImage else { throw StudioError("无法读取预选状态") }
                let file = (dark ? "dark-" : "light-") + name + ".png"
                try image.encoded().write(to: studio.library.root.appendingPathComponent(file))
                return image
            }

            func sample(_ image: CGImage, at point: CGPoint) throws -> Data {
                let scale = CGFloat(image.width) / rect.width
                let region = CGRect(origin: point * scale, size: CGSize(width: 4, height: 4))
                guard let crop = image.cropping(to: region) else { throw StudioError("预选测试区域无效") }
                return try crop.encoded()
            }
            try await Task.sleep(for: .milliseconds(360))
            let shape = try await snapshot("hover-shape", at: CGPoint(x: 117, y: 98))
            let tab = try await snapshot("hover-tab", at: CGPoint(x: 120, y: 20))
            let idle = try await snapshot("hover-out", at: CGPoint(x: 130, y: 60))
            let cardPoint = CGPoint(x: 93, y: 95)
            let tabPoint = CGPoint(x: 96, y: 14)
            guard try sample(shape, at: cardPoint) != sample(idle, at: cardPoint),
                try sample(tab, at: cardPoint) == sample(idle, at: cardPoint),
                try sample(tab, at: tabPoint) != sample(idle, at: tabPoint),
                try sample(shape, at: tabPoint) == sample(idle, at: tabPoint)
            else { throw StudioError("气泡和属性标签的预选或移出状态异常") }
        }
    }
#endif
