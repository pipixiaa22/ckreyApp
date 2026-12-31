import AppKit
import SwiftUI

struct UpdateSettings: View {
    @ObservedObject var updates: SoftwareUpdates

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
                }.disabled(updates.status == .checking)
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle("自动检查更新", isOn: Binding(get: { updates.automatic }, set: { updates.setAutomatic($0) }))
                    .toggleStyle(.switch).font(.headline)
                Text("开关立即生效。检查成功后 24 小时内不再自动检查，失败后至少等 1 小时再试。仅在前台查询 GitHub 正式版，不上传作品或自动安装。")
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
                if !release.notes.isEmpty {
                    ScrollView {
                        Text(verbatim: release.notes).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled).font(.callout)
                    }.frame(maxHeight: 92)
                }
                HStack(spacing: 12) {
                    if let url = release.download, let bytes = release.size {
                        Link("下载 DMG（\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))）",
                             destination: url).buttonStyle(.borderedProminent)
                    }
                    Link("查看发布说明 ↗", destination: release.page)
                }
                Text("下载后退出漫格，打开 DMG，将新版拖入「应用程序」。")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
                    Text("漫格 \(release.version) 已发布").fontWeight(.medium)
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
