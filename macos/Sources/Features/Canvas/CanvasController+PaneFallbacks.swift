#if os(macOS)
import Foundation
import LosttyRemote

/// What a pane's shell or hooks never said, read from its tmux pane: its
/// folder (for the title bar's branch) and the agent it runs (for the
/// logo). An agent started with the pane, or one restored after Restart to
/// Update, may run before the shell reports where it is, and Gemini's
/// hooks speak only once it works.
extension CanvasController {
    struct PaneFacts: Equatable {
        var surface: UUID
        var command: String
        var folder: String
    }

    static let paneFactsFormat = "#{@lostty_surface}\t#{@lostty_owner}\t#{pane_current_command}\t#{pane_current_path}"

    /// Each pane of Lostty `pid`, from `list-panes -a -F paneFactsFormat`.
    nonisolated static func paneFacts(_ output: String, ownedBy pid: Int32) -> [PaneFacts] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 4, Int32(f[1]) == pid, let surface = UUID(uuidString: f[0]), f[3].hasPrefix("/") else { return nil }
            return PaneFacts(surface: surface, command: f[2], folder: f[3])
        }
    }

    /// The agent a pane's running program is, by its process name. Claude
    /// Code names its process after its version, such as `2.1.340`.
    nonisolated static func agent(running command: String) -> TerminalAgent? {
        switch command.lowercased() {
        case "agy", "antigravity": .agy
        case "codex": .codex
        case "claude": .claude
        case let name where isVersion(name): .claude
        default: nil
        }
    }

    private nonisolated static func isVersion(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    func readPaneFacts() {
        let pid = ProcessInfo.processInfo.processIdentifier
        Task { @MainActor [weak self] in
            let listed = await Task.detached(priority: .utility) {
                TmuxClient().run(["list-panes", "-a", "-F", Self.paneFactsFormat])
            }.value
            guard let self, let listed else { return }
            let mine = Set(cards.flatMap { $0.surfaceTree.map(\.id) })
            let skins = SkinsRuntime.shared.manager
            var named = false
            for facts in Self.paneFacts(listed, ownedBy: pid) where mine.contains(facts.surface) {
                if skins.panes[facts.surface]?.pwd == nil { skins.pwdChanged(facts.surface, pwd: facts.folder) }
                if PaneAgentModels.shared.agents[facts.surface] == nil, let agent = Self.agent(running: facts.command) {
                    PaneAgentModels.shared.saw(facts.surface, agent)
                    named = true
                }
            }
            // Its name, from its tmux session, shows once its agent is known.
            if named { for card in cards { card.applyTitleToWindow() } }
        }
    }
}
#endif
