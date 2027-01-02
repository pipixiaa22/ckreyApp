import AppKit
import SwiftUI

struct PageStrip: View {
    let studio: Studio
    @State private var fileHover = false
    @Environment(\.studioReduceMotion) private var reduced
    private struct Position: Equatable {
        let id: UUID, index: Int
    }
    var body: some View {
        let position = Position(id: studio.currentPage.id, index: studio.pageIndex)
        HStack(spacing: 12) {
            VStack(spacing: 9) {
                Text("第 \(studio.pageIndex+1) / \(studio.pageCount) 页")
                    .font(.callout.monospacedDigit().weight(.medium))
                    .contentTransition(.numericText(value: Double(position.index)))
                    .studioAnimation(StudioMotion.change, value: position.index)
                HStack(spacing: 12) {
                    Button {
                        studio.goToPage(studio.pageIndex - 1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }.disabled(studio.pageIndex == 0).help(studio.shortcuts.help(.previous))
                    Button {
                        studio.goToPage(studio.pageIndex + 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }.disabled(studio.pageIndex + 1 == studio.pageCount).help(studio.shortcuts.help(.next))
                }.studioButtons(.borderless)
            }.frame(minWidth: 75)
            Divider().padding(.vertical, 14)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    let pages = studio.publication.pages
                    ReorderStack(
                        ids: pages.map(\.id), axis: .horizontal, length: 92, spacing: 10, scroll: proxy,
                        move: studio.movePage
                    ) { index in
                        tile(pages[index], index)
                    }.padding(.horizontal, 3)
                }
                .scrollIndicators(.hidden)
                .onChange(of: position, initial: true) { old, new in
                    withAnimation(reduced || old == new ? nil : StudioMotion.slide) {
                        proxy.scrollTo(new.id, anchor: .center)
                    }
                }
            }
            Button {
                studio.pick(.appendPages)
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: "plus").font(.title3)
                    Text("加页").font(.caption)
                }
                .frame(width: 54, height: 62)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
                .overlay(
                    RoundedRectangle(cornerRadius: 9).strokeBorder(
                        .secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                )
                .contentShape(Rectangle())
            }.buttonStyle(PressStyle()).disabled(studio.isGuidePractice).help(studio.shortcuts.help(.append, "一次添加多张图片"))
        }
        .padding(.horizontal, 14)
        .frame(height: 100)
        .background(.bar)
        .overlay {
            if fileHover {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2).padding(4)
                    .allowsHitTesting(false)
            }
        }
        .studioAnimation(value: fileHover)
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            studio.load(urls, into: .appendPages)
            return true
        } isTargeted: {
            fileHover = $0
        }
    }

    func tile(_ page: PublicationPage, _ index: Int) -> some View {
        let active = studio.currentPage.id == page.id
        return Button {
            studio.goToPage(index)
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(
                        active ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                    PageThumbnail(page: page, studio: studio).padding(4)
                    Text(String(index + 1))
                        .font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(.white).padding(.horizontal, 5).frame(minWidth: 17, minHeight: 17)
                        .background(
                            active ? Color.accentColor : Color.black.opacity(0.64),
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(4)
                }.frame(width: 92, height: 66)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8).strokeBorder(
                            active ? Color.accentColor : Color.primary.opacity(0.12),
                            lineWidth: active ? 2 : 1))
                Text(page.title).font(.caption).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                    .frame(width: 92)
            }.contentShape(Rectangle())
        }.buttonStyle(PressStyle(scale: 0.95))
        .studioAnimation(value: active)
        .help(
            "\(page.title) · \(Int(page.artwork.rect.width)) × \(Int(page.artwork.rect.height)) 像素\n拖动调整顺序，右键管理页面"
        )
        .accessibilityLabel("第 \(index+1) 页，\(page.title)")
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .contextMenu {
            Button("重命名页面…") {
                if let name = studio.prompt("重命名页面", initial: page.title) { studio.renamePage(page.id, to: name) }
            }
            Button("复制页面") { studio.duplicatePage(page.id) }
            Button("前移一页") { studio.movePage(page.id, to: index - 1) }.disabled(index == 0)
            Button("后移一页") { studio.movePage(page.id, to: index + 1) }.disabled(index + 1 == studio.pageCount)
            Divider()
            Button("导出此页工程…") { studio.exportSinglePage(page.id) }.disabled(studio.isGuidePractice)
            Divider()
            Button("移除页面…", role: .destructive) {
                if studio.confirm("移除第 \(index+1) 页“\(page.title)”？", "只从当前项目移除这一页，原始图片不会被删除。", action: "移除") {
                    studio.removePage(page.id)
                }
                }.disabled(studio.isGuidePractice || studio.pageCount == 1)
        }
    }
}

struct PageThumbnail: View {
    let page: PublicationPage
    let studio: Studio
    @ObservedObject private var fonts = FontCatalog.shared
    @State private var image: CGImage?
    @State private var onScreen = false
    private struct Request: Equatable {
        var page: PublicationPage
        var root: URL
        var active: Bool
        var catalog: Int
    }
    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().clipShape(
                    RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .studioAnimation(value: image == nil)
        .onScrollVisibilityChange(threshold: 0.01) { visible in onScreen = visible }
        .task(
            id: Request(
                page: page, root: studio.library.root, active: onScreen,
                catalog: page.artwork.layers.contains { $0.kind == .bubble } ? fonts.version : 0)
        ) {
            guard onScreen else { image = nil; return }
            try? await Task.sleep(for: .milliseconds(image == nil ? 65 : 180))
            guard !Task.isCancelled else { return }
            let owner = studio.project?.id
            let number = (studio.publication.pages.firstIndex { $0.id == page.id } ?? 0) + 1
            do {
                let sources = try await studio.provider.resources(for: page, number: number, purpose: .thumbnail)
                try Task.checkCancellation()
                let renderer = Renderer(doc: page.artwork, sources: sources, previewEdge: 256)
                let result = try await Task.detached(priority: .utility) {
                    try autoreleasepool { try renderer.image(maxEdge: 184) }
                }.value
                guard !Task.isCancelled, studio.project?.id == owner,
                    studio.publication.pages.contains(page)
                else { return }
                image = result
            } catch { if !Task.isCancelled { image = nil } }
        }
    }
}
