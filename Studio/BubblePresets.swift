import SwiftUI

struct BubblePresets: View {
    @ObservedObject var studio: Studio
    var body: some View {
        SectionBox("常用样式") {
            let shelf = studio.bubbleShelf
            if !shelf.slots.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                    ForEach(shelf.slots) { slot in
                        Button {
                            studio.applyBalloonStyle(BalloonStyle(slot.look))
                        } label: {
                            HStack(spacing: 5) {
                                Circle().fill(Color(nsColor: NSColor(argb: slot.look.fill)))
                                    .strokeBorder(Color(nsColor: NSColor(argb: slot.look.border)), lineWidth: 1.5)
                                    .frame(width: 14, height: 14)
                                Text(slot.name).lineLimit(1)
                                Spacer(minLength: 0)
                                if shelf.defaultID == slot.id { Image(systemName: "star.fill").foregroundStyle(.orange) }
                            }.font(.callout).padding(7).background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(PressStyle()).help(slot.name + " · 点击应用，右键管理")
                        .contextMenu {
                            Button("设为新建默认") { studio.bubbleShelf.defaultID = slot.id }
                            Button("用当前样式更新") {
                                if let b = studio.current?.bubble { studio.bubbleShelf.save(b, name: slot.name, replacing: slot.id) }
                            }.disabled(!studio.canCopyStyle)
                            Button("重命名…") {
                                if let name = studio.prompt("样式名称", initial: slot.name),
                                   let i = studio.bubbleShelf.slots.firstIndex(where: { $0.id == slot.id }) {
                                    studio.bubbleShelf.slots[i].name = name
                                }
                            }
                            Button("删除样式", role: .destructive) { studio.bubbleShelf.remove(slot.id) }
                        }
                    }
                }
            }
            HStack {
                Button("保存当前样式…") {
                    guard let b = studio.current?.bubble, let name = studio.prompt("样式名称", initial: b.label) else { return }
                    studio.bubbleShelf.save(b, name: name)
                }.disabled(!studio.canCopyStyle || shelf.slots.count >= 6)
                Button("恢复默认") { studio.bubbleShelf.setCreation(BubbleCreation()) }.disabled(!shelf.hasDefault)
            }.controlSize(.small)
            if !shelf.slots.isEmpty { Text("点击应用，右键管理。星标用于新建气泡。").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct BubblePalette: View {
    let apply: (String, String, String) -> Void
    var body: some View {
        HStack(spacing: 5) {
            ForEach(Balloon.colors.indices, id: \.self) { i in
                let palette = Balloon.colors[i]
                Button { apply(palette.1, palette.2, palette.3) } label: {
                    Text(palette.0).font(.caption).foregroundStyle(Color(nsColor: NSColor(argb: palette.3)))
                        .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity).frame(height: 24)
                        .background(i == 2 ? .gray : Color(nsColor: NSColor(argb: palette.1)), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15)))
                }.buttonStyle(PressStyle(hover: .tile(6)))
            }
        }
    }
}
