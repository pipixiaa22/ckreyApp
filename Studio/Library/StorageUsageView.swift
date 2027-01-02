import SwiftUI

private func sizeText(_ value: Int64) -> String {
    value == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}

struct StorageUsageView: View {
    let studio: Studio
    let library: Library
    @Bindable var storage: SmartStorage
    @State private var report: StorageReport?
    @State private var revision = 0
    @State private var refreshing = false
    @State private var failure = ""
    @State private var details = false
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            usage
            optimization
        }
        .onChange(of: storage.revision) { _, _ in revision &+= 1 }
        .alert("优化项目素材？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("开始优化") { storage.start(studio, scope: scope) }
        } message: {
            Text("本次会立即处理\(storage.target == nil ? "当前库" : "所选项目")，跳过正在编辑、保持活跃或受其他项目保护的素材。原图像素和历史版本保留。压缩后的项目库需使用漫格 1.5.7 或更新版本，旧版请使用导出的 .sbe 工程。")
        }
    }

    private var scope: StorageRules.Scope {
        storage.target.map { .project($0.id) } ?? .all
    }

    private var pinned: Bool {
        storage.target.map { storage.options.pinned.contains($0.id) } ?? false
    }

    private var optimization: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("智能存储", systemImage: "externaldrive.badge.checkmark").font(.headline)
                Spacer()
                if let report, report.saved > 0 {
                    Text("已节省 " + sizeText(report.saved)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let target = storage.target {
                HStack {
                    Text(target.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let item = report?.projects.first(where: { $0.id == target.id }) {
                        Text(sizeText(item.total)).monospacedDigit()
                    }
                    Button("查看全库") { storage.target = nil }.disabled(storage.progress != nil)
                }
                Toggle("保持活跃，跳过优化", isOn: Binding(
                    get: { storage.options.pinned.contains(target.id) },
                    set: { keep in
                        if keep != storage.options.pinned.contains(target.id) { storage.togglePin(target.id) }
                    }))
            }
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("自动优化闲置项目")
                    Spacer()
                    Picker("闲置天数", selection: $storage.options.days) {
                        ForEach([7, 14, 30, 60, 90], id: \.self) { Text("\($0) 天").tag($0) }
                    }.labelsHidden().frame(width: 90)
                    Toggle("自动优化闲置项目", isOn: $storage.options.automatic).labelsHidden().toggleStyle(.switch)
                }
                Toggle("无损压缩历史素材，合并重复预览", isOn: $storage.options.history)
                Toggle("清理闲置至少 30 天的可重建视频转码缓存", isOn: $storage.options.caches)
            }.disabled(storage.progress != nil)
            Text("选项立即生效。按上次打开或修改时间判断闲置。自动优化仅在项目库运行，手动优化不受图片闲置天数限制。压缩后请用 1.5.7 或更新版打开库。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(spacing: 10) {
                if let progress = storage.progress {
                    ProgressView(value: progress).frame(maxWidth: .infinity)
                    Text(progress.formatted(.percent)).monospacedDigit()
                    Button("停止") { storage.cancel() }
                } else {
                    Spacer()
                    Button("预估空间") { storage.start(studio, scope: scope, previewOnly: true) }
                        .disabled(pinned)
                    Button(storage.target == nil ? "立即优化全库…" : "优化此项目…") { confirm = true }
                        .studioButtons(.borderedProminent)
                        .disabled(pinned)
                }
            }
            if !storage.message.isEmpty {
                Text(storage.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }.studioPanel(padding: 15)
    }

    private var usage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("总占用", systemImage: "internaldrive").font(.headline)
                if let report {
                    Text(sizeText(report.total)).font(.title2.bold()).monospacedDigit()
                }
                Spacer()
                if refreshing { ProgressView().controlSize(.small) }
                Button { revision += 1 } label: { Label("刷新", systemImage: "arrow.clockwise").labelStyle(.iconOnly) }
                    .buttonStyle(.borderless).disabled(refreshing).help("重新统计磁盘上的文件")
                Button("查看明细…") { details = true }.disabled(report == nil)
            }
            if let report {
                UsageChart(report: report)
                if report.incomplete {
                    Label("部分文件缺失或无法读取，统计可能不完整。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.caption)
                }
            } else if failure.isEmpty {
                Text("正在统计当前项目库…").foregroundStyle(.secondary)
            }
            if !failure.isEmpty { Text(failure).font(.callout).foregroundStyle(.red) }
        }
        .studioPanel(padding: 15)
        .sheet(isPresented: $details) {
            if let report { StorageDetails(report: report) }
        }
        .task(id: revision) {
            failure = ""
            refreshing = true
            let library = library
            var support = URL.applicationSupportDirectory, cache = URL.cachesDirectory
            #if DEBUG
            if DebugTour.active { support = library.root; cache = library.root.appendingPathComponent("TestCache") }
            #endif
            let task = Task.detached(priority: .utility) { [support, cache] in
                try StorageReport.measure(library, support: support, caches: cache)
            }
            do {
                let value = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
                if !Task.isCancelled { report = value }
            } catch {
                if !Task.isCancelled { failure = "无法统计存储用量。\(error.localizedDescription)" }
            }
            if !Task.isCancelled { refreshing = false }
        }
    }
}

