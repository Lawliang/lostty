#if os(macOS)
import Darwin
import Foundation
import LosttyRemote

/// Orca: an agent Continue resumes starts the way it was started (its
/// model, how freely it acts), not with the owner's defaults. When a
/// pane's agent starts a conversation, its command line is read and the
/// flags worth keeping are saved by conversation id in
/// `resume-flags.json`; Continue types them after `--resume <id>`.
@MainActor
final class ResumeFlags {
    static let shared = ResumeFlags(url: OrcaData.folder.appendingPathComponent("resume-flags.json"))
    /// Conversations remembered, the newest last.
    static let limit = 300

    struct Entry: Codable, Equatable {
        var id: String
        var flags: [String]
    }

    private let url: URL
    private(set) var entries: [Entry]

    init(url: URL) {
        self.url = url
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))) ?? []
    }

    /// Pane `pane`'s agent is in `conversation`: keep how it was started.
    func note(pane: UUID, conversation: PaneConversation) {
        guard let agent = HookAgent(rawValue: conversation.agent) else { return }
        Task {
            let argv = await Task.detached(priority: .utility) { AgentProcess.argv(of: agent, inPane: pane) }.value
            guard let argv else { return }
            remember(conversation.id, flags: AgentLaunchFlags.kept(agent: agent, argv: argv))
        }
    }

    func remember(_ id: String, flags: [String]) {
        entries.removeAll { $0.id == id }
        entries.append(Entry(id: id, flags: flags))
        entries = Array(entries.suffix(Self.limit))
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }

    /// What Continue types for `conversation`: Core's resume line with the
    /// flags it started with, on the model it was last on.
    func resumeCommand(_ conversation: PaneConversation) -> String? {
        guard let agent = HookAgent(rawValue: conversation.agent), UUID(uuidString: conversation.id) != nil else { return nil }
        var flags = entries.last { $0.id == conversation.id }?.flags ?? []
        if agent == .claude, let model = conversation.model, PaneConversation.isModel(model) {
            flags = AgentLaunchFlags.withoutModel(flags) + ["--model", "'\(model)'"]
        }
        return AgentLaunchFlags.resumeLine(agent: agent, id: conversation.id, flags: flags)
    }
}

/// The flags of an agent's command line that say how it runs, safe to type
/// into a shell again.
enum AgentLaunchFlags {
    /// Each kept flag, and whether it takes a value.
    static func safe(_ agent: HookAgent) -> [String: Bool] {
        switch agent {
        case .claude: ["--model": true, "--permission-mode": true, "--dangerously-skip-permissions": false]
        case .codex: ["-m": true, "--model": true, "-a": true, "--ask-for-approval": true, "-s": true, "--sandbox": true,
                      "--full-auto": false, "--approve-for-me": false, "--dangerously-bypass-approvals-and-sandbox": false,
                      "--search": false]
        case .agy: ["--model": true, "--mode": true, "--effort": true, "--dangerously-skip-permissions": false]
        }
    }

    /// From `argv` (the agent's program first), the flags `safe` lists, with
    /// values plain enough to type; the rest (a prompt, `--resume`) dropped.
    static func kept(agent: HookAgent, argv: [String]) -> [String] {
        let safe = safe(agent)
        var kept: [String] = []
        var index = 1
        while index < argv.count {
            let arg = argv[index]
            index += 1
            if arg == "--" { break }
            let parts = arg.split(separator: "=", maxSplits: 1).map(String.init)
            guard let flag = parts.first, let takesValue = safe[flag] else { continue }
            if !takesValue {
                if parts.count == 1 { kept.append(flag) }
                continue
            }
            let value: String
            if parts.count == 2 {
                value = parts[1]
            } else {
                guard index < argv.count else { break }
                value = argv[index]
                index += 1
            }
            if AgentModel.isName(value) { kept += [flag, value] }
        }
        return kept
    }

    /// `flags` without a `--model` and its value.
    static func withoutModel(_ flags: [String]) -> [String] {
        var kept: [String] = []
        var skip = false
        for flag in flags {
            if skip {
                skip = false
            } else if flag == "--model" {
                skip = true
            } else if !flag.hasPrefix("--model=") {
                kept.append(flag)
            }
        }
        return kept
    }

    static func resumeLine(agent: HookAgent, id: String, flags: [String]) -> String {
        let words: [String] = switch agent {
        case .claude: ["claude", "--resume", id]
        // Lostty types it: Codex's settings for that come first.
        case .codex: ["codex", "-c", "disable_paste_burst=true", "-c", "check_for_update_on_startup=false", "resume", id]
        case .agy: ["agy", "--conversation", id]
        }
        return (words + flags).joined(separator: " ")
    }
}

/// The agent process running in a Lostty pane, found under the pane's
/// shell in tmux.
enum AgentProcess {
    /// The command line of the first process below pane `pane`'s shell
    /// whose program is `agent` (`claude`, or `node …/codex`), from its
    /// program on; nil when there's none. Blocking.
    static func argv(of agent: HookAgent, inPane pane: UUID) -> [String]? {
        let panes = TmuxClient().run(["list-panes", "-a", "-F", "#{pane_pid}\t#{@lostty_surface}"]) ?? ""
        let rows: [[String]] = panes.split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
        guard let row = rows.first(where: { $0.count == 2 && $0[1] == pane.uuidString }),
              let shell = pid_t(row[0]) else { return nil }
        var queue = [shell]
        var seen = 0
        while !queue.isEmpty, seen < 64 {
            let pid = queue.removeFirst()
            seen += 1
            if let argv = arguments(of: pid), let start = programIndex(agent, in: argv) {
                return Array(argv[start...])
            }
            queue += children(of: pid)
        }
        return nil
    }

    /// Where `agent`'s program is in `argv`: first, or after an interpreter.
    static func programIndex(_ agent: HookAgent, in argv: [String]) -> Int? {
        argv.prefix(2).firstIndex { ($0 as NSString).lastPathComponent == agent.rawValue }
    }

    static func children(of pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return count > 0 ? Array(pids.prefix(Int(count))) : []
    }

    /// A process's exact arguments (`KERN_PROCARGS2`): argc, the executable
    /// path, padding, then argv's strings.
    static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var argv: [String] = []
        while argv.count < argc, index < size {
            let end = buffer[index..<size].firstIndex(of: 0) ?? size
            argv.append(String(bytes: buffer[index..<end], encoding: .utf8) ?? "")
            index = end + 1
        }
        return argv
    }
}
#endif
