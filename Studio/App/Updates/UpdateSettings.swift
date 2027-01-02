import AppKit
import SwiftUI

struct UpdateSettings: View {
    @ObservedObject var updates: SoftwareUpdates
    let onRestart: () -> Void
    @State private var restartWhenReady = false

    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text("漫格").font(.title3.bold())
                    Text("版本 \(updates.installed)（构建 \(build)）").foregroundStyle(.secondary)
                }
                Spacer()
                Button(updates.status == .checking ? "正在检查…" : "检查更新") {
                    updates.check(manual: true)
                }.disabled(updates.status == .checking || updates.progress.active)
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle("自动检查更新", isOn: Binding(get: { updates.automatic }, set: { updates.setAutomatic($0) }))
                    .toggleStyle(.switch).font(.headline)
                Toggle("自动下载，退出时安装", isOn: Binding(
                    get: { updates.installOnQuit }, set: { updates.setInstallOnQuit($0) }
                )).toggleStyle(.switch).font(.headline)
                Text("开关立即生效。自动下载会同时开启每日检查。下载完成后在正常退出时安装，不会中断编辑。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))

            status
            Spacer(minLength: 0)
            HStack {
                if let date = updates.lastSuccess {
                    Text("上次成功检查　" + date.formatted(date: .abbreviated, time: .shortened))
                } else {
                    Text("尚未成功检查更新")
                }
                Spacer()
                Link("GitHub 发布记录 ↗", destination: StudioRelease.releases)
            }.font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { updates.dismissNotice() }
        .onChange(of: updates.progress) { _, state in
            if state == .ready && restartWhenReady { onRestart() }
            if !state.active || state == .ready { restartWhenReady = false }
        }
        .onChange(of: updates.notice) { _, release in
            if release != nil { updates.dismissNotice() }
        }
    }

    @ViewBuilder private var status: some View {
        switch updates.status {
        case .idle:
            Label("随时可以手动检查更新。", systemImage: "info.circle").foregroundStyle(.secondary)
        case .checking:
            HStack { ProgressView().controlSize(.small); Text("正在获取最新正式版…") }
        case .current:
            Label("目前没有可用的更新。", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .noRelease:
            Label("未找到公开的正式版，请前往发布页查看。", systemImage: "info.circle").foregroundStyle(.secondary)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .available(let release):
            VStack(alignment: .leading, spacing: 10) {
                Label("发现漫格 \(release.version)", systemImage: "arrow.down.circle.fill")
                    .font(.headline).foregroundStyle(Color.accentColor)
                if !release.notes.isEmpty && !updates.progress.active {
                    ScrollView {
                        Text(verbatim: release.notes).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled).font(.callout)
                    }.frame(maxHeight: 65)
                }
                transfer(release)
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
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .ready:
            Text(updates.installOnQuit ? "新版已就绪，正常退出时会自动安装。" : "新版已下载并通过校验。")
            HStack {
                Button("重新启动并更新", action: onRestart).buttonStyle(.borderedProminent)
                Button("取消本次更新") { updates.cancelDownload() }
            }
        case .installing:
            Label("正在安装更新…", systemImage: "arrow.triangle.2.circlepath")
        case .idle, .failed:
            if case .failed(let reason) = updates.progress {
                Text(reason).foregroundStyle(.orange).lineLimit(2).help(reason)
            }
            HStack(spacing: 12) {
                Button(updates.progress == .idle ? "下载并更新" : "重试下载") {
                    restartWhenReady = true
                    updates.download(release)
                }.buttonStyle(.borderedProminent)
                if let size = release.size {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).foregroundStyle(.secondary)
                }
                Link("查看发布说明 ↗", destination: release.page)
            }
            Text("完成后自动保存作品、替换当前应用并重新启动。").font(.caption).foregroundStyle(.secondary)
        }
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
