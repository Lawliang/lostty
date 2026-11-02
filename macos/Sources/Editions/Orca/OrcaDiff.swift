#if os(macOS)
import Foundation

/// What a folder's branch changed: from where it left its base branch to
/// the files as they are now, uncommitted and untracked changes included.
struct OrcaDiff: Equatable {
    struct Line: Equatable, Hashable {
        enum Kind: Equatable, Hashable { case hunk, context, added, removed }

        var kind: Kind
        var text: String
        /// Its number in the file before and after; nil on the side it isn't on.
        var old: Int?
        var new: Int?
        /// Where a note on it points: its number now, or for a removed line
        /// the number of the line now in its place. Nil on a hunk's header.
        var at: Int?
    }

    struct File: Equatable, Identifiable {
        var path: String
        var lines: [Line] = []
        var isBinary = false
        /// Lines past `lineLimit` left out.
        var isCut = false
        var id: String { path }
        var added: Int { lines.count(where: { $0.kind == .added }) }
        var removed: Int { lines.count(where: { $0.kind == .removed }) }
    }

    /// The branch compared against; nil when only uncommitted changes show.
    var base: String?
    var files: [File]

    /// The most lines a file shows.
    static let lineLimit = 4000
    /// The biggest untracked file read in full.
    static let untrackedLimit = 512 * 1024

    /// The files in `git diff` output, prefixes `a/` and `b/`.
    static func parse(_ output: String) -> [File] {
        var files: [File] = []
        var old = 0, new = 0
        func append(_ line: Line) {
            guard var file = files.popLast() else { return }
            if file.lines.count < lineLimit { file.lines.append(line) } else { file.isCut = true }
            files.append(file)
        }
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(raw)
            if text.hasPrefix("diff --git ") {
                files.append(File(path: pathInHeader(text)))
            } else if files.isEmpty {
                continue
            } else if files[files.count - 1].lines.isEmpty, text.hasPrefix("+++ ") || text.hasPrefix("--- ") {
                let path = String(text.dropFirst(4))
                if path != "/dev/null" { files[files.count - 1].path = strip(path) }
            } else if text.hasPrefix("Binary files ") {
                files[files.count - 1].isBinary = true
            } else if text.hasPrefix("@@"), let start = hunkStart(text) {
                (old, new) = start
                append(Line(kind: .hunk, text: text))
            } else if files[files.count - 1].lines.isEmpty {
                continue
            } else if text.hasPrefix("+") {
                append(Line(kind: .added, text: String(text.dropFirst()), new: new, at: new))
                new += 1
            } else if text.hasPrefix("-") {
                append(Line(kind: .removed, text: String(text.dropFirst()), old: old, at: new))
                old += 1
            } else if text.hasPrefix(" ") {
                append(Line(kind: .context, text: String(text.dropFirst()), old: old, new: new, at: new))
                old += 1
                new += 1
            }
        }
        return files
    }

    /// An untracked file as all added lines; nil text is a binary file.
    static func untracked(_ path: String, text: String?) -> File {
        guard let text else { return File(path: path, isBinary: true) }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        var file = File(path: path, lines: [Line(kind: .hunk, text: "New file")])
        for (index, line) in lines.enumerated() {
            guard file.lines.count <= lineLimit else {
                file.isCut = true
                break
            }
            file.lines.append(Line(kind: .added, text: line, new: index + 1, at: index + 1))
        }
        return file
    }

    /// "@@ -12,7 +12,9 @@ func" → (12, 12).
    static func hunkStart(_ header: String) -> (old: Int, new: Int)? {
        let parts = header.split(separator: " ")
        guard parts.count >= 3, parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        let number = { (part: Substring) in Int(part.dropFirst().prefix { $0 != "," }) }
        guard let old = number(parts[1]), let new = number(parts[2]) else { return nil }
        return (old, new)
    }

    private static func pathInHeader(_ header: String) -> String {
        let rest = header.dropFirst("diff --git ".count)
        guard let split = rest.range(of: " b/", options: .backwards) else { return String(rest) }
        return String(rest[split.upperBound...])
    }

    private static func strip(_ path: String) -> String {
        path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
    }
}

extension OrcaDiff {
    /// The empty tree, to compare against in a repo with no commit yet.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    /// The diff of the repo holding `folder`, or why there's none. Runs
    /// git: call it off the main thread.
    static func read(_ folder: String) -> Result<OrcaDiff, OrcaDiffError> {
        guard let root = trimmed(Git.run(["rev-parse", "--show-toplevel"], in: folder)) else { return .failure(.notARepo) }
        let head = trimmed(Git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: root))
        let base = baseBranch(in: root)
        let hasHead = Git.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: root) != nil
        let from: String
        if let base, base != head, let fork = trimmed(Git.run(["merge-base", "HEAD", "refs/heads/\(base)"], in: root)) {
            from = fork
        } else {
            from = hasHead ? "HEAD" : emptyTree
        }
        guard let output = Git.run(
            ["-c", "core.quotePath=false", "diff", "--no-color", "--no-ext-diff", "-M", from], in: root, timeout: 30)
        else { return .failure(.gitFailed) }
        var files = parse(output)
        let others = Git.run(["ls-files", "--others", "--exclude-standard", "-z"], in: root, timeout: 30) ?? ""
        for path in others.split(separator: "\0").map(String.init) {
            files.append(untracked(path, text: textFile(URL(fileURLWithPath: root).appendingPathComponent(path))))
        }
        return .success(OrcaDiff(base: from == "HEAD" || from == emptyTree ? nil : base, files: files))
    }

    /// The branch new work leaves from: origin's default, else main or master.
    static func baseBranch(in root: String) -> String? {
        let local = { (name: String) in Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"], in: root) != nil }
        if let remote = trimmed(Git.run(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], in: root)),
           let slash = remote.firstIndex(of: "/") {
            let name = String(remote[remote.index(after: slash)...])
            if local(name) { return name }
        }
        return ["main", "master"].first(where: local)
    }

    /// A small text file's contents; nil for a big or binary one.
    private static func textFile(_ url: URL) -> String? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= untrackedLimit,
              let data = try? Data(contentsOf: url), !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func trimmed(_ output: String?) -> String? {
        guard let value = output?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

enum OrcaDiffError: Error, Equatable {
    case notARepo, gitFailed

    var message: String {
        switch self {
        case .notARepo: "This folder isn't in a git repository."
        case .gitFailed: "git couldn't read the changes."
        }
    }
}
#endif
