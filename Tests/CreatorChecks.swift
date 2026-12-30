import Foundation

extension Checks {
    @MainActor static func creatorExports(_ book: Publication, _ bank: ResourceSet, _ root: URL) async throws {
        let fm = FileManager.default
        let dy = CreatorPlatform.douyin, ks = CreatorPlatform.kuaishou
        try check(ks.issue(count: 32, format: .jpeg, includesMovies: false) != nil)
        try check(dy.issue(count: 35, format: .png, includesMovies: false) == nil)
        try check(dy.issue(count: 36, format: .png, includesMovies: false) != nil)
        try check(dy.issue(count: 1, format: .movie, includesMovies: false) != nil)
        try check(ks.issue(count: 2, format: .png, includesMovies: true) != nil)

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

        let job = CreatorExport(platforms: [ks, dy], count: 3, format: .png, root: root)
        defer { job.remove() }
        try await job.prepare(current: renderer, batch: book, style: style, quality: 1) { _ in }
        try check(job.urls.map(\.host) == ["creator.douyin.com", "cp.kuaishou.com"])
        for (i, page) in book.pages.enumerated() {
            let rendered = try Data(contentsOf: job.folder.appendingPathComponent("\(i+1).png"))
            try check(try rendered == style.imageData(Renderer(doc: page.artwork, sources: bank),
                                                       format: .png, quality: 1))
        }

        // A native request cannot be replayed. Crossing the message boundary must
        // preserve the exact bytes, including a short final chunk.
        let simulated = Data(repeating: 0xff, count: CreatorHost.chunkSize + 11)
        try simulated.write(to: job.folder.appendingPathComponent("1.png"))
        let target = "douyin/" + job.folder.lastPathComponent
        let input = root.appendingPathComponent("native.in"), output = root.appendingPathComponent("native.out")
        var frames = Data()
        for command in [target, "next", "next", "next", "next", "send", "done"] {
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
        try check(try reply()["count"] as? Int == 3)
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
        try check(try reply()["send"] as? Bool == true && replies.isEmpty)
        _ = try CreatorHost.claim("kuaishou/" + job.folder.lastPathComponent, root: root)
        try Data("测试错误".utf8).write(to: job.channel(ks).appendingPathComponent("result"))
        var completed = Set<CreatorPlatform>()
        do {
            try await job.waitForResults(phase: { _ in }, confirmed: { completed.insert($0) })
            throw StudioError("Should report partial failure")
        } catch {
            try check(error.localizedDescription.contains("快手：测试错误") && completed == [dy])
        }
        job.remove()
        try check(!fm.fileExists(atPath: job.folder.path))
        print("✓ Single and multi-platform rendering, limits, channel isolation, transfer order, partial success and cleanup")
    }
}
