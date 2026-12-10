#if os(macOS)
import Foundation
import LosttyRemote

enum ClaudeConstants {
    /// The user var `+claude-state` sets (spec §2.1).
    static let userVarName = "LOSTTY_CLAUDE"
    /// Set on every pane; the hooks' "inside Lostty?" guard.
    static let surfaceEnvKey = "LOSTTY_SURFACE"
    /// Absolute path of the running Lostty binary, for the hooks to call.
    static let binEnvKey = "LOSTTY_BIN"
}

/// What a Claude Code hook reports through `+claude-state`. `agents`:
/// Claude finished its turn but its subagents are still working, so it
/// carries on by itself. `resumed`: the last of them finished, so Claude
/// itself works again.
enum ClaudeState: String {
    case busy, idle, exit, agents, resumed
}

enum ClaudeMessage {
    /// Decodes a LOSTTY_CLAUDE value, `{"v":1,"state":"…"}`. The core has
    /// already base64-decoded it (Surface.decodeUserVar). Other versions,
    /// unknown states and malformed input decode to nil.
    static func decode(_ value: String) -> ClaudeState? {
        guard let raw = object(value)?["state"] as? String else { return nil }
        return ClaudeState(rawValue: raw)
    }

    /// What a tool call is about to do, from a PreToolUse hook's
    /// `{"v":1,"state":"tool","action":"Editing Foo.swift"}`; nil for
    /// anything else.
    static func action(_ value: String) -> String? {
        guard let object = object(value), object["state"] as? String == "tool",
              let action = object["action"] as? String, !action.isEmpty else { return nil }
        return action
    }

    /// The agent a SendMessage was for, when the hook kept it inside the
    /// pane's zone: `{"v":1,"state":"tool","action":"SendMessage","denied":"name"}`.
    static func denied(_ value: String) -> String? {
        guard let object = object(value), object["state"] as? String == "tool",
              let target = object["denied"] as? String, !target.isEmpty else { return nil }
        return target
    }

    /// Why an `idle`'s agent waits (`"wait":"question"`); nil for anything
    /// else, or an `idle` from hooks that don't say.
    static func wait(_ value: String) -> PaneWait? {
        guard let object = object(value), object["state"] as? String == "idle",
              let raw = object["wait"] as? String else { return nil }
        return PaneWait(rawValue: raw)
    }

    /// The call an `idle` asks the owner about: `"action":"Asking: Red or blue?"`.
    static func waitAction(_ value: String) -> String? {
        guard let object = object(value), object["state"] as? String == "idle",
              let action = object["action"] as? String, !action.isEmpty else { return nil }
        return action
    }

    /// The agent a SendMessage goes to, when the hook let it through:
    /// `{"v":1,"state":"tool","action":"SendMessage","sent":"name"}`.
    static func sent(_ value: String) -> String? {
        guard let object = object(value), object["state"] as? String == "tool",
              let target = object["sent"] as? String, !target.isEmpty else { return nil }
        return target
    }

