#if os(macOS)
import Foundation

/// The prompt for one branch summary, capped at `limit` bytes.
enum SummaryPrompt {
    static let limit = 60_000

    /// Commits plus the whole diff when it fits; otherwise the file list
    /// (`diff --stat`) and the diff cut to fit, each file getting its share.
    static func build(branch: String, base: String, log: String, diff: String, stat: String) -> String {
        let commits = truncate(log, toBytes: limit / 4)
        let header = """
        Summarize what the git branch "\(branch)" changes compared with "\(base)", for a developer deciding \
        what the branch is about. Answer in 2 to 4 plain sentences: what it changes, and why if the commits say. \
        No headings, lists or preamble.
        \(OrcaModelCalls.dataLine)

        Commits:
        \(commits.isEmpty ? "(none)" : commits)

        """
        let full = header + "Diff:\n" + diff
        if full.utf8.count <= limit { return full }

        let capped = header + "Files changed:\n" + truncate(stat, toBytes: limit / 4) + "\nDiff (truncated):\n"
        return capped + OrcaModelCalls.fit(diff, toBytes: max(0, limit - capped.utf8.count))
    }

    /// The longest prefix of `text` within `bytes` UTF-8 bytes, whole characters only.
    static func truncate(_ text: String, toBytes bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var used = 0
        var end = text.startIndex
        for index in text.indices {
            let size = text[index].utf8.count
            if used + size > bytes { break }
            used += size
            end = text.index(after: index)
        }
        return String(text[..<end])
    }
}
#endif
