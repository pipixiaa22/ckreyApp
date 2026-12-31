import Foundation

/// Export the displayed text from the frozen plan, never the pronunciation
/// or a second reconstruction of the gaps, fades and continuous takes.
struct FilmSubtitles: Sendable {
    let replace: Bool

    static func url(beside movie: URL) -> URL {
        movie.deletingPathExtension().appendingPathExtension("srt")
    }

    private static func timestamp(_ ms: Int) -> String {
        String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60,
               ms / 1000 % 60, ms % 1000)
    }

    static func data(_ plan: FilmPlan) throws -> Data {
        let unit = FilmClock.rate / 1000
        var bytes = Data()
        var previous = 0, number = 0
        for shot in plan.shots {
            for line in shot.lines {
                try Task.checkCancellation()
                let text = line.cue.text.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
                guard !text.isEmpty else { continue }
                let start = max(previous, (line.start + unit / 2) / unit)
                let end = max(start + 1, (line.end + unit / 2) / unit)
                guard abs(start * unit - line.start) <= unit, abs(end * unit - line.end) <= unit else {
                    throw StudioError("相邻对白短于字幕时间精度，请调整时长。")
                }
                number += 1
                bytes.append(contentsOf: "\(number)\n\(timestamp(start)) --> \(timestamp(end))\n\(text)\n\n".utf8)
                previous = end
            }
        }
        guard number > 0 else { throw StudioError("当前成片没有可导出的字幕。") }
        return bytes
    }

    /// Stage both outputs in the target directory. Keep the prior subtitle
    /// until the MP4 rename succeeds, even if the user cancels at the end.
    func publish(_ data: Data, beside movie: URL, commitMovie: () throws -> Void) throws {
        let fm = FileManager.default
        let url = Self.url(beside: movie)
        guard url.standardizedFileURL != movie.standardizedFileURL else { throw StudioError("成片与字幕文件名冲突。") }
        let staging = movie.deletingLastPathComponent().appendingPathComponent(".manga-srt-\(UUID())")
        let backup = staging.appendingPathExtension("backup")
        try Task.checkCancellation()
        defer { try? fm.removeItem(at: staging) }
        try data.write(to: staging, options: .withoutOverwriting)
        let existing = fm.fileExists(atPath: url.path)
        if existing {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard replace, info.isRegularFile == true, info.isSymbolicLink != true else {
                throw StudioError("同名字幕已存在或不是普通文件，请更换文件名。")
            }
            try fm.moveItem(at: url, to: backup)
        }
        var installed = false
        do {
            try fm.moveItem(at: staging, to: url)
            installed = true
            try Task.checkCancellation()
            try commitMovie()
        } catch {
            if installed { try? fm.removeItem(at: url) }
            if existing {
                do { try fm.moveItem(at: backup, to: url) }
                catch { throw StudioError("未能还原原字幕，请从以下位置取回原文件。\n" + backup.path) }
            }
            throw error
        }
        if existing { try? fm.removeItem(at: backup) }
    }
}