    /// A SendMessage the hook held for a sleeping agent:
    /// `{"v":1,"state":"tool",…,"wake":{"pane":"…","from":"…","message":"…"}}`.
    /// The message is missing when it was too long to carry.
    static func wake(_ value: String) -> SleepWake? {
        guard let object = object(value), object["state"] as? String == "tool",
              let wake = object["wake"] as? [String: Any],
              let pane = (wake["pane"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        let message = (wake["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return SleepWake(pane: pane, from: wake["from"] as? String, message: message)
    }

    /// A Stop's `"pending"`: whether work comes back to the session later
    /// (a scheduled wakeup, a cron, a background task). nil for messages
    /// that aren't a Stop's.
    static func pending(_ value: String) -> Bool? {
        object(value)?["pending"] as? Bool
    }

    /// The conversation file an `idle` names (`"transcript":"…"`), for the
    /// turn observer; nil for anything else. Only a hint: anything in a pane
    /// can print this user var, so TranscriptLocation decides what is read.
    static func transcript(_ value: String) -> String? {
        guard let object = object(value), object["state"] as? String == "idle",
              let path = object["transcript"] as? String, !path.isEmpty else { return nil }
        return path
    }

    /// Which agent sent this: the hook's `"from"`; for hooks from before
    /// it, only Claude's send `tool`, `agents` and `resumed`, and an `idle`
    /// names its transcript, which lives under the agent's own folder. Nil
    /// when it can't tell (an old `busy` comes from either).
    static func agentKind(_ value: String) -> HookAgent? {
        guard let object = object(value), let state = object["state"] as? String else { return nil }
        if let from = object["from"] as? String { return HookAgent(rawValue: from) }
        if let kind = (object["kind"] as? String).flatMap(HookAgent.init(rawValue:)) { return kind }
        switch state {
        case "tool", "agents", "resumed":
            return .claude
        case "idle":
            guard let path = object["transcript"] as? String else { return nil }
            if path.contains("/.codex/") { return .codex }
            if path.contains("/.claude/") { return .claude }
            return nil
        default:
            return nil
        }
    }

    /// Codex's or Gemini's model (`"model"`), which their hooks name.
    static func model(_ value: String) -> String? {
        (object(value)?["model"] as? String).flatMap { AgentModel.isName($0) ? $0 : nil }
    }

    /// `{"v":1,"state":"fresh"}`: a fresh window's start hook took the
    /// context handoff after /clear. Not a ClaudeState: it changes no phase.
    static func isFresh(_ value: String) -> Bool {
        object(value)?["state"] as? String == "fresh"
    }

    /// The log entry a `{"v":1,"state":"sharpened","id":"…"}` names: the
    /// prompt sharpener rewrote this pane's prompt (`+sharpen-log`). Only
    /// a short hex id, as it becomes part of a lookup.
    static func sharpened(_ value: String) -> String? {
        guard let object = object(value), object["state"] as? String == "sharpened",
              let id = object["id"] as? String, !id.isEmpty, id.count <= 32,
              id.allSatisfy(\.isHexDigit) else { return nil }
        return id
    }

    /// `{"v":1,"state":"sharpened"}` with no id: the pane's latest prompt
    /// went out as typed, so its strip clears.
    static func sharpenCleared(_ value: String) -> Bool {
        guard let object = object(value) else { return false }
        return object["state"] as? String == "sharpened" && object["id"] == nil
    }

    /// `{"v":1,"state":"start"}`: a Claude session started in the pane
    /// (any SessionStart but /clear's). Not a ClaudeState: it changes no phase.
    static func isStart(_ value: String) -> Bool {
        object(value)?["state"] as? String == "start"
    }

    /// `{"v":1,"state":"cleared"}`: the window was cleared with no handoff
    /// waiting (your own /clear). Not a ClaudeState either.
    static func isCleared(_ value: String) -> Bool {
        object(value)?["state"] as? String == "cleared"
    }

    /// A subagent starting (`subagent`) or finishing (`subagent_done`),
    /// from the SubagentStart and SubagentStop hooks, or a background shell
    /// starting (`shell`, PostToolUse) or finishing (`shell_done`, Claude
    /// Code's task notification); nil for anything else. Not a ClaudeState:
    /// it changes no phase.
    static func task(_ value: String) -> TaskEvent? {
        guard let object = object(value), let state = object["state"] as? String else { return nil }
        switch state {
        case "subagent", "subagent_done":
            guard let agent = object["agent"] as? [String: Any],
                  let id = agent["id"] as? String, !id.isEmpty,
                  let type = agent["type"] as? String, !type.isEmpty,
                  let transcript = agent["transcript"] as? String, !transcript.isEmpty else { return nil }
            return state == "subagent" ? .started(PaneTask(id: id, kind: .subagent, title: type, path: transcript)) : .finished(id)
        case "shell":
            guard let shell = object["shell"] as? [String: Any], let id = shell["id"] as? String, !id.isEmpty else { return nil }
            let title = (shell["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (shell["command"] as? String).flatMap(PaneTask.name(command:)) ?? "Shell"
            return .started(PaneTask(id: id, kind: .shell, title: title, path: shell["output"] as? String))
        case "shell_done":
            guard let shell = object["shell"] as? [String: Any], let id = shell["id"] as? String, !id.isEmpty else { return nil }
            return .finished(id, failed: shell["failed"] as? Bool ?? false)
        default:
            return nil
        }
    }

    struct SleepWake: Equatable {
        var pane: UUID
        var from: String?
        var message: String?
    }

    enum TaskEvent: Equatable {
        case started(PaneTask)
        /// A subagent or background task finished, by id, and whether it
        /// failed.
        case finished(String, failed: Bool = false)
    }

    private static func object(_ value: String) -> [String: Any]? {
        guard let data = value.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (object["v"] as? Int) == 1 else { return nil }
        return object
    }
}
#endif
