import Foundation

extension Checks {
    static func editingFormat(_ root: URL) throws {
        let lib = try Library(root: root.appendingPathComponent("format3"))
        let canvas = Artwork().rect
        let legacy = Balloon()
        var art = Artwork()
        art.layers = [Element(.bubble(legacy), at: canvas.center)]
        let old = Publication(art)
        let two = Publication(pages: [PublicationPage(art), PublicationPage(art)])
        try check(old.wireFormat == 1 && two.wireFormat == 2)
        try check(try Publication.decode(old.encoded()).cover == art && Publication.decode(two.encoded()) == two)
        var b = Balloon.make(style: "oval", canvas: canvas)
        b.setText("我说过，\n不要回头👨‍👩‍👧‍👦！")
        let keyword = (b.text as NSString).range(of: "不要回头")
        b.styleText(keyword, lobe: 0) {
            $0.bold = true; $0.color = "#ffbd2436"; $0.size = 28
        }
        let red = b
        b.styleText(NSRange(location: keyword.location + 1, length: 2), lobe: 0) { $0.bold = nil }
        try check(b.runs.count == 3 && b.runs[1].bold == nil && b.runs[1].size == 28)
        b.styleText(keyword, lobe: 0) { $0.bold = true }
        try check(b == red)
        b.changeStyle("twin", canvas: canvas)
        try check(b.runs.first?.lobe == 1 && b.runs.first?.startUTF16 == 0)
        b.changeStyle("oval", canvas: canvas)
        try check(b.text == red.text && b.runs == red.runs)
        b.replaceText(NSRange(location: keyword.location, length: 0), with: "🥲", lobe: 0)
        try check(b.runs[0].startUTF16 == keyword.location + 2)
        b.replaceText(NSRange(location: b.runs[0].startUTF16 + 2, length: 0), with: "啊", lobe: 0)
        try check(b.runs.count == 1 && b.runs[0].lengthUTF16 == 5)
        b.setText(red.text)
        try check(b.validEditingData)
        b = red
        b.layoutOptions?.direction = .verticalRL
        b.setTails(3)
        b.setTailShape("bezier")
        b.tailCurves?[1] = TailCurve().mirrored
        var second = Element(.bubble(b), at: canvas.center, z: 1)
        second.editorLocked = true
        art.layers.append(second)
        art.groups = [LayerGroup(members: art.layers.map(\.id), locked: true)]
        let single = Publication(art)
        let multi = Publication(pages: [single.pages[0], old.pages[0]])
        try check(single.wireFormat == 3 && multi.wireFormat == 3)
        for (i, book) in [single, multi].enumerated() {
            let data = try book.encoded()
            try check(try Publication.decode(data) == book)
            let file = root.appendingPathComponent("v3-\(i + 1).sbe")
            try Portable(name: "新版测试", publication: book).write(file, from: lib.assets)
            try check(try Portable.read(file, into: lib.assets).publication == book)
        }
        let p = Project(name: "v3")
        let v1 = try lib.save(p, publication: old, thumbnail: Data(), kind: "auto")
        let v3 = try lib.save(p, publication: single, thumbnail: Data(), kind: "auto", previousAuto: v1)
        try check(v1 != v3 && (try lib.load(p.id, version: v1).cover == old.cover))
        try check(try lib.load(p.id) == single && lib.history(p.id).first?.pageCount == 1)
        let duplicate = try lib.duplicate(lib.list()[0])
        try check(try lib.load(duplicate.id) == single)
        func rejects(_ modify: (inout Artwork) -> Void) throws {
            var copy = art
            modify(&copy)
            try check((try? Publication(copy).encoded()) == nil, "非法的新版字段不得写出")
            let object: [String: Any] = [
                "format": 3,
                "pages": [try JSONSerialization.jsonObject(with: JSONEncoder().encode(PublicationPage(copy)))],
            ]
            let data = try JSONSerialization.data(withJSONObject: object)
            try check((try? Publication.decode(data)) == nil, "非法的新版字段不得读取")
        }
        try rejects { $0.layerGroups?[0].members.append(second.id) }
        try rejects { $0.layerGroups?[0].members = [second.id, UUID()] }
        try rejects { $0.layers[1].bubble.tailCurves?[0].s1 = 0.94 }
        try rejects { $0.layers[1].bubble.tailCurves?.append(.init()) }
        try rejects { $0.layers[1].bubble.layoutOptions?.version = 2 }
        try rejects { $0.layers[1].bubble.textRuns?[0].lengthUTF16 = Int.max }
        try rejects { $0.layers[1].bubble.textRuns?[0].lengthUTF16 = 6 }
        try rejects { $0.layers[1].bubble.textRuns?[0].color = "#xx112233" }
        try rejects { $0.layers[1].bubble.runs.append(b.runs[0]) }
        try check((try? Publication.decode(Data("{\"format\":99}".utf8))) == nil)
        try check((try? Publication.decode(Data(count: Portable.maxManifest + 1))) == nil)
        try check(try lib.load(p.id) == single)
        print(
            "✓ IO-1 v1/v2/v3, upgrade history, independent archives, grapheme ranges, overlapping styles and rejection")
    }
}
