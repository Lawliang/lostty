import Citadel
import Foundation

/// A reply typed under a waiting row, sent into its terminal without
/// opening it: Orca's guarded send, in tmux. The Mac checks the terminal
/// again at send time, pastes the text as one bracketed paste, waits a
/// moment, checks again, and only then presses Enter. It never types into
/// a permission prompt or a question menu, never into a terminal whose
/// Claude has gone (that would be a shell command), and a send that can't
/// reach the Mac fails at once rather than waiting to go later.
public enum QuickReply {
    /// Why a reply wasn't sent.
    public enum Refusal: Equatable, Sendable {
        case asksPermission
        case asksQuestion
        case noClaude
        /// The session ended, or its id now names another one.
        case ended
        /// Pasted, but the terminal changed before Enter: the text sits
        /// unsent at Claude's prompt.
        case pastedNotSent

        public var message: String {
            switch self {
            case .asksPermission: "Claude is asking permission. Answer that first."
            case .asksQuestion: "Claude asked a question. Open the terminal to answer it."
            case .noClaude: "Claude isn't running there any more."
            case .ended: "That terminal has ended."
            case .pastedNotSent: "Pasted, but not sent: Claude started asking something. Open the terminal."
            }
        }
    }

    /// Exit codes of `command`, past tmux's own 1.
    enum Exit: Int32 {
        case asksPermission = 3
        case asksQuestion = 4
        case noClaude = 5
        case pastedNotSent = 6

        var refusal: Refusal {
            switch self {
            case .asksPermission: .asksPermission
            case .asksQuestion: .asksQuestion
            case .noClaude: .noClaude
            case .pastedNotSent: .pastedNotSent
            }
        }

        static func refusal(exitCode: Int) -> Refusal? {
            exitCode == 1 ? .ended : Exit(rawValue: Int32(exitCode))?.refusal
        }
    }

    /// What the row can take now, by the last listing; nil when a reply
    /// may go. The Mac checks again when it arrives.
    public static func refusal(for session: RemoteSession) -> Refusal? {
        guard session.claude != nil else { return .noClaude }
        switch session.waitReason {
        case .permission: return .asksPermission
        case .question: return .asksQuestion
        default: return nil
        }
    }

    /// The text as sent: without control characters (an escape could end
    /// the bracketed paste early and type the rest as keys), tabs kept,
    /// and no newlines at either end. nil when nothing is left.
    public static func clean(_ text: String) -> String? {
        let scalars = text.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// The pause between the paste and Enter, as Orca's.
    static let settle = "0.1"

    public static func command(sessionID: String, name: String, text: String) throws -> String {
        guard TmuxRemote.isSessionID(sessionID) else { throw TmuxRemoteError.badSessionID(sessionID) }
        return script(tmux: "\(TmuxRemote.tmux) -f /dev/null", sessionID: sessionID, name: name, text: text)
    }

    /// `tmux`: how to run tmux (a stand-in in tests).
    static func script(tmux: String, sessionID: String, name: String, text: String) -> String {
        let target = TmuxRemote.shellQuote(sessionID)
        let state = TmuxRemote.shellQuote(
            "#{session_name}\t#{\(TmuxRemote.claudeOption)}\t#{\(TmuxRemote.waitOption)}\t#{\(TmuxRemote.actionOption)}")
        let wanted = TmuxRemote.shellQuote(name)
        // The same reading of the terminal as `RemoteSession.waitReason`:
        // without the Mac's reason, an action kept through a wait is a
        // permission prompt. The text goes in on stdin: as an argument,
        // tmux would take a trailing ";" for a command separator.
        return """
            t=$(printf '\\t')
            check() {
            s=$(\(tmux) display-message -p -t \(target) \(state) 2>/dev/null) || exit 1
            n=${s%%"$t"*}; s=${s#*"$t"}; c=${s%%"$t"*}; s=${s#*"$t"}; w=${s%%"$t"*}; a=${s#*"$t"}
            [ "$n" = \(wanted) ] || exit 1
            [ -n "$c" ] || exit \(Exit.noClaude.rawValue)
            [ "$c" = waiting ] || return 0
            case $w in
            permission) exit $1;;
            question) exit \(Exit.asksQuestion.rawValue);;
            "") [ -z "$a" ] || exit $1;;
            esac
            }
            check \(Exit.asksPermission.rawValue)
            printf '%s' \(TmuxRemote.shellQuote(text)) | \(tmux) load-buffer -b lostty-reply - || exit 1
            \(tmux) paste-buffer -p -d -b lostty-reply -t \(target) || exit 1
            sleep \(settle)
            check \(Exit.pastedNotSent.rawValue)
            \(tmux) send-keys -t \(target) Enter
            """
    }
}

/// Claude Code's permission menu as the screen shows it, read before the
/// phone offers Yes and No. Claude Code's menus pick an option by its
/// number and cancel with Esc (Claude Code 2.1.316: a digit picks option
/// digit − 1 at once; Esc is the menu's cancel, which a permission prompt
/// takes as No). Only a menu whose first option is Yes and that has a No
/// counts; anything else gets no buttons.
public struct PermissionMenu: Equatable, Sendable {
    /// "Do you want to proceed?", when the screen asks one.
    public var question: String?

