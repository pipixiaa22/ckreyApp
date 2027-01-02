import AppKit
import SwiftUI

/// Workbench-only controls are kept outside the still editor. The film,
/// transport and upload each publish independently so every playback tick
/// doesn't trigger a redraw of the inspector or gallery.
struct FilmView: View {
    let studio: Studio
    @Bindable var work: FilmWorkspace
    @State private var monitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            FilmSplit(inspector: FilmInspector(work: work)) {
                VStack(spacing: 0) {
                    topBar
                    Divider()
                    FilmStage(work: work, player: work.player)
                    Divider()
                    FilmPageRail(work: work, studio: studio)
                }
            }
            VStack(spacing: 0) {
                Divider()
                FilmTransport(work: work, player: work.player)
                if work.showTimeline {
                    FilmTimeline(work: work, player: work.player)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .studioEntrance(y: 14, delay: 0.03)
            FilmJobBar(work: work, delivery: work.delivery)
        }
        .studioAnimation(StudioMotion.smooth, value: work.showTimeline)
        .studioButtons(.automatic)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $work.panel, onDismiss: { work.player.stopAudition() }) { panel in
            Group {
                switch panel {
                case .pages: FilmPagePicker(work: work, studio: studio)
                case .scene: FilmSceneSheet(work: work)
                case .music: FilmMusicSheet(work: work)
                case .effects: FilmEffectsSheet(work: work)
                case .record:
                    if let cue = work.cue { FilmRecordingSheet(work: work, cue: cue, mode: work.localVoiceMode) }
                case .roles: FilmRolesSheet(work: work)
                case .speech: FilmSpeechStudio(work: work)
                case .generate:
                    if let batch = work.speechBatch {
                        FilmSpeechReview(batch: batch, confirm: { work.startQueue(batch, replaceExisting: $0) },
                            replaceExisting: false)
                    }
                case .assign: FilmAssignSheet(work: work)
                case .sync: FilmSyncSheet(work: work)
                case .split: FilmSplitSheet(work: work)
                case .export: FilmExportSheet(work: work, delivery: work.delivery)
                case .overview: FilmOverview(work: work)
                }
            }
            .studioButtons(.automatic)
        }
        .onChange(of: studio.revision) { _, _ in work.sync() }
        .onChange(of: work.panel) { _, next in if next != nil { work.player.pause() } }
        .onAppear {
            if monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak work = work] event in
                    if work?.panel == .speech, event.window?.sheetParent != nil,
                        event.keyCode == 6, event.modifierFlags.contains(.command),
                        event.modifierFlags.intersection([.control, .option]).isEmpty
                    {
                        // The main app replaces AppKit's Undo command with project
                        // history. Keep text edits local while the sheet is open.
                        if let text = event.window?.firstResponder as? NSTextView, text.isEditable {
                            if event.modifierFlags.contains(.shift) { text.undoManager?.redo() }
                            else { text.undoManager?.undo() }
                        }
                        return nil
                    }
                    guard let work, work.studio?.showingFilm == true, work.panel == nil, work.studio?.sheet == nil,
                        event.window?.isKeyWindow == true, event.window?.sheetParent == nil,
                        !(event.window?.firstResponder is NSTextView)
                    else { return event }
                    if let key = KeyChord(event), let studio = work.studio,
                       studio.shortcuts[.recordLine] == key, studio.available(.recordLine) {
                        if !event.isARepeat { studio.performShortcut(.recordLine) }
                        return nil
                    }
                    guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
                    else { return event }
                    if event.keyCode == 49 {
                        if !event.isARepeat { work.player.toggle() }
                        return nil
                    }
                    if event.keyCode == 53 {
                        work.ordering = nil
                        work.assigningRole = nil
                        work.player.pause()
                        work.player.stopAudition()
                        return nil
                    }
                    return event
                }
            }
        }
        .onDisappear {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
        .alert(
            "视频工作台",
            isPresented: Binding(
                get: { work.problem != nil && work.panel == nil },
                set: { if !$0 { work.problem = nil } })
        ) {
            Button("知道了") { work.problem = nil }
        } message: {
            Text(work.problem ?? "")
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                work.panel = .pages
            } label: {
                Label("\(work.draft.scenes.count) 页 → 1 个 MP4", systemImage: "square.stack")
            }
            Picker(
                "画幅",
                selection: Binding(
                    get: { work.draft.ratio },
                    set: { value in
                        work.edit("更改成片画幅") { $0.ratio = value }
                    })
            ) {
                ForEach(FilmRatio.allCases, id: \.self) { Text($0.rawValue) }
            }.labelsHidden().frame(width: 127)
            Button {
                work.panel = .scene
            } label: {
                Label("镜头与转场", systemImage: "slider.horizontal.3")
            }
            Spacer(minLength: 0)
            if let shot = work.shot {
                Text("第 \(shot.number) 页 · \(FilmClock.time(shot.duration))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }.controlSize(.regular).padding(.horizontal, 16).frame(height: 46)
    }
}

/// Only the split needs to observe pointer movement. Neither the playback
/// plan nor the document changes when the preview is resized.
private struct FilmSplit<Inspector: View, Preview: View>: View {
    let inspector: Inspector
    @ViewBuilder let preview: () -> Preview
    private let defaultWidth: CGFloat = 354
    @State private var preferredWidth: CGFloat?
    @GestureState private var resize: CGFloat?
    @State private var hovering = false

    var body: some View {
        GeometryReader { proxy in
            let minimum: CGFloat = 320
            let limit = max(minimum, proxy.size.width - 590)
            let initial = (preferredWidth ?? defaultWidth).bounded(minimum, limit)
            let width = (initial - (resize ?? 0)).bounded(minimum, limit)
            HStack(spacing: 0) {
                preview().frame(maxWidth: .infinity)
                Divider()
                inspector.frame(width: width).background(.background)
            }
            .overlay(alignment: .trailing) {
                Color.clear
                    .frame(width: 10)
                    .overlay {
                        Rectangle()
                            .fill(Color.accentColor.opacity(resize != nil ? 0.95 : hovering ? 0.65 : 0))
                            .frame(width: 2)
                            .studioAnimation(value: hovering || resize != nil)
                    }
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .onHover { hovering = $0 }
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .updating($resize) { value, delta, _ in delta = value.translation.width }
                            .onEnded { preferredWidth = (initial - $0.translation.width).bounded(minimum, limit) }
                    )
                    .simultaneousGesture(TapGesture(count: 2).onEnded { preferredWidth = nil })
                    .help("拖动调整属性栏宽度，双击恢复默认宽度")
                    .accessibilityElement()
                    .accessibilityLabel("对白与配音栏宽度")
                    .accessibilityValue(String(Int(width)))
                    .accessibilityAdjustableAction { direction in
                        preferredWidth = (width + (direction == .increment ? 10 : -10)).bounded(minimum, limit)
                    }
                    .allowsWindowActivationEvents(true)
                    .offset(x: 5 - width)
            }
        }
    }
}

