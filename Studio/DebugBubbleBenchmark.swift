#if DEBUG
    import AppKit
    import SwiftUI

    extension DebugTour {
        /// Release-optimized, isolated window. Measure event handling through
        /// layer submission, not hardware mouse or display latency.
        static func bubbleBenchmark(_ window: NSWindow, _ studio: Studio) async throws {
            let root = studio.library.root
            let store = studio.library.assets
            let book = try Portable.read(root.appendingPathComponent("sample.sbe"), into: store).publication
            let renderer = try await PageResourceProvider(store: store).renderer(
                book.pages[0], number: 1, playhead: nil, preview: false)
            let art = try renderer.image()
            let size = CGSize(width: 3840, height: 2160)
            let rect = CGRect(origin: .zero, size: size)
            let base = try Raster.make(size) { c in
                c.picture(art, in: CGRect(center: rect.center, size: art.size.scaled(art.size.cover(size))))
            }
            let prepared = try MediaImport.prepare(base, name: "望潮岬.png", store: store)
            studio.newProject()
            studio.install([prepared], into: .primary)
            for _ in 0..<300 where studio.canvas?.window == nil || studio.loadingPage {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let canvas = studio.canvas, canvas.window === window else { throw StudioError("画布未就绪") }
            let original = studio.doc
            func bubble(_ i: Int, at position: CGPoint) -> Element {
                var b = Balloon.make(style: "oval", canvas: rect)
                b.ink_seed = 1
                b.rect = CGRect(center: .zero, size: CGSize(width: 820, height: 368))
                b.setFont("PingFang SC", size: 62, bold: true, italic: false)
                b.setText("第 \(i) 句，看见灯塔了吗？")
                b.tips = [CGPoint(x: 245, y: 305)]
                return Element(.bubble(b), at: position)
            }
            @MainActor func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: canvas.convert(p, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            @MainActor func display() {
                canvas.sync()
                window.displayIfNeeded()
                CATransaction.flush()
            }
            for count in [1, 16] {
                var doc = original
                let center = CGPoint(x: 1440, y: 810)
                let target = bubble(1, at: center)
                if count > 1 {
                    for i in 0..<16 {
                        let p = CGPoint(x: 480 + 960 * (i % 4), y: 270 + 540 * (i / 4))
                        doc.layers.append(i == 5 ? target : bubble(i + 1, at: p))
                    }
                } else {
                    doc.layers = [target]
                }
                doc.reorder()
                studio.doc = doc
                studio.select(.layer(target.id))
                canvas.fit()
                try await Task.sleep(for: .milliseconds(420))
                display()
                print("fixture,\(count),\(canvas.bounds.size),\(canvas.scale),\(window.backingScaleFactor)")
                for operation in ["move", "resize", "rotate"] {
                    let start = operation == "move" ? canvas.screen(center) : canvas.handles(target)[4]
                    let rotation = studio.field(\.pose.rotation, 0)
                    let steps = 60
                    if operation == "rotate" { studio.sliding(true) }
                    else { canvas.mouseDown(with: mouse(.leftMouseDown, start)) }
                    let draws = canvas.artworkDraws
                    var durations = [Double]()
                    for i in 1...steps {
                        let fraction = CGFloat(i) / CGFloat(steps)
                        let point = start + CGPoint(x: 680, y: 390) * (fraction * canvas.scale)
                        let begin = CACurrentMediaTime()
                        if operation == "rotate" { rotation.wrappedValue = fraction * 120 }
                        else { canvas.mouseDragged(with: mouse(.leftMouseDragged, point)) }
                        display()
                        durations.append((CACurrentMediaTime() - begin) * 1000)
                    }
                    let redraws = canvas.artworkDraws - draws
                    guard let item = studio.current, item.id == target.id,
                        operation == "move" ? item.pose.pos.x > center.x + 670 :
                        operation == "resize" ? item.localRect.width > 1490 : item.pose.rotation == 120
                    else { throw StudioError("气泡操作未生效 · " + operation) }
                    if ProcessInfo.processInfo.environment["MANGA_BUBBLE_CAPTURE"] == "1" {
                        try snapshot(canvas, root.appendingPathComponent("\(count)-\(operation)-live.png"))
                    }
                    let end = CACurrentMediaTime()
                    if operation == "rotate" { studio.sliding(false) }
                    else { canvas.mouseUp(with: mouse(.leftMouseUp, start)) }
                    display()
                    let commit = (CACurrentMediaTime() - end) * 1000
                    let sorted = durations.sorted()
                    print(String(format: "bubble,%d,%@,%.3f,%.3f,%.3f,%.3f,%.3f,%d", count, operation,
                        (sorted[29] + sorted[30]) / 2, sorted[56], durations.reduce(0,+) / Double(steps),
                        durations[0], commit, redraws))
                    if ProcessInfo.processInfo.environment["MANGA_BUBBLE_CAPTURE"] == "1" {
                        try snapshot(canvas, root.appendingPathComponent("\(count)-\(operation)-end.png"))
                    }
                    studio.undo()
                    display()
                    guard studio.doc == doc else { throw StudioError("一次撤销未恢复气泡 · " + operation) }
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
        }

        private static func snapshot(_ canvas: StudioCanvas, _ file: URL) throws {
            guard let layer = canvas.layer else { throw StudioError("缺少画布图层") }
            let bitmap = try Raster.make(canvas.bounds.size.scaled(2)) { c in
                c.scaleBy(x: 2, y: 2)
                layer.render(in: c)
            }
            try bitmap.encoded().write(to: file)
        }
    }
#endif