    public init(question: String?) {
        self.question = question
    }

    public enum Answer: Sendable {
        case yes
        case no

        /// tmux key names.
        var key: String {
            switch self {
            case .yes: "1"
            case .no: "Escape"
            }
        }
    }

    /// The menu in the last lines of `screen` (a pane capture), else nil.
    public static func parse(screen: String) -> PermissionMenu? {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).suffix(30).map(option)
        guard let yes = lines.lastIndex(where: { $0.number == 1 && $0.label.hasPrefix("Yes") }),
              lines[yes...].contains(where: { $0.number != nil && $0.label.hasPrefix("No") }) else { return nil }
        let question = lines[..<yes].last { $0.text.hasPrefix("Do you want") }?.text
        return PermissionMenu(question: question)
    }

    /// A line as a menu option: "❯ 1. Yes" is option 1, "Yes". `text` is
    /// the line without box edges or the pointer.
    private static func option(_ line: Substring) -> (text: String, number: Int?, label: String) {
        let text = line.trimmingCharacters(in: CharacterSet(charactersIn: "│❯›> ").union(.whitespaces))
        guard let dot = text.firstIndex(of: "."), let number = Int(text[..<dot]) else { return (text, nil, "") }
        return (text, number, text[text.index(after: dot)...].trimmingCharacters(in: .whitespaces))
    }

    /// Reads the pane's screen (`parse` takes the output).
    public static func readCommand(sessionID: String) throws -> String {
        guard TmuxRemote.isSessionID(sessionID) else { throw TmuxRemoteError.badSessionID(sessionID) }
        return "\(TmuxRemote.tmux) -f /dev/null capture-pane -p -t \(TmuxRemote.shellQuote(sessionID))"
    }

    public static func answerCommand(_ answer: Answer, sessionID: String, name: String) throws -> String {
        guard TmuxRemote.isSessionID(sessionID) else { throw TmuxRemoteError.badSessionID(sessionID) }
        return answerScript(tmux: "\(TmuxRemote.tmux) -f /dev/null", answer: answer, sessionID: sessionID, name: name)
    }

    /// Exits 3, sending nothing, unless the menu is still on screen.
    static func answerScript(tmux: String, answer: Answer, sessionID: String, name: String) -> String {
        let target = TmuxRemote.shellQuote(sessionID)
        return """
            [ "$(\(tmux) display-message -p -t \(target) '#{session_name}' 2>/dev/null)" = \(TmuxRemote.shellQuote(name)) ] || exit 1
            p=$(\(tmux) capture-pane -p -t \(target)) || exit 1
            printf '%s\\n' "$p" | tail -n 30 | grep -Eq '1\\. Yes' || exit 3
            printf '%s\\n' "$p" | tail -n 30 | grep -Eq '[0-9]\\. No' || exit 3
            \(tmux) send-keys -t \(target) \(answer.key)
            """
    }
}

@available(macOS 15, *)
extension RemoteConnection {
    /// Sends `text` into `session` (`QuickReply`); nil when sent.
    public func quickReply(_ text: String, to session: RemoteSession) async throws -> QuickReply.Refusal? {
        let command = try QuickReply.command(sessionID: session.id, name: session.name, text: text)
        do {
            _ = try await client.executeCommand(command)
            return nil
        } catch let failed as SSHClient.CommandFailed {
            guard let refusal = QuickReply.Exit.refusal(exitCode: failed.exitCode) else { throw failed }
            return refusal
        }
    }

    /// `session`'s permission menu, if its screen shows one.
    public func permissionMenu(in session: RemoteSession) async throws -> PermissionMenu? {
        PermissionMenu.parse(screen: String(buffer: try await client.executeCommand(
            try PermissionMenu.readCommand(sessionID: session.id))))
    }

    /// Answers `session`'s permission menu; false when the menu was no
    /// longer there (nothing was sent).
    public func answer(_ answer: PermissionMenu.Answer, in session: RemoteSession) async throws -> Bool {
        do {
            _ = try await client.executeCommand(
                try PermissionMenu.answerCommand(answer, sessionID: session.id, name: session.name))
            return true
        } catch let failed as SSHClient.CommandFailed where failed.exitCode == 1 || failed.exitCode == 3 {
            return false
        }
    }
}
