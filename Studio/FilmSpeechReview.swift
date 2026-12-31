import SwiftUI

struct FilmSpeechReview: View {
    let batch: FilmSpeechBatch
    let confirm: (Bool) -> Void
    @State var replaceExisting: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let reused = batch.items.count - batch.outgoing.count
        VStack(alignment: .leading, spacing: 15) {
            Text(batch.requests == 0 ? "复用已有配音" : "确认生成语音").font(.title2.bold())
            HStack {
                Text("共 \(batch.items.count) 句")
                if reused > 0 { Text("·  复用 \(reused) 句") }
                Spacer()
                Text("发送 \(batch.characters) 字符  ·  \(batch.requests) 次请求")
            }.foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(batch.items) { item in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(item.location).fontWeight(.medium)
                                SpeechAvatar(id: item.job.voice.id, size: 15)
                                Text(item.job.voice.name).lineLimit(1)
                                Spacer()
                                switch item.source {
                                case .send: Text("\(item.job.chunks.count) 次请求").foregroundStyle(.secondary)
                                case .cached: Text("本地复用").foregroundStyle(.green)
                                case .duplicate: Text("同批复用").foregroundStyle(.green)
                                }
                            }
                            Text(item.job.reading).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Text(item.job.roleName + " · " + item.job.voice.model)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.padding(.vertical, 12)
                        Divider()
                    }
                }.padding(.horizontal, 13)
            }.frame(height: 258).speechBorder()
            if batch.replacing > 0 {
                Toggle("直接应用到已有配音的 \(batch.replacing) 句，原录音留作候选", isOn: $replaceExisting)
            }
            if batch.unsupportedTags {
                Label("部分模型可能会读出方括号里的文字。若用于控制语气，请改选 Eleven v4 或 v3。", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text(
                batch.requests == 0
                    ? "只使用项目中已有的录音，不向 ElevenLabs 发送请求。" : "仅向 ElevenLabs 发送上面待生成的朗读稿和音色设置。合成可能计费。若上次请求结果未知，请先核对账号历史。"
            )
            .fixedSize(horizontal: false, vertical: true).font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    dismiss()
                    confirm(replaceExisting)
                } label: {
                    Text(batch.requests == 0 ? "确认复用" : (replaceExisting || batch.replacing == 0 ? "确认生成并应用" : "确认生成"))
                }.buttonStyle(SpeechPrimary())
            }
        }.frame(width: 562).padding(24)
    }
}