extension View {
    func filmCard(selected: Bool, targeted: Bool = false) -> some View {
        contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.06))
                    .strokeBorder(targeted || selected ? Color.accentColor : .clear, lineWidth: 1.5)
                    .studioAnimation(StudioMotion.change, value: selected)
                    .studioAnimation(value: targeted)
            }
            .studioHover(.tile(8))
    }
}

struct FilmStage: View {
    let work: FilmWorkspace
    let player: FilmPlayback
    @State private var reference: CGImage?
    @State private var showNumbers = true
    private struct ReferenceKey: Equatable {
        let page: UUID
        let scene: FilmScene
        let size: CGSize
    }
    private var referenceKey: ReferenceKey? {
        guard work.ordering != nil || work.assigningRole != nil, let page = work.page, let plan = work.plan else {
            return nil
        }
        return ReferenceKey(page: page.id, scene: work.scene, size: plan.size)
    }

    var body: some View {
        ZStack {
            Color(red: 0.085, green: 0.092, blue: 0.108)
            let pending = player.placeholder
            let fallback = pending?.scene == work.sceneID && player.error == nil && work.problem == nil
                && (work.plan == nil || work.plan?.size == pending?.size) ? pending : nil
            if let canvas = work.plan?.size ?? fallback?.size, let page = work.page {
                GeometryReader { proxy in
                    let size = canvas.scaled(canvas.fit(proxy.size))
                    ZStack(alignment: .topLeading) {
                        let preview = player.image ?? fallback?.image
                        if let image = (!player.playing && (work.ordering != nil || work.assigningRole != nil))
                            ? reference ?? preview : preview
                        {
                            Image(decorative: image, scale: 1)
                                .resizable().frame(width: size.width, height: size.height)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4)
                                        .strokeBorder(.white.opacity(0.09), lineWidth: 1)
                                        .allowsHitTesting(false)
                                }
                                .shadow(color: .black.opacity(0.20), radius: 8, y: 3)
                        } else {
                            ProgressView().controlSize(.large).frame(width: size.width, height: size.height)
                        }
                        if !player.playing && (showNumbers || work.ordering != nil || work.assigningRole != nil) {
                            ForEach(Array(work.scene.cues.enumerated()), id: \.element.id) { i, line in
                                if let target = line.target, let entry = target.lookup(page.artwork), !entry.hidden {
                                    let usingReference = (work.ordering != nil || work.assigningRole != nil) && reference != nil
                                    let motion = usingReference ? nil : work.shot?.motion
                                    let rect = motion?.projection(at: player.head / FilmClock.frame * FilmClock.frame, size: size)
                                        .map(entry.box, from: page.artwork.rect)
                                        ?? work.scene.map(entry.box, art: page.artwork, size: size)
                                    if rect.intersects(CGRect(origin: .zero, size: size)) {
                                        stageControl(line, index: i, rect: rect, size: size)
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }.padding(18)
            } else if work.problem == nil {
                ProgressView()
            }
            if !player.playing {
                VStack {
                    HStack {
                        let required = work.ordering != nil || work.assigningRole != nil
                        let visible = showNumbers || required
                        Button { showNumbers.toggle() } label: {
                            Label("编号", systemImage: visible ? "number.circle.fill" : "number.circle")
                                .labelStyle(.titleAndIcon).font(.callout.weight(.semibold))
                                .foregroundStyle(.white.opacity(visible ? 1 : 0.7))
                                .padding(.horizontal, 11).frame(height: 30)
                                .background(.regularMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(visible ? 0.22 : 0.08)))
                                .contentShape(Capsule())
                        }
                        .environment(\.colorScheme, .dark)
                        .buttonStyle(PressStyle(hover: .prominent))
                        .studioAnimation(value: visible)
                        .disabled(required)
                        .accessibilityValue(visible ? "已显示" : "已隐藏")
                        .help(required ? "点选期间需要显示编号" : "只在编辑时显示编号，成片不含编号")
                        Spacer()
                        if required {
                            HStack {
                                Text(work.ordering != nil ? "依次点选气泡" : "点选角色的气泡")
                                Button("完成") {
                                    if work.ordering != nil { work.finishOrder() }
                                    work.assigningRole = nil
                                }.studioButtons(.borderedProminent)
                            }
                            .padding(.leading, 12).padding(.trailing, 4).frame(height: 32)
                            .background(.regularMaterial, in: Capsule()).environment(\.colorScheme, .dark)
                        }
                    }.foregroundStyle(.white)
                    Spacer()
                    if let error = player.error {
                        Text(error).lineLimit(3).padding(10).background(
                            .regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    } else if work.scene.cues.isEmpty {
                        Text("画面内已印好的文字会始终可见，可添加旁白或使用无字底图。")
                            .font(.callout).foregroundStyle(.white).padding(10).background(
                                .black.opacity(0.7), in: Capsule())
                    }
                }.padding(12)
            }
        }
        .task(id: referenceKey) {
            reference = nil
            guard referenceKey != nil, let shot = work.shot, let plan = work.plan else { return }
            let size = plan.size
            let store = work.store
            let task = Task.detached(priority: .userInitiated) {
                try await FilmFrames.reference(shot, store: store, size: size)
            }
            let result = try? await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            if !Task.isCancelled { reference = result }
        }
    }

    private func stageControl(_ cue: FilmCue, index: Int, rect: CGRect, size: CGSize) -> some View {
        let chosen = work.ordering?.firstIndex(of: cue.id)
        let value = work.ordering == nil ? "\(index + 1)" : (chosen.map { "\($0 + 1)" } ?? "·")
        let selected = work.cueID == cue.id || chosen != nil
        let tint = selected ? Color.accentColor : FilmStyle.tint(work.draft, cue)
        let box = rect.intersection(CGRect(origin: .zero, size: size))
        let x = box.midX.bounded(12, max(12, size.width - 12))
        let y = box.midY.bounded(12, max(12, size.height - 12))
        return Button {
            work.tap(cue.id)
        } label: {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).strokeBorder(
                    tint.opacity(selected ? 0.85 : 0.3), style: .init(lineWidth: 1, dash: [3, 2]))
                Text(value).font(.caption.bold().monospacedDigit()).foregroundStyle(.white)
                    .frame(minWidth: 22, minHeight: 22).background(tint, in: Circle()).shadow(radius: 3)
                    .offset(x: -16, y: -14)
            }.frame(width: max(24, box.width), height: max(24, box.height)).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.98, hover: .tile(6)))
        .studioAnimation(StudioMotion.change, value: selected)
        .help("\(index + 1) · \(cue.text)\n拖入录音以绑定")
        .accessibilityLabel("第 \(index + 1) 句，\(cue.text)，\(cue.state)")
        .dropDestination(for: URL.self) { urls, _ in
            work.ingest(urls, into: .cue(cue.id))
            return true
        }
        .position(x: x, y: y)
    }
}

