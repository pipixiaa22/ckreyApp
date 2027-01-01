import SwiftUI

struct FilmWave: View {
    let peaks: [Float]
    var start = 0.0
    var end = 1.0
    var tint: Color = .accentColor
    var speech = false
    var body: some View {
        #if DEBUG
            let _ = { if BodyProbe.hit("wave") { Self._printChanges() } }()
        #endif
        Canvas { context, size in
            guard !peaks.isEmpty, size.width > 0 else { return }
            let count = max(1, Int(min(4000, size.width / 2)))
            var path = Path()
            for i in 0..<count {
                let f = start + Double(i) / Double(count) * (end - start)
                let position = Int(f * Double(peaks.count)).bounded(0, peaks.count - 1)
                let amplitude: CGFloat
                if speech {
                    // Keep short, quiet consonants visible while trimming.
                    // Use the live meter's dB scale only in speech editors.
                    let next = start + Double(i + 1) / Double(count) * (end - start)
                    let upper = Int(next * Double(peaks.count)).bounded(position + 1, peaks.count)
                    let meter = VoiceMeter(peak: peaks[position..<upper].max() ?? 0)
                    amplitude = CGFloat(meter.fraction)
                } else {
                    amplitude = CGFloat(min(1, peaks[position]))
                }
                let peak = max(1, amplitude * size.height * 0.49)
                let x = size.width * (CGFloat(i) + 0.5) / CGFloat(count)
                path.move(to: CGPoint(x: x, y: size.height / 2 - peak))
                path.addLine(to: CGPoint(x: x, y: size.height / 2 + peak))
            }
            context.stroke(path, with: .color(tint), lineWidth: 1.4)
        }.allowsHitTesting(false)
    }
}

// LazyHStack estimates widths outside the viewport. Use the actual visible
// shot's anchor so jumping over clips of different lengths cannot shift the cursor.
private struct TrackBounds: PreferenceKey {
    static var defaultValue: [Int: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, last in last })
    }
}

