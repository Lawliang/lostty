#if os(macOS)
import AppKit

/// A subagent or background shell Claude started in a pane, for the strip
/// under the bottom bar (PaneTaskStrip).
struct PaneTask: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable { case subagent, shell }
    enum Status: Equatable, Sendable { case running, done, failed }

    let id: String
    let kind: Kind
    /// A subagent's type ("Explore"), or the description Claude gave a
    /// shell ("Start the dev server"), else a name from its command.
    let title: String
    /// A subagent's transcript, or the shell's output file; nil when the
    /// hook couldn't name it.
    let path: String?
    var status: Status = .running
    /// When Lostty heard it start, and end; set by PaneTasks.
    var started: Date?
    var ended: Date?

    /// A short name for a shell from its command, for one Claude gave no
    /// description: the first step that isn't `cd`, `export` or the like,
    /// as its program and first plain word ("zig build", "install").
    nonisolated static func name(command: String) -> String? {
        let setup: Set<String> = ["cd", "export", "set", "source", ".", "echo", "sleep", "true", "pushd", "unset"]
        let wrappers: Set<String> = ["sudo", "env", "time", "nohup", "exec", "command"]
        let steps = command.components(separatedBy: CharacterSet(charactersIn: ";|&\n"))
        for step in steps {
            var words = step.split(whereSeparator: \.isWhitespace).map { bare(String($0)) }.filter { !$0.isEmpty }
            while let first = words.first, wrappers.contains(first) || isAssignment(first) { words.removeFirst() }
            guard let program = words.first, !setup.contains(program) else { continue }
            var name = (program as NSString).lastPathComponent
            for suffix in [".sh", ".py", ".nu", ".js"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
            guard name.contains(where: \.isLetter) else { continue }
            if let word = words.dropFirst().first, isPlainWord(word) { name += " " + word }
            return name
        }
        return nil
    }

    /// A word without its quotes or parentheses; `${VAR:-default}` as its
    /// default.
    private nonisolated static func bare(_ word: String) -> String {
        var word = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'()"))
        if word.hasPrefix("${"), word.hasSuffix("}"), let dash = word.range(of: ":-") {
            word = String(word[dash.upperBound..<word.index(before: word.endIndex)])
        }
        return word
    }

    private nonisolated static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private nonisolated static func isPlainWord(_ word: String) -> Bool {
        word.count <= 20 && (word.first?.isLetter == true || word.first == "+")
            && word.allSatisfy { $0.isLetter || $0.isNumber || "+-_:".contains($0) }
    }

    /// `path` when it may be read. It comes from a user var, which anything
    /// printed in a pane can set: only a subagent's transcript in Claude's
    /// own projects folder, or a shell's `tasks/<id>.output` in Claude's
    /// temporary folder.
    nonisolated func readablePath(
        home: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        user: uid_t = getuid()
    ) -> String? {
        guard let path, path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        let file = path as NSString
        let folder = (file.deletingLastPathComponent as NSString).lastPathComponent
        switch kind {
        case .subagent:
            guard file.pathExtension == "jsonl", file.lastPathComponent.hasPrefix("agent-"), folder == "subagents",
                  TranscriptLocation.roots(home: home, environment: environment)
                      .contains(where: { root, agent in agent == .claude && path.hasPrefix(root + "/") }) else { return nil }
        case .shell:
            guard folder == "tasks", file.lastPathComponent == "\(id).output",
                  ["/private/tmp/claude-\(user)/", "/tmp/claude-\(user)/"].contains(where: path.hasPrefix) else { return nil }
        }
        return path
    }
}

/// Each pane's subagents and background shells, oldest first: the newest
/// `limit`. One that finishes stays `linger` as done, then goes; one that
/// failed stays until dismissed. All go when the session ends or the
/// window is cleared.
@MainActor
final class PaneTasks: ObservableObject {
    static let shared = PaneTasks()
    static let limit = 20
    static let linger: Duration = .seconds(5)

    @Published private(set) var lists: [UUID: [PaneTask]] = [:]

    func apply(_ event: ClaudeMessage.TaskEvent, to pane: UUID, now: Date = Date()) {
        set(pane, Self.updated(lists[pane] ?? [], with: event, now: now))
        if case .finished(let id, false) = event { removeLater(id, from: pane) }
    }

    func clear(_ pane: UUID) {
        set(pane, nil)
    }

    /// Claude stopped with nothing left working: any still shown as running
    /// missed its end, so it's done.
    func settle(_ pane: UUID, now: Date = Date()) {
        guard let list = lists[pane] else { return }
        let stale = list.filter { $0.status == .running }.map(\.id)
        guard !stale.isEmpty else { return }
        set(pane, list.map { task in
            guard task.status == .running else { return task }
            var task = task
            task.status = .done
            task.ended = now
            return task
        })
        for id in stale { removeLater(id, from: pane) }
    }

    /// A failed one goes when the owner dismisses it.
    func dismiss(_ id: String, from pane: UUID) {
        set(pane, lists[pane]?.filter { $0.id != id })
    }

    /// Whether any of the pane's subagents or shells still works.
    func hasRunning(_ pane: UUID) -> Bool {
        lists[pane]?.contains { $0.status == .running } == true
    }

    private func removeLater(_ id: String, from pane: UUID) {
        Task { [weak self] in
            try? await Task.sleep(for: Self.linger)
            guard let self else { return }
            set(pane, lists[pane]?.filter { $0.id != id || $0.status != .done })
        }
    }

    private func set(_ pane: UUID, _ list: [PaneTask]?) {
        let list = list?.isEmpty == true ? nil : list
        if list != lists[pane] { lists[pane] = list }
    }

    /// `list` after `event`: a new task goes last, and the oldest goes past
    /// `limit`; a finished one is marked done or failed.
    nonisolated static func updated(_ list: [PaneTask], with event: ClaudeMessage.TaskEvent, now: Date = Date()) -> [PaneTask] {
        switch event {
        case .started(var task):
            guard !list.contains(where: { $0.id == task.id }) else { return list }
            task.started = task.started ?? now
            return Array((list + [task]).suffix(limit))
        case .finished(let id, let failed):
            return list.map { task in
                guard task.id == id, task.status == .running else { return task }
                var task = task
                task.status = failed ? .failed : .done
                task.ended = now
                return task
            }
        }
    }

    /// The order the strip shows them in: failed ones first, then working
    /// ones, then done ones, each newest first.
    nonisolated static func ordered(_ list: [PaneTask]) -> [PaneTask] {
        let rank: (PaneTask.Status) -> Int = { status in
            switch status {
            case .failed: 0
            case .running: 1
            case .done: 2
            }
        }
        return list.enumerated()
            .sorted { a, b in
                rank(a.element.status) != rank(b.element.status)
                    ? rank(a.element.status) < rank(b.element.status) : a.offset > b.offset
            }
            .map(\.element)
    }
}
#endif