private struct UsageChart: View {
    let report: StorageReport
    var body: some View {
        let values = [report.documents, report.app, report.other]
        let labels = ["文稿 · \(report.projects.count) 个项目", "漫格应用", "其他数据"]
        let colors: [Color] = [.blue, .purple, .teal]
        VStack(alignment: .leading, spacing: 11) {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(values.indices, id: \.self) { i in
                        colors[i].frame(width: geo.size.width * CGFloat(values[i]) / CGFloat(max(1, report.total)))
                    }
                }
            }
            .frame(height: 12).background(.quaternary).clipShape(Capsule()).accessibilityHidden(true)
            HStack(alignment: .top, spacing: 8) {
                ForEach(values.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(colors[i]).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(labels[i]).font(.caption).foregroundStyle(.secondary)
                            Text(sizeText(values[i])).font(.body.weight(.medium)).monospacedDigit()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct StorageDetails: View {
    let report: StorageReport
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var expanded: String?
    private var matches: [StorageProject] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? report.projects : report.projects.filter {
            $0.name.localizedStandardContains(query) || $0.folder?.localizedStandardContains(query) == true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("存储明细").font(.title2.bold())
                Spacer()
                Text("总占用").foregroundStyle(.secondary)
                Text(sizeText(report.total)).font(.title2.bold()).monospacedDigit()
            }
            UsageChart(report: report)
            Divider()
            HStack {
                Text("项目用量").font(.headline)
                Text("按大小排列 · 占文稿比例").font(.caption).foregroundStyle(.secondary)
                Spacer()
                TextField("搜索项目或文件夹", text: $search).textFieldStyle(.roundedBorder).frame(width: 205)
            }
            let rows = matches
            if rows.isEmpty {
                ContentUnavailableView(report.projects.isEmpty ? "当前项目库为空" : "没有匹配的项目", systemImage: "folder")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { item in
                            row(item)
                            Divider()
                        }
                    }.padding(.trailing, 10)
                }
            }
            Divider()
            Text("其他数据　数据库及日志 \(sizeText(report.databaseOther))　未归属素材 \(sizeText(report.unassigned))　扩展与缓存 \(sizeText(report.extras))")
                .font(.callout)
            Text("按文件大小统计当前应用和当前库已保存的文稿，含历史版本、转码与英文草稿。共享素材按引用项目均分。未计入其他项目库、另存的成品和系统语言包。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if report.incomplete { Text("有文件缺失或无法读取").foregroundStyle(.orange) }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 600, height: 540)
    }

    private func row(_ item: StorageProject) -> some View {
        let open = expanded == item.id
        let share = Double(item.total) / Double(max(1, report.documents))
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                expanded = open ? nil : item.id
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption).frame(width: 10)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text("\(item.folder ?? "未分类") · \(item.versions) 个版本").lineLimit(1)
                            .font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Capsule().fill(Color.blue.opacity(0.12))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.blue).frame(width: max(2, 110 * share))
                        }
                        .frame(width: 110, height: 7).accessibilityHidden(true)
                    Text(share.formatted(.percent.precision(.fractionLength(1))))
                        .foregroundStyle(.secondary).font(.caption).frame(width: 54, alignment: .trailing)
                    Text(sizeText(item.total)).monospacedDigit().frame(width: 90, alignment: .trailing)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(item.name + " · 点击查看用量构成")
            if open {
                if item.saved > 0 {
                    Text("已优化 \(item.compactImages) 张图片 · 合计节省 \(sizeText(item.saved))")
                        .font(.callout).foregroundStyle(.secondary).padding(.leading, 19)
                }
                HStack(spacing: 20) {
                    value("独占素材", item.owned)
                    value("共享分摊", item.shared)
                    value("文稿和缩略图", item.records)
                    value("英文草稿", item.translation)
                }.padding(.leading, 19)
                if item.missing > 0 { Text("有 \(item.missing) 份素材缺失或无法读取").foregroundStyle(.orange) }
            }
        }.padding(.vertical, 10)
    }

    private func value(_ name: String, _ bytes: Int64) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(sizeText(bytes)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