/// Keep the clock outside the lazy track builder. Only one cursor exists
/// for the whole strip, regardless of the number of visible shots.
private struct PlayheadOverlay: View {
    let player: FilmPlayback
    let zoom: CGFloat
    let plan: FilmPlan
    let bounds: [Int: Anchor<CGRect>]
    var body: some View {
        #if DEBUG
            let _ = { if BodyProbe.hit("head") { Self._printChanges() } }()
        #endif
        let head = player.head
        let start = plan.shots[plan.shotIndex(at: head)].start
        if let anchor = bounds[start] {
            GeometryReader { proxy in
                Rectangle().fill(Color.red).frame(width: 1.5, height: proxy.size.height)
                    .offset(x: proxy[anchor].minX + CGFloat(head - start) * zoom / 48000)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct FilmTimeline: View {
    let work: FilmWorkspace
    let player: FilmPlayback
    @State private var zoom: CGFloat = 58
    @State private var dragHint: String?
    private var effectHeight: CGFloat {
        guard work.draft.effects?.isEmpty == false else { return 0 }
        return work.showEffects ? 46 : 20
    }
    private var height: CGFloat { 116 + effectHeight }
    private func x(_ n: Int) -> CGFloat { CGFloat(n) * zoom / 48000 }

    var body: some View {
        #if DEBUG
            let _ = { if BodyProbe.hit("timeline") { Self._printChanges() } }()
        #endif
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Button {
                            zoom = max(12, zoom / 1.5)
                        } label: {
                            Image(systemName: "minus.magnifyingglass")
                        }
                        Button {
                            zoom = min(220, zoom * 1.5)
                        } label: {
                            Image(systemName: "plus.magnifyingglass")
                        }
                    }.buttonStyle(.plain).frame(height: 22)
                    Text("画面").frame(height: 30)
                    Text("对白").frame(height: 34)
                    Text("配乐").frame(height: 30)
                    if effectHeight > 0 {
                        HStack(spacing: 3) {
                            Button { work.showEffects.toggle() } label: {
                                Image(systemName: work.showEffects ? "chevron.down" : "chevron.right")
                            }.help(work.showEffects ? "折叠音效轨" : "展开音效轨")
                            Button("音效") { work.panel = .effects }
                        }.buttonStyle(.plain).frame(height: effectHeight)
                    }
                }.frame(width: 72).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Divider()
                if let plan = work.plan {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 0) {
                                ForEach(plan.shots, id: \.scene.id) { shot in
                                    tracks(shot, plan: plan).frame(width: x(shot.duration), height: height)
                                        .anchorPreference(key: TrackBounds.self, value: .bounds) { [shot.start: $0] }
                                        .id(shot.scene.id)
                                }
                            }.frame(height: height)
                                .overlayPreferenceValue(TrackBounds.self) { bounds in
                                    PlayheadOverlay(player: player, zoom: zoom, plan: plan, bounds: bounds)
                                }
                        }
                        .onChange(of: work.sceneID) { _, id in proxy.scrollTo(id, anchor: .center) }
                        .onAppear { proxy.scrollTo(work.sceneID, anchor: .center) }
                    }
                } else {
                    Spacer()
                }
            }.frame(height: height + 8)
        }.background(.bar)
            .overlay(alignment: .top) {
                if let dragHint { Text(dragHint).font(.callout).padding(6).background(.regularMaterial, in: Capsule()) }
            }
    }

    private func tracks(_ shot: FilmPlan.Shot, plan: FilmPlan) -> some View {
        #if DEBUG
            _ = BodyProbe.hit("track")
        #endif
        let width = x(shot.duration)
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                Text(FilmClock.time(shot.start)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).padding(.leading, 4).frame(width: width, height: 22, alignment: .leading)
                    .background(.secondary.opacity(0.035))
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { value in
                            player.seek(shot.start + FilmClock.samples(value.location.x / zoom))
                        })
                HStack(spacing: 0) {
                    HStack(spacing: 3) {
                        handle(shot, start: true)
                        Text("\(shot.number) · \(shot.page.title)").font(.caption.weight(.medium)).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        handle(shot, start: false)
                    }
                    .frame(width: max(1, x(shot.end - shot.start)), height: 28)
                    .background(
                        Color.blue.opacity(work.sceneID == shot.scene.id ? 0.24 : 0.10),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
                    .contentShape(Rectangle()).onTapGesture { work.selectScene(shot.scene.id) }
                    .draggable("shot:" + shot.scene.id.uuidString)
                    .dropDestination(for: String.self) { values, _ in
                        guard let input = values.first else { return false }
                        if input.hasPrefix("shot:"), let id = UUID(uuidString: String(input.dropFirst(5))) {
                            work.moveScene(id, to: shot.scene.id)
                        } else if let id = UUID(uuidString: input) {
                            work.rehome(id, to: shot.scene.id)
                        } else {
                            return false
                        }
                        return true
                    }
                    if shot.transitionDuration > 0 {
                        Button {
                            work.selectScene(shot.scene.id)
                            work.panel = .scene
                        } label: {
                            Image(
                                systemName: shot.scene.transition == .black
                                    ? "circle.lefthalf.filled" : "rectangle.on.rectangle"
                            )
                            .font(.caption2).frame(width: x(shot.transitionDuration), height: 28)
                            .background(.secondary.opacity(0.2))
                        }.buttonStyle(.plain).help("调整转场")
                    }
                }.frame(height: 30)
                ZStack(alignment: .leading) {
                    Color.clear
                    ForEach(shot.lines, id: \.cue.id) { line in
                        voice(line).offset(x: x(line.start - shot.start))
                    }
                }.frame(width: width, height: 34)
                music(shot, plan: plan).frame(width: width, height: 30)
                if effectHeight > 0 { effects(shot, plan: plan).frame(width: width, height: effectHeight) }
            }
        }.clipped()
    }

    private func handle(_ shot: FilmPlan.Shot, start: Bool) -> some View {
        let empty = shot.lines.isEmpty
        let original = empty ? shot.scene.emptyDuration : start ? shot.scene.lead : shot.scene.tail
        func changed(_ value: DragGesture.Value) -> Int {
            let d = FilmClock.samples(value.translation.width / zoom)
            return (original + (start ? -d : d)).bounded(empty ? 1600 : 0, FilmClock.rate * 60)
        }
        return RoundedRectangle(cornerRadius: 2).fill(Color.blue.opacity(0.7)).frame(width: 4, height: 15)
            .padding(.horizontal, 3).contentShape(Rectangle()).help(start ? "拖动调页首原画" : "拖动调页尾停留")
            .highPriorityGesture(
                DragGesture(minimumDistance: 2).onChanged { value in
                    dragHint = (empty ? "停留 " : start ? "页首 " : "页尾 ") + FilmClock.time(changed(value))
                }.onEnded { value in
                    dragHint = nil
                    work.selectScene(shot.scene.id)
                    work.editScene("调整镜头停留") { scene in
                        if empty {
                            scene.emptyDuration = changed(value)
                        } else if start {
                            scene.lead = changed(value)
                        } else {
                            scene.tail = changed(value)
                        }
                    }
                })
    }

    private func voice(_ line: FilmPlan.Line) -> some View {
        let cue = line.cue
        let tint = FilmStyle.tint(work.draft, cue)
        return HStack(spacing: 0) {
            Rectangle().fill(tint).frame(width: 5).contentShape(Rectangle())
                .help("拖动改变句前停顿")
                .highPriorityGesture(
                    DragGesture().onChanged { value in
                        dragHint =
                            "停顿 "
                            + FilmClock.time(max(0, line.pause + FilmClock.samples(value.translation.width / zoom)))
                    }.onEnded { value in
                        dragHint = nil
                        if cue.continuous == nil {
                            work.editCue(cue.id, "拖动句前停顿") {
                                $0.gap = (line.pause + FilmClock.samples(value.translation.width / zoom)).bounded(
                                    0, 480000)
                            }
                        } else {
                            work.message = "连续录音保留原有停顿，请先解除关联。"
                        }
                    })
            ZStack {
                if let take = cue.active {
                    HStack(spacing: 0) {
                        ForEach(take.clips) { clip in
                            let len = Double(clip.source.length)
                            FilmWave(
                                peaks: work.waveforms[clip.source.ref] ?? [], start: Double(clip.lower) / len,
                                end: Double(clip.upper) / len, tint: tint.opacity(0.6)
                            )
                            .frame(width: max(1, x(clip.length) - 5 / CGFloat(take.clips.count)))
                        }
                    }
                } else {
                    Text(cue.text).lineLimit(1).font(.caption2)
                }
            }.frame(maxWidth: .infinity)
        }
        .frame(width: max(1, x(line.end - line.start) - 1), height: 29)
        .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(work.cueID == cue.id ? tint : .clear))
        .clipped().contentShape(Rectangle())
        .onTapGesture(count: 2) {
            work.selectCue(cue.id)
            work.panel = .sync
        }
        .onTapGesture { work.selectCue(cue.id) }
        .help(cue.text + " · 双击校准或裁剪录音")
    }

    private func effects(_ shot: FilmPlan.Shot, plan: FilmPlan) -> some View {
        let active = plan.effects.filter { $0.end > shot.start && $0.start < shot.next }
        return ZStack(alignment: .topLeading) {
            Color.secondary.opacity(0.035)
            ForEach(Array(active.enumerated()), id: \.element.id) { i, effect in
                let lo = max(shot.start, effect.start)
                let hi = min(shot.next, effect.end)
                let source = effect.sound.clip.source
                let start = effect.sound.clip.lower + lo - effect.start
                let h: CGFloat = work.showEffects ? 21 : 5
                Group {
                    if work.showEffects {
                        FilmWave(peaks: work.waveforms[source.ref] ?? [], start: Double(start) / Double(source.length),
                                 end: Double(start + hi - lo) / Double(source.length), tint: .orange)
                    } else { Color.orange.opacity(0.65) }
                }
                .frame(width: max(2, x(hi - lo)), height: h)
                .background(.orange.opacity(0.20), in: RoundedRectangle(cornerRadius: 3))
                .contentShape(Rectangle()).onTapGesture {
                    work.effectID = effect.id
                    work.panel = .effects
                }
                .help(source.name)
                .offset(x: x(lo - shot.start), y: work.showEffects ? CGFloat(i % 2) * 23 + 1 : 7)
            }
        }.clipped()
    }

    private func music(_ shot: FilmPlan.Shot, plan: FilmPlan) -> some View {
        ZStack(alignment: .leading) {
            Color.secondary.opacity(0.04)
            if let track = plan.music {
                let end = track.loop ? plan.duration : min(plan.duration, track.start + track.clip.length)
                let first = max(shot.start, track.start)
                let last = min(shot.next, end)
                if first < last {
                    let length = Double(track.clip.source.length)
                    let offset = track.clip.lower + (first - track.start) % track.clip.length
                    FilmWave(
                        peaks: work.waveforms[track.clip.source.ref] ?? [], start: Double(offset) / length,
                        end: Double(min(track.clip.upper, offset + last - first)) / length, tint: .teal
                    )
                    .frame(width: x(last - first), height: 26).background(.teal.opacity(0.14))
                    .offset(x: x(first - shot.start))
                }
            } else {
                Text("＋ 添加音乐").font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 6)
            }
        }
        .contentShape(Rectangle()).onTapGesture { work.panel = .music }
        .dropDestination(for: URL.self) { urls, _ in
            work.ingest(urls, into: .music)
            return true
        }
    }
}
