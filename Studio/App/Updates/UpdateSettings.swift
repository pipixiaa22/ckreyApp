import AppKit
import SwiftUI

struct UpdateSettings: View {
    @ObservedObject var updates: SoftwareUpdates
    let onRestart: () -> Void
    @State private var approved: StudioRelease?
    @State private var restartWhenReady = false

    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—" }

    var body: some View {
        let compact = updates.progress.active
        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 10 : 14) {
                HStack(spacing: 12) {
                    UpdateIcon()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("漫格").font(.title2.bold())
                        Text("版本 \(updates.installed)（构建 \(build)）").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link("发布记录 ↗", destination: StudioRelease.releases).buttonStyle(.link)
                }
                VStack(spacing: compact ? 9 : 12) {
                    updateRow
                    Divider()
                    setting("自动检查更新", "每天在使用漫格时检查一次。") {
                        Toggle("自动检查更新", isOn: Binding(get: { updates.automatic }, set: { updates.setAutomatic($0) }))
                            .toggleStyle(.switch).labelsHidden()
                    }
                    Divider()
                    setting("自动下载，退出时安装", "同时开启自动检查，下载完成后在正常退出时安装。") {
                        Toggle("自动下载，退出时安装", isOn: Binding(
                            get: { updates.installOnQuit }, set: { updates.setInstallOnQuit($0) }
                        )).toggleStyle(.switch).labelsHidden()
                    }
                }
                .studioPanel(padding: compact ? 13 : 16)
                VStack(spacing: compact ? 9 : 12) {
                    resource("反馈问题", "在 GitHub 上提交", url: StudioRelease.issues)
                    Divider()
                    resource("源代码", "在 GitHub 上查看", url: StudioRelease.homepage)
                }
                .studioPanel(padding: compact ? 13 : 16)
            }
            .padding(2)
        }
        .studioScrollFade()
        .onAppear { updates.dismissNotice() }
        .onDisappear { updates.leaveSettings() }
        .sheet(item: Binding(get: { updates.review }, set: { if $0 == nil { updates.dismissReview() } }),
               onDismiss: beginApprovedUpdate) { release in
            UpdateReview(release: release, installed: updates.installed, ready: updates.progress == .ready) {
                approved = release
                updates.dismissReview()
            } cancel: {
                if updates.progress == .ready { updates.cancelDownload() }
                updates.dismissReview()
            }
        }
        .onChange(of: updates.progress) { _, state in
            if state == .ready && restartWhenReady { onRestart() }
            if !state.active || state == .ready { restartWhenReady = false }
        }
        .onChange(of: updates.notice) { _, release in
            if release != nil { updates.dismissNotice() }
        }
    }

    // Dismiss the nested sheet before delegating to Settings' save/restart flow.
    private func beginApprovedUpdate() {
        guard let approved else { return }
        self.approved = nil
        guard updates.status == .available(approved) else { return }
        if updates.progress == .ready {
            onRestart()
        } else if !updates.progress.active {
            restartWhenReady = true
            updates.download(approved)
        }
    }

    private func setting<Control: View>(_ title: String, _ detail: String,
                                         @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control().fixedSize()
        }
    }

    private func resource(_ title: String, _ detail: String, url: URL) -> some View {
        setting(title, detail) {
            Link(destination: url) {
                Label("打开", systemImage: "arrow.up.right").frame(minWidth: 68)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("打开\(title)")
        }
    }

    private var lastCheck: String {
        guard let date = updates.lastSuccess else { return "查看 GitHub 上的最新正式版。" }
        return "上次成功检查　" + date.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder private var updateRow: some View {
        switch updates.status {
        case .available(let release):
            transfer(release)
        case .checking:
            setting("检查更新", "正在获取 GitHub 最新正式版…") {
                ProgressView().controlSize(.small)
            }
        default:
            VStack(alignment: .leading, spacing: 8) {
                setting(updates.status == .current ? "已是最新版本" : "检查更新", lastCheck) {
                    Button("立即检查") { updates.check(manual: true) }
                        .buttonStyle(.bordered).accessibilityLabel("立即检查更新")
                }
                if case .failed(let reason) = updates.status {
                    Label(reason, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if updates.status == .noRelease {
                    Text("暂未找到公开的正式版。").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func transfer(_ release: StudioRelease) -> some View {
        switch updates.progress {
        case .preparing, .downloading, .verifying:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if case .downloading(let done, let total) = updates.progress {
                        Text("正在下载 " + ByteCountFormatter.string(fromByteCount: done, countStyle: .file)
                            + " / " + ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
                            .monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                        Text(updates.progress == .preparing ? "正在验证更新信息…" : "正在校验并准备安装…")
                    }
                    Spacer()
                    Button("取消下载") { restartWhenReady = false; updates.cancelDownload() }
                }
                if case .downloading(let done, let total) = updates.progress {
                    ProgressView(value: Double(done), total: Double(total))
                }
                Text(restartWhenReady ? "请保持此页打开，完成后将保存作品并重启漫格。" :
                        (updates.installOnQuit ? "可以继续编辑，下载完成后正常退出即可安装。" : "可以继续编辑，下载完成后请回到此页安装。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .ready:
            setting("漫格 \(release.version) 已就绪",
                    updates.installOnQuit ? "正常退出时会自动安装。" : "已下载并通过校验。") {
                Button("查看更新", action: updates.showReview).buttonStyle(.borderedProminent)
            }
        case .installing:
            Label("正在安装更新…", systemImage: "arrow.triangle.2.circlepath")
        case .idle, .failed:
            VStack(alignment: .leading, spacing: 8) {
                setting("发现漫格 \(release.version)", lastCheck) {
                    HStack {
                        Button("重新检查") { updates.check(manual: true) }
                        Button("查看更新", action: updates.showReview).buttonStyle(.borderedProminent)
                    }
                }
                if case .failed(let reason) = updates.progress {
                    Text(reason).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct UpdateIcon: View {
    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable().frame(width: 60, height: 60).accessibilityHidden(true)
    }
}

private struct UpdateReview: View {
    let release: StudioRelease
    let installed: String
    let ready: Bool
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                UpdateIcon()
                VStack(alignment: .leading, spacing: 5) {
                    Text("发现新版本 · 漫格 \(release.version)").font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 8) {
                        Text("当前版本 \(installed)")
                        if ready {
                            Text("·  已下载并通过校验")
                        } else if let size = release.size {
                            Text("·  " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        }
                    }.foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("本次更新").font(.headline)
                    Spacer()
                    Link("完整发布说明 ↗", destination: release.page).buttonStyle(.link).font(.callout)
                }
                ScrollView {
                    if release.notes.isEmpty {
                        Text("暂时没有可显示的更新日志，可打开 GitHub 发布页查看详情。")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ReleaseNotes(text: release.notes)
                    }
                }
                .frame(height: 210)
            }
            .studioPanel(padding: 14)
            Text("更新时会自动保存作品并重新启动漫格。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(ready ? "取消本次更新" : "取消", action: cancel).keyboardShortcut(.cancelAction)
                Button(ready ? "重新启动并更新" : "更新", action: confirm)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 478)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct ReleaseNotes: View {
    let text: String

    var body: some View {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        LazyVStack(alignment: .leading, spacing: 7) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                if line.hasPrefix("#") && line.drop(while: { $0 == "#" }).first == " " {
                    Text(String(line.drop(while: { $0 == "#" || $0 == " " })))
                        .font(.headline).padding(.top, index == 0 ? 0 : 6).accessibilityAddTraits(.isHeader)
                } else {
                    let bullet = line.hasPrefix("- ") || line.hasPrefix("* ")
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if bullet { Text("•").foregroundStyle(.secondary) }
                        Text(inline(bullet ? String(line.dropFirst(2)) : line))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    // Keep the release page as the sole external action in the dialog.
    private func inline(_ text: String) -> AttributedString {
        var value = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnly)))
            ?? AttributedString(text)
        value[AttributeScopes.FoundationAttributes.LinkAttribute.self] = nil
        return value
    }
}

struct UpdateNotice: View {
    @ObservedObject var updates: SoftwareUpdates
    let canShowNotice: Bool
    let onOpenUpdates: () -> Void
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            if let release = updates.notice, canShowNotice {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                    Text("漫格 \(release.version) " + (updates.progress == .ready ? "已下载" : "已发布")).fontWeight(.medium)
                    Button("查看更新", action: onOpenUpdates)
                    Button { updates.dismissNotice() } label: {
                        Image(systemName: "xmark").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help("稍后再说").accessibilityLabel("关闭更新提醒")
                }
                .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.13), radius: 7, y: 2).padding(14)
            }
        }
        .task(id: phase == .active && updates.automatic) {
            if phase == .active && updates.automatic { await updates.monitor() }
        }
    }
}