enum FilmStyle {
    static func tint(_ draft: FilmDraft, _ cue: FilmCue) -> Color {
        let colors: [Color] = [.blue, .orange, .teal, .pink, .purple, .indigo, .green]
        guard let i = draft.roles.firstIndex(where: { $0.id == cue.role }) else { return .gray }
        return colors[i % colors.count]
    }
}

private struct FilmPageRail: View {
    let work: FilmWorkspace
    let studio: Studio
    @Environment(\.studioReduceMotion) private var reduced

    var body: some View {
        #if DEBUG
            let _ = { if BodyProbe.hit("rail") { Self._printChanges() } }()
        #endif
        let scenes = work.draft.scenes
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                ReorderStack(
                    ids: scenes.map(\.id), axis: .horizontal, length: 137, spacing: 8, scroll: proxy,
                    move: { id, index in work.moveScene(id, to: scenes[index].id) }
                ) { index in
                    let scene = scenes[index]
                    #if DEBUG
                        let _ = BodyProbe.hit("card")
                    #endif
                    let selected = scene.id == work.sceneID
                    let page = studio.publication.pages.first { $0.id == scene.page }
                    Button {
                        work.selectScene(scene.id)
                    } label: {
                        HStack(spacing: 7) {
                            if let page {
                                PageThumbnail(page: page, studio: studio).frame(width: 36, height: 42)
                            } else {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(page?.title ?? "页面已移除").lineLimit(1).truncationMode(.middle)
                                Text("\(scene.cues.count) 句 · \(scene.transition.rawValue)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(width: 82, alignment: .leading)
                        }
                        .padding(6)
                        .filmCard(selected: selected)
                    }
                    .buttonStyle(PressStyle(scale: 0.98, hover: .none))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }.padding(.horizontal, 12)
            }.frame(height: 68)
                .onChange(of: work.sceneID) { _, id in
                    withAnimation(reduced ? nil : StudioMotion.change) { proxy.scrollTo(id) }
                }
        }
    }
}

