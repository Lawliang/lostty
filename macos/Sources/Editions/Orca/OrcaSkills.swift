#if os(macOS)
import Foundation

/// One of Lostty's skills in one agent's skills folder, as
/// `+claude-hooks skills` reports it (src/cli/editions/orca/skills.zig).
struct OrcaSkillState: Equatable {
    enum Kind: String {
        case missing, current, stale, unknown, edited
        /// A same-named folder Lostty didn't install.
        case notLostty = "not-lostty"
    }

    var agent: HookAgent
    var name: String
    var kind: Kind

    var folder: String { "~/\(agent.configDirectory)/skills/\(name)" }
}

/// Lostty updates its skills silently where the owner hasn't changed
/// them, and says which ones it left alone.
enum OrcaSkills {
    /// Lines of `<agent>\t<skill>\t<state>`; others are skipped.
    static func parse(_ output: String) -> [OrcaSkillState] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count == 3, let agent = HookAgent(rawValue: fields[0]),
                  let kind = OrcaSkillState.Kind(rawValue: fields[2]) else { return nil }
            return OrcaSkillState(agent: agent, name: fields[1], kind: kind)
        }
    }

    /// Updates the skills nobody changed, where Lostty's are installed, and
    /// reports every one. Blocking: it runs the Lostty binary.
    @discardableResult
    static func refresh(_ cli: ClaudeHooksCLI = ClaudeHooksCLI()) -> [OrcaSkillState] {
        let result = cli.run("skills")
        return result.exitCode == 0 ? parse(result.stdout) : []
    }

    /// For Claude Integration: the skills Lostty leaves alone, and why; nil
    /// when there are none.
    static func note(_ states: [OrcaSkillState]) -> String? {
        let edited = states.filter { $0.kind == .edited }.map(\.folder)
        let foreign = states.filter { $0.kind == .notLostty }.map(\.folder)
        var lines: [String] = []
        if !edited.isEmpty {
            lines.append("You changed \(list(edited)), so Lostty leaves "
                + (edited.count == 1 ? "it" : "them") + " as is and doesn't update "
                + (edited.count == 1 ? "it" : "them") + ". To get Lostty's version, move "
                + (edited.count == 1 ? "that folder" : "those folders") + " away and choose Update.")
        }
        if !foreign.isEmpty {
            lines.append("\(list(foreign)) " + (foreign.count == 1 ? "isn't" : "aren't")
                + " Lostty's, so Lostty doesn't touch " + (foreign.count == 1 ? "it." : "them."))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
    }

    private static func list(_ items: [String]) -> String {
        items.count < 3 ? items.joined(separator: " and ")
            : items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }
}
#endif
