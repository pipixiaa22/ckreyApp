import SwiftUI

struct CropSheet: View {
    @ObservedObject var studio: Studio
    @State private var preview: CGImage?
    @State private var turns = 0
    @State private var choice = 0
    @State private var portrait = false
    @State private var crop = CGRect.zero
    @State private var start: CGRect?
    @State private var handle = -1
    private let ratios: [CGFloat] = [0, 1, 4 / 3, 3 / 2, 16 / 9, 9 / 16]
    private var ratio: CGFloat {
        let value = ratios[choice]
        if value == 0 { return 0 }
        return portrait ? min(value, 1 / value) : max(value, 1 / value)
    }
    var image: CGImage? { studio.sources[studio.doc.base?.media.image] }
    var size: CGSize {
        let s = image?.size ?? CGSize(width: 1, height: 1)
        return turns % 2 == 0 ? s : CGSize(width: s.height, height: s.width)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("裁剪与旋转").font(.title2.bold())
                Spacer()
                Text("\(Int(crop.integral.width)) × \(Int(crop.integral.height)) px").foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack {
                StudioTabs(title: "比例", options: Array(ratios.indices), selection: $choice) {
                    ["自由", "1:1", "4:3", "3:2", "16:9", "9:16"][$0]
                }
                Button {
                    portrait.toggle()
                    reset()
                } label: {
                    Image(systemName: "rectangle.portrait.rotate")
                }.disabled(choice < 2).help("切换横竖比例")
                Button {
                    turns -= 1
                    reset()
                } label: {
                    Image(systemName: "rotate.left")
                }.help("逆时针旋转")
                Button {
                    turns += 1
                    reset()
                } label: {
                    Image(systemName: "rotate.right")
                }.help("顺时针旋转")
            }
            GeometryReader { proxy in
                let k = size.fit(CGSize(width: proxy.size.width - 38, height: proxy.size.height - 38))
                let viewport = CGRect(
                    center: CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2), size: size.scaled(k))
                let box = crop.applying(CGAffineTransform(scaleX: k, y: k)).moved(viewport.origin)
                ZStack {
                    Color(white: 0.1)
                    if let image {
                        Image(decorative: preview ?? image, scale: 1).resizable()
                            .frame(width: image.size.width * k, height: image.size.height * k)
                            .rotationEffect(.degrees(Double(turns) * 90))
                            .studioAnimation(StudioMotion.change, value: turns)
                    }
                    Canvas { ctx, _ in
                        var mask = Path(viewport)
                        mask.addRect(box)
                        ctx.fill(mask, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
                        ctx.stroke(Path(box), with: .color(.white), lineWidth: 1.5)
                        for i in 1...2 {
                            let x = box.minX + box.width * CGFloat(i) / 3
                            let y = box.minY + box.height * CGFloat(i) / 3
                            var p = Path()
                            p.move(to: .init(x: x, y: box.minY))
                            p.addLine(to: .init(x: x, y: box.maxY))
                            p.move(to: .init(x: box.minX, y: y))
                            p.addLine(to: .init(x: box.maxX, y: y))
                            ctx.stroke(p, with: .color(.white.opacity(0.53)), lineWidth: 1)
                        }
                        for pt in corners(box) {
                            ctx.fill(
                                Path(
                                    roundedRect: CGRect(center: pt, size: .init(width: 10, height: 10)), cornerRadius: 2
                                ), with: .color(.white))
                        }
                    }
                    .studioReveal(on: turns, from: 0.1)
                    .studioReveal(on: ratio, from: 0.45)
                }.clipShape(RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { value in
                            if start == nil {
                                start = crop
                                handle =
                                    corners(box).firstIndex(where: { ($0 - value.startLocation).length < 16 }) ?? -1
                            }
                            guard let start else { return }
                            let delta = CGPoint(x: value.translation.width / k, y: value.translation.height / k)
                            if handle == -1 {
                                crop.origin = CGPoint(
                                    x: (start.minX + delta.x).bounded(0, size.width - start.width),
                                    y: (start.minY + delta.y).bounded(0, size.height - start.height))
                            } else {
                                let pt = corners(start)[(handle + 2) % 4]
                                let left = handle == 0 || handle == 3
                                let top = handle <= 1
                                let maxW = left ? pt.x : size.width - pt.x
                                let maxH = top ? pt.y : size.height - pt.y
                                var w = (start.width + (left ? -delta.x : delta.x)).bounded(1, maxW)
                                var h = (start.height + (top ? -delta.y : delta.y)).bounded(1, maxH)
                                if ratio > 0 {
                                    w = min(maxW, maxH * ratio, abs(delta.x) > abs(delta.y) ? w : h * ratio)
                                    h = w / ratio
                                }
                                crop = CGRect(x: left ? pt.x - w : pt.x, y: top ? pt.y - h : pt.y, width: w, height: h)
                            }
                        }.onEnded { _ in start = nil })
            }
            HStack {
                Button("重置") {
                    // Reset to the nearest whole turn instead of spinning back
                    // through every prior rotation.
                    turns = Int((Double(turns) / 4).rounded()) * 4
                    choice = 0
                    reset()
                }
                Spacer()
                Button("取消") { studio.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("应用裁剪") {
                    let box = crop.integral.intersection(CGRect(origin: .zero, size: size))
                    studio.sheet = nil
                    studio.applyCrop(box, turns: (turns % 4 + 4) % 4)
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(23).frame(width: 756, height: 566).background(Color(nsColor: .windowBackgroundColor))
        .onAppear { reset() }
        .task {
            guard let image, let e = studio.doc.base else { return }
            let settings = e.media.settings
            preview = await Task.detached {
                Filters.shared.image(image, key: e.ref?.asset, recipe: settings, maxEdge: 1600)
            }.value
        }
        .onChange(of: choice) { _, v in
            portrait = v == 5
            reset()
        }
    }
    func corners(_ r: CGRect) -> [CGPoint] {
        [r.origin, .init(x: r.maxX, y: r.minY), .init(x: r.maxX, y: r.maxY), .init(x: r.minX, y: r.maxY)]
    }
    func reset() {
        guard ratio > 0 else {
            crop = CGRect(origin: .zero, size: size)
            return
        }
        let h = min(size.height, size.width / ratio)
        crop = CGRect(center: CGPoint(x: size.width / 2, y: size.height / 2), size: CGSize(width: h * ratio, height: h))
    }
}