private struct FilmTransport: View {
    let work: FilmWorkspace
    @Bindable var player: FilmPlayback
    var body: some View {
        #if DEBUG
            let _ = { if BodyProbe.hit("transport") { Self._printChanges() } }()
        #endif
        HStack(spacing: 10) {
            Button {
                player.toggle()
            } label: {
                Image(systemName: player.playing ? "pause.fill" : "play.fill").frame(width: 18)
            }.studioButtons(.borderedProminent).help("播放或暂停  空格")
            Text("\(FilmClock.time(player.head)) / \(FilmClock.time(work.plan?.duration ?? 0))")
                .font(.system(.callout, design: .monospaced))
            Slider(
                value: Binding(get: { Double(player.head) }, set: { player.seek(Int($0)) }),
                in: 0...Double(max(1, (work.plan?.duration ?? 1) - 1))
            ).accessibilityLabel("全片播放头")
            Button("播放本页") { work.playPage() }
            Toggle(isOn: $player.looping) { Image(systemName: "repeat") }.toggleStyle(.button).help("循环播放当前范围")
            Picker("试听", selection: $player.solo) {
                ForEach(FilmSolo.allCases, id: \.self) { Text($0.rawValue) }
            }.labelsHidden().frame(width: 81)
            Button {
                work.panel = .music
            } label: {
                Label("配乐", systemImage: "music.note")
            }
            Button { work.panel = .effects } label: {
                Label("音效", systemImage: "waveform")
            }.help("添加音效，设置裁剪、音量和对白锚点")
            Button {
                work.showTimeline.toggle()
            } label: {
                Label(work.showTimeline ? "收起" : "时间线", systemImage: "timeline.selection")
            }
        }.disabled(work.plan == nil).padding(.horizontal, 14).frame(height: 48)
    }
}

