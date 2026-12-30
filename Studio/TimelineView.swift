import SwiftUI

struct TimelineViewBar: View {
    @ObservedObject var studio: Studio
    @ObservedObject var player: PreviewPlayer
    @Environment(\.studioReduceMotion) private var reduced
    var body: some View {
        VStack(spacing: 8) {
            if let info = player.info, let media = player.media {
                let videos = studio.doc.videos
                ScrubTrack(studio: studio, player: player, media: media, info: info).frame(height: 32)
                    .studioReveal(on: studio.playingID, from: 0.6)
                HStack(spacing: 13) {
                    if videos.count > 1 {
                        Picker("视频", selection: $studio.playingID) {
                            ForEach(videos) { e in
                                Text(
                                    studio.doc.base?.id == e.id
                                        ? "左侧" : (studio.doc.dual?.right?.id == e.id ? "右侧" : e.title)
                                ).tag(Optional(e.id))
                            }
                        }.labelsHidden().frame(maxWidth: 108).studioHover()
                    }
                    transport("backward.end.fill", "首帧") { player.seek(0) }
                    transport("backward.frame.fill", "上一帧") { player.seek(player.frame - 1) }
                    Button(action: player.toggle) {
                        Image(systemName: player.playing ? "pause.fill" : "play.fill").frame(width: 23)
                            .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                            .studioAnimation(value: player.playing)
                    }
                    .studioButtons(.borderedProminent).clipShape(Capsule()).help(studio.shortcuts.help(.play))
                    transport("forward.frame.fill", "下一帧") { player.seek(player.frame + 1) }
                    transport("forward.end.fill", "末帧") { player.seek(info.count - 1) }
                    Text(clock(player.frame, info) + " / " + clock(info.count, info)).font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Divider().frame(height: 17)
                    Group {
                        Button("入点") { player.mark(true) }.help(studio.shortcuts.help(.markIn))
                        Button("出点") { player.mark(false) }.help(studio.shortcuts.help(.markOut))
                        Button("剪掉", action: player.cut)
                        Button("清除剪切") { player.modify("清除剪切") { m, _ in m.cuts = [] } }.disabled(
                            media.cuts?.isEmpty != false)
                    }
                    Spacer(minLength: 0)
                    Toggle(
                        "倒放",
                        isOn: Binding(
                            get: { media.reverse ?? false },
                            set: { v in player.modify("倒放", reset: true) { m, _ in m.reverse = v } })).studioHover()
                    Toggle(
                        "静音",
                        isOn: Binding(
                            get: { media.muted ?? false }, set: { v in player.modify("静音") { m, _ in m.muted = v } }))
                        .studioHover()
                    Slider(
                        value: Binding(
                            get: { Double(media.speed ?? 100) },
                            set: { value in
                                let n = Int(value)
                                let snap = [10, 25, 35, 50, 75, 100].first { abs($0 - n) < 3 } ?? n
                                if media.speed != snap { player.modify("调整速度") { m, _ in m.speed = snap } }
                            }), in: 10...100,
                        onEditingChanged: { on in
                            if on { studio.beginGroup("调整速度") } else { studio.endGroup() }
                        }
                    ).frame(minWidth: 60, maxWidth: 120).help("播放及导出速度")
                    Text("\(media.speed ?? 100)%").monospacedDigit().frame(width: 38)
                    Button {
                        studio.canvas?.window?.toggleFullScreen(nil)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }.help(studio.shortcuts.help(.fullScreen))
                    Button(action: player.reset) { Image(systemName: "arrow.counterclockwise") }.help("还原视频编辑")
                }.font(.callout).studioButtons(.borderless).lineLimit(1)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 11)
    }
    func transport(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            player.stop()
            action()
        } label: {
            Image(systemName: icon)
        }.help(label)
    }
    func clock(_ frame: Int, _ info: MovieInfo) -> String {
        let seconds = Double(frame) / info.fps
        return String(format: "%02d:%02d.%02d", Int(seconds) / 60, Int(seconds) % 60, Int(seconds * 100) % 100)
    }
}

struct ScrubTrack: View {
    @ObservedObject var studio: Studio
    @ObservedObject var player: PreviewPlayer
    let media: Media, info: MovieInfo
    @State private var mode = 0
    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let end = CGFloat(max(1, info.count - 1))
            let trim = media.trim ?? [0, info.count - 1]
            let x0 = CGFloat(trim[0]) / end * w
            let x1 = CGFloat(trim[1]) / end * w
            Canvas { c, s in
                let box = CGRect(x: 0, y: 6, width: w, height: 20)
                c.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(.secondary.opacity(0.15)))
                c.fill(Path(CGRect(x: x0, y: 6, width: x1 - x0, height: 20)), with: .color(.accentColor.opacity(0.23)))
                for n in 0...100 {
                    let x = CGFloat(n) / 100 * w
                    c.fill(
                        Path(CGRect(x: x, y: 6, width: 1, height: n % 10 == 0 ? 10 : 4)),
                        with: .color(.secondary.opacity(0.45)))
                }
                for cut in media.cuts ?? [] {
                    let start = CGFloat(cut[0]) / end * w
                    let width = CGFloat(cut[1] - cut[0] + 1) / end * w
                    c.fill(Path(CGRect(x: start, y: 6, width: width, height: 20)), with: .color(.red.opacity(0.47)))
                }
                for x in [x0, x1] {
                    c.fill(
                        Path(roundedRect: CGRect(x: x - 3, y: 4, width: 6, height: 24), cornerRadius: 3),
                        with: .color(.accentColor))
                }
                let head = CGFloat(player.frame) / end * w
                c.fill(Path(CGRect(x: head - 1, y: 1, width: 2, height: 31)), with: .color(.primary))
                c.fill(Path(ellipseIn: CGRect(x: head - 4, y: 0, width: 8, height: 8)), with: .color(.primary))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { v in
                    if mode == 0 {
                        player.stop()
                        mode = abs(v.startLocation.x - x0) < 7 ? 1 : (abs(v.startLocation.x - x1) < 7 ? 2 : 3)
                        if mode != 3 { studio.beginGroup("调整剪辑范围") }
                    }
                    let n = Int((v.location.x / w * end).rounded()).bounded(0, info.count - 1)
                    if mode != 3 { player.mark(mode == 1, at: n) }
                    player.seek(n)
                }.onEnded { _ in
                    studio.endGroup()
                    mode = 0
                })
        }.accessibilityLabel("视频时间线")
    }
}
