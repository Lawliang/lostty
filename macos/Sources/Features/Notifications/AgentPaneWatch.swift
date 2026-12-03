#if os(macOS)
import Foundation

/// Offers Connect when a Codex or Gemini terminal runs without Lostty's
/// hooks: an agent that isn't connected doesn't know it's in Lostty, and
/// its card shows none of its work. Once per agent while the app runs.
enum AgentPaneWatch {
    static let listFormat = "#{@lostty_owner}\t#{pane_current_command}\t#{pane_tty}"

    /// The agent a pane's foreground command is. Codex runs under node, so
    /// `processes`, the command lines on the pane's tty, settles that one.
    static func agent(command: String, processes: () -> String) -> HookAgent? {
        switch command {
        case "antigravity", "agy": .agy
        case "codex": .codex
        case "node": processes().contains("/codex") ? .codex : nil
        default: nil
        }
    }

    /// The agents running in the panes Lostty `pid` shows, from
    /// `list-panes -a -F listFormat`.
    static func running(_ output: String, ownedBy pid: Int32, processes: (String) -> String) -> Set<HookAgent> {
        var found: Set<HookAgent> = []
        for line in output.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3, Int32(f[0]) == pid else { continue }
            if let agent = agent(command: f[1], processes: { processes(f[2]) }) { found.insert(agent) }
        }
        return found
    }

    @MainActor private static var asked: Set<HookAgent> = []
    @MainActor private static var timer: Timer?

    @MainActor
    static func start(center: LosttyNotifications = .shared) {
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { check(center: center) }
        }
    }

    @MainActor
    private static func check(center: LosttyNotifications) {
        let known = asked
        guard known.count < 2 else { timer?.invalidate(); return }
        let pid = ProcessInfo.processInfo.processIdentifier
        DispatchQueue.global(qos: .utility).async {
            guard let output = TmuxClient().run(["list-panes", "-a", "-F", listFormat]) else { return }
            let running = running(output, ownedBy: pid, processes: processes).subtracting(known)
            guard !running.isEmpty else { return }
            let cli = ClaudeHooksCLI()
            let missing = HookNotifications.missingAgents(installed: Array(running), status: { cli.status(agent: $0) })
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for agent in missing where asked.insert(agent).inserted {
                        HookNotifications.announceMissing(agent, center: center)
                    }
                }
            }
        }
    }

    /// The command lines of the processes on `tty` (`/dev/ttys012`).
    private static func processes(_ tty: String) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-o", "args=", "-t", (tty as NSString).lastPathComponent]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
#endif