struct FilmJobBar: View {
    let work: FilmWorkspace
    @ObservedObject var delivery: FilmDelivery
    var body: some View {
        if delivery.running || delivery.result != nil || delivery.error != nil {
            Divider()
            HStack {
                if delivery.running {
                    ProgressView(value: delivery.progress.fraction).frame(width: 110)
                    Text(delivery.progress.phase)
                    if let eta = delivery.progress.remaining {
                        Text("约 \(Int(eta.rounded(.up))) 秒").foregroundStyle(.secondary)
                    }
                    Button("取消任务") { delivery.cancel() }
                } else {
                    Text(delivery.error ?? delivery.result ?? "").lineLimit(1).truncationMode(.middle)
                    if let file = delivery.localURL {
                        Button("在访达中查看") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    }
                    Button("关闭") { delivery.dismiss() }
                }
                Spacer()
                Button("查看详情") {
                    if work.studio?.showingFilm == false { work.studio?.startFilm() }
                    work.panel = .export
                }
            }.padding(.horizontal).frame(height: 36)
        }
        if work.loading || work.voiceTaskLabel != nil || !work.message.isEmpty {
            HStack {
                if work.loading || work.voiceTaskLabel != nil { ProgressView().controlSize(.small) }
                Text(work.loading ? "导入录音…" : work.voiceTaskLabel ?? work.message).lineLimit(1)
                Spacer()
                if work.loading { Button("取消导入") { work.cancelImport() } }
                if work.voiceTaskLabel != nil { Button("停止生成") { work.stopQueue() } }
                if !work.message.isEmpty { Button("关闭提示") { work.message = "" } }
            }.padding(.horizontal).frame(height: 34)
        }
    }
}
