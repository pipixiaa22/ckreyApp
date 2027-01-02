import Foundation

extension Checks {
    private static func creatorPostFields() throws {
        func topics(_ text: String) -> [String] {
            PostTopics.ranges(in: text).map { (text as NSString).substring(with: $0) }
        }
        var draft = CreatorPost.newDraft
        try check(topics(draft.text) == ["#原创剧情", "#二次元漫画"])
        try check(draft.title.isEmpty && draft.scheduledAt == nil)
        let defaults = draft.text
        draft.title = "周末的故事"
        try check(draft.fields(for: .douyin)?.title == draft.title)
        try check(draft.fields(for: .douyin)?.text == defaults)
        try check(draft.fields(for: .kuaishou)?.text == "周末的故事\n" + defaults)
        try check(draft.fields(for: .kuaishou)?.title == "")
        try check(draft.text == defaults)
        draft.text = ""
        try check(draft.fields(for: .kuaishou)?.text == "周末的故事")
        draft.title = ""
        try check(draft.fields(for: .douyin) == nil && draft.fields(for: .kuaishou) == nil)
        try check(CreatorPost.newDraft.text == defaults)

        var edge = CreatorPost(title: "标题", text: String(repeating: "文", count: 497))
        try check(edge.descriptionCount(for: .kuaishou) == 500)
        try check(edge.issue(for: [.douyin, .kuaishou]) == nil)
        edge.text += "字"
        try check(edge.issue(for: [.kuaishou]) != nil && edge.issue(for: [.douyin, .kuaishou]) != nil)
        try check(edge.issue(for: [.douyin]) == nil)
        let pending = "🐱 第 1 话 #原创剧情 #二次元漫画"
        try check(topics(pending) == ["#原创剧情"])
        try check(topics(pending + " ") == ["#原创剧情", "#二次元漫画"])
        try check(topics("# ## #未写完") == [])
        try check(topics("＃分镜　#彩页\n#下期_02\t") == ["＃分镜", "#彩页", "#下期_02"])
        let post = CreatorPost(text: pending + " ")
        for site in CreatorPlatform.allCases { try check(post.fields(for: site)?.text == pending + " ") }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 10))!
        let picker = CreatorSchedule(douyin: true, now: now, calendar: calendar)
        let tomorrow = now.addingTimeInterval(86400)
        try check(picker.time("11:59", on: now) == nil)
        try check(picker.time("12:00", on: now) == now.addingTimeInterval(7200))
        try check(picker.time("10:00", on: picker.latest) == picker.latest)
        try check(picker.time("10:01", on: picker.latest) == nil)
        try check(picker.time("11：51", on: tomorrow) == tomorrow.addingTimeInterval(111 * 60))
        try check(picker.day(tomorrow, keepingTimeOf: now) == tomorrow)
        try check(!picker.selectable(calendar.dateInterval(of: .day, for: picker.latest.addingTimeInterval(86400))!))
        let other = CreatorSchedule(douyin: false, now: now, calendar: calendar)
        try check(other.time("11:51", on: now) != nil)
        try check(other.time("9:03", on: tomorrow) == tomorrow.addingTimeInterval(-57 * 60))
        for bad in ["24:00", "18:60", "1:5", "12:34:56", "-1:20", ""] {
            try check(CreatorSchedule.parse(bad) == nil)
        }
        print("✓ 默认话题、分站标题及字数、分隔空格、跨年选日、时分输入和平台定时范围")
    }

    @MainActor static func creatorExports(_ book: Publication, _ bank: ResourceSet, _ root: URL) async throws {
        try creatorPostFields()
        let fm = FileManager.default
        let dy = CreatorPlatform.douyin, ks = CreatorPlatform.kuaishou
        try check(ks.issue(count: 32, format: .jpeg, includesMovies: false) != nil)
        try check(dy.issue(count: 35, format: .png, includesMovies: false) == nil)
        try check(dy.issue(count: 36, format: .png, includesMovies: false) != nil)
        try check(dy.issue(count: 1, format: .movie, includesMovies: false) != nil)
        try check(ks.issue(count: 2, format: .png, includesMovies: true) != nil)

        let now = Date()
        let time = CreatorPost.minute(now.addingTimeInterval(10800))
        let post = CreatorPost(title: "漫画连载", text: "第一行\n" + CreatorPost.newDraft.text, scheduledAt: time)
        try check(post.issue(for: [dy, ks]) == nil && time % 60 == 0)
        try check(CreatorPost(scheduledAt: CreatorPost.minute(now)).issue(for: [dy], now: now) != nil)
        try check(CreatorPost(scheduledAt: time-7200).issue(for: [dy,ks], now: now) != nil)
        try check(CreatorPost(scheduledAt: time+14*86400).issue(for: [dy], now: now) != nil)
        try check(CreatorPost(scheduledAt: time-7200).issue(for: [ks], now: now) == nil)
        try check(CreatorPost(title: String(repeating: "一", count: 21)).issue(for: [dy]) != nil)
        try check(CreatorPost(title: "  标题 ").fields(for: ks)?.text == "标题")
        try check(CreatorPost(text: "  \n").fields(for: dy) == nil)
        for (limit, sites) in [(500, Set([ks,dy])), (500, [ks]), (1000, [dy])] {
            let full = String(repeating: "文", count: limit)
            try check(CreatorPost(text: full).issue(for: sites) == nil)
            try check(CreatorPost(text: full + "字").issue(for: sites) != nil)
        }
        let renderer = Renderer(doc: book.pages[1].artwork, sources: bank)
        let style = FrameDesign(style: 2, caption: "测试", factor: 0.6)
        let single = CreatorExport(platforms: [ks], count: 1, format: .jpeg, root: root)
        defer { single.remove() }
        try await single.prepare(current: renderer, batch: nil, style: style, quality: 0.67) { _ in }
        try check(single.urls.count == 1 && single.urls.first?.host == "cp.kuaishou.com")
        try check(try Data(contentsOf: single.folder.appendingPathComponent("1.jpg")) ==
            style.imageData(renderer, format: .jpeg, quality: 0.67))
        try check((try? CreatorHost.claim("douyin/" + single.folder.lastPathComponent, root: root)) == nil)
        try check((try? CreatorHost.claim("kuaishou/../x", root: root)) == nil)

        let defaultTicket = try JSONDecoder().decode(CreatorExport.Ticket.self,
            from: Data(contentsOf: single.channel(ks).appendingPathComponent("ready")))
        try check(defaultTicket.hasCover == nil && defaultTicket.post == nil)
        try check(!fm.fileExists(atPath: single.folder.appendingPathComponent("cover.jpg").path))
        let cover = try CreatorCover(single.folder.appendingPathComponent("1.jpg"))
        let coverOnly = CreatorExport(platforms: [ks], count: 1, format: .jpeg, cover: cover, root: root)
        defer { coverOnly.remove() }
        try await coverOnly.prepare(current: renderer, batch: nil, style: style, quality: 0.67) { _ in }
        let (_, coverTicket) = try CreatorHost.claim("kuaishou/" + coverOnly.folder.lastPathComponent, root: root)
        try check(coverTicket.hasCover == true && coverTicket.post == CreatorPost() && coverTicket.count == 1)
        let job = CreatorExport(platforms: [ks, dy], count: 3, format: .png, post: post, cover: cover, root: root)
        defer { job.remove() }
        try await job.prepare(current: renderer, batch: book, style: style, quality: 1) { _ in }
        try check(job.urls.map(\.host) == ["creator.douyin.com", "cp.kuaishou.com"])
        for site in [dy, ks] {
            let data = try Data(contentsOf: job.channel(site).appendingPathComponent("ready"))
            let payload = try JSONDecoder().decode(CreatorExport.Ticket.self, from: data)
            try check(payload.hasCover == true && payload.count == 3)
            try check(payload.post?.text == (site == dy ? post.text : post.title + "\n" + post.text))
            try check(payload.post?.scheduledAt == time)
            try check(payload.post?.title == (site == dy ? post.title : ""))
        }
        try check(job.urls.allSatisfy { $0.fragment == "mange-" + job.folder.lastPathComponent })
        for (i, page) in book.pages.enumerated() {
            let rendered = try Data(contentsOf: job.folder.appendingPathComponent("\(i+1).png"))
            try check(try rendered == style.imageData(Renderer(doc: page.artwork, sources: bank),
                                                       format: .png, quality: 1))
        }

        // Mixed output keeps the channel manifest and image directory paired.
        for originalSite in [dy, ks] {
            var translated = book
            var text = Balloon.make(style: "oval", canvas: translated.pages[0].artwork.rect)
            text.setText("English!")
            translated.pages[0].artwork.layers.append(Element(.bubble(text), at: translated.pages[0].artwork.rect.center))
            var enStyle = style
            enStyle.caption = "Caption"
            let pair = CreatorExport(platforms: [dy, ks], count: 3, format: .png, post: post, root: root)
            defer { pair.remove() }
            try await pair.prepare(current: renderer, batch: translated, style: enStyle, quality: 1,
                                   alternate: .init(site: originalSite, pages: book, style: style)) { _ in }
            try check(!fm.fileExists(atPath: pair.folder.appendingPathComponent("1.png").path))
            for site in [dy, ks] {
                let (channel, ticket) = try CreatorHost.claim(site.rawValue + "/" + pair.folder.lastPathComponent, root: root)
                try check(ticket.post == post.fields(for: site) && ticket.separateImages == true)
                let original = site == originalSite
                for (i, page) in (original ? book : translated).pages.enumerated() {
                    let bytes = try Data(contentsOf: ticket.image(i+1, in: channel))
                    let expected = try (original ? style : enStyle).imageData(
                        Renderer(doc: page.artwork, sources: bank), format: .png, quality: 1)
                    try check(bytes == expected, "按平台语言交接图片与题注")
                }
            }
        }
        print("✓ 抖音、快手双向中英混合导出，图片、题注、原页序、独立交接及文案不变")

        // A native request cannot be replayed. Crossing the message boundary must
        // preserve the exact bytes, including a short final chunk.
        let simulated = Data(repeating: 0xff, count: CreatorHost.chunkSize + 11)
        try simulated.write(to: job.folder.appendingPathComponent("1.png"))
        let target = "douyin/" + job.folder.lastPathComponent
        let input = root.appendingPathComponent("native.in"), output = root.appendingPathComponent("native.out")
        var frames = Data()
        let chunks = (cover.jpeg.count + CreatorHost.chunkSize - 1) / CreatorHost.chunkSize
        let commands = [target, "next", "next", "next", "next", "send", "post"]
        for command in commands + Array(repeating: "cover", count: chunks) + ["filled"] {
            let body = try JSONEncoder().encode(command)
            var length = UInt32(body.count)
            frames.append(withUnsafeBytes(of: &length) { Data($0) })
            frames.append(body)
        }
        try frames.write(to: input)
        try Data().write(to: output)
        let pipeIn = try FileHandle(forReadingFrom: input), pipeOut = try FileHandle(forWritingTo: output)
        try CreatorHost.serve(input: pipeIn, output: pipeOut, root: root)
        try pipeIn.close()
        try pipeOut.close()
        try check((try? CreatorHost.claim(target, root: root)) == nil)
        var replies = try Data(contentsOf: output)
        func reply() throws -> [String: Any] {
            guard replies.count >= 4 else { throw StudioError("Missing message") }
            let size = Int(replies.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            replies.removeFirst(4)
            try check(size <= 1_048_576 && size <= replies.count)
            defer { replies.removeFirst(size) }
            return try JSONSerialization.jsonObject(with: replies.prefix(size)) as? [String: Any] ?? [:]
        }
        let header = try reply()
        try check(header["count"] as? Int == 3 && header["hasPost"] as? Bool == true && header["post"] == nil)
        for i in 1...3 {
            var image = Data()
            while true {
                let part = try reply()
                guard let bytes = Data(base64Encoded: part["bytes"] as? String ?? "") else {
                    throw StudioError("Missing image bytes")
                }
                image.append(bytes)
                if part["last"] as? Bool == true { break }
            }
            try check(try image == Data(contentsOf: job.folder.appendingPathComponent("\(i).png")))
        }
        try check(try reply()["send"] as? Bool == true)
        let envelope = try reply()
        try check(envelope["hasCover"] as? Bool == true)
        var received = Data()
        for index in 0..<chunks {
            let part = try reply()
            try check(part["last"] as? Bool == (index == chunks - 1))
            received.append(Data(base64Encoded: part["bytes"] as? String ?? "") ?? Data())
        }
        try check(received == cover.jpeg)
        let fields = envelope["post"] as? [String: Any]
        try check(fields?["text"] as? String == post.text && fields?["scheduledAt"] as? Int64 == time && replies.isEmpty)
        _ = try CreatorHost.claim("kuaishou/" + job.folder.lastPathComponent, root: root)
        try Data("测试错误".utf8).write(to: job.channel(ks).appendingPathComponent("result"))
        var completed = Set<CreatorPlatform>()
        do {
            try await job.waitForResults(phase: { _ in }, confirmed: { completed.insert($0) })
            throw StudioError("Should report partial failure")
        } catch {
            try check(error.localizedDescription.contains("快手：测试错误") && completed == [dy])
        }
        try Data("manual/时间需手动填写".utf8).write(to: job.channel(ks).appendingPathComponent("result"))
        completed = []
        do {
            try await job.waitForResults(phase: { _ in }, confirmed: { completed.insert($0) })
            throw StudioError("应提示手动补填")
        } catch {
            try check(completed == [dy,ks] && error.localizedDescription.contains("时间需手动填写"))
        }
        job.remove()
        try check(!fm.fileExists(atPath: job.folder.path))
        print("✓ Single and multi-platform rendering, limits, channel isolation, transfer order, partial success and cleanup")
    }
}
