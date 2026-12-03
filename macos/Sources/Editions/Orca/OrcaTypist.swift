#if os(macOS)
import AppKit
import Combine

/// What typing into an agent's terminal came to.
enum OrcaTypingOutcome: Equatable {
    /// Typed, Return pressed, and the agent started a turn.
    case sent
    /// Nothing typed: Claude was working, its input box wasn't empty, or
    /// Lostty was already typing there.
    case refused
    /// Typed, but the box no longer held exactly that when Return was due,
    /// so Return wasn't pressed.
    case typedNotSubmitted
    /// Typed and Return pressed, but no turn started: a second Return, if
    /// the text was still in the box, didn't start one either.
    case requeued
}

/// A terminal pane as typing sees it.
@MainActor
protocol OrcaTypingPane: AnyObject {
    var id: UUID { get }
    /// The pane's screen now, as `TicketDelivery.input(in:)` reads it.
    func screen() -> String
    /// Whether its Claude is working now.
    var isWorking: Bool { get }
    /// Whether its Claude started a turn since Return was last pressed.
    var turnStarted: Bool { get }
    /// Types `text` in one write, as keys; false when the pane can't.
    func write(_ text: String) -> Bool
    func pressReturn()
}

/// The one way Lostty types into an agent (tickets and news): raw text in
/// one write, only into Claude's empty input box, Return only while the box
/// holds exactly what was typed, and a turn confirmed after it. One typing
/// at a time per pane.
@MainActor
final class OrcaTypist {
    static let shared = OrcaTypist()

    /// How long Lostty waits for a turn to start after Return.
    static let turnWait: TimeInterval = 15
    static let poll: TimeInterval = 0.25

    private let sleep: (TimeInterval) async -> Void
    /// Panes Lostty is typing into now.
    private(set) var typing: Set<UUID> = []

    init(sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.sleep = sleep
    }

    /// Types `text` into `pane` now, when its Claude is idle with an empty
    /// box and nothing else is typing there; nil, with nothing typed, when
    /// not. The task ends with what came of it.
    func start(_ text: String, into pane: OrcaTypingPane) -> Task<OrcaTypingOutcome, Never>? {
        guard !typing.contains(pane.id), !pane.isWorking,
              TicketDelivery.input(in: pane.screen()) == .empty, pane.write(text) else { return nil }
        typing.insert(pane.id)
        return Task { @MainActor in
            let outcome = await finish(text, in: pane)
            typing.remove(pane.id)
            return outcome
        }
    }

    func type(_ text: String, into pane: OrcaTypingPane) async -> OrcaTypingOutcome {
        guard let task = start(text, into: pane) else { return .refused }
        return await task.value
    }

    private func finish(_ text: String, in pane: OrcaTypingPane) async -> OrcaTypingOutcome {
        // Return sent with the text, Claude Code swallows it.
        await sleep(TicketDelivery.enterDelay)
        guard Self.box(in: pane.screen(), holds: text) else { return .typedNotSubmitted }
        pane.pressReturn()
        if await turnStarts(in: pane) { return .sent }
        guard Self.box(in: pane.screen(), holds: text) else { return .requeued }
        pane.pressReturn()
        return await turnStarts(in: pane) ? .sent : .requeued
    }

    private func turnStarts(in pane: OrcaTypingPane) async -> Bool {
        var waited: TimeInterval = 0
        while !pane.turnStarted, waited < Self.turnWait {
            await sleep(Self.poll)
            waited += Self.poll
        }
        return pane.turnStarted
    }

    /// Whether Claude's input box on `screen` holds `text` and nothing else.
    /// Spacing aside, since the box wraps and indents long lines; or Claude's
    /// own "[Pasted text #1 +12 lines]" standing in for it alone.
    static func box(in screen: String, holds text: String) -> Bool {
        guard let typed = boxText(in: screen) else { return false }
        if typed.range(of: #"^\[Pasted text #\d+( \+\d+ lines)?\]$"#, options: .regularExpression) != nil { return true }
        let squeezed = { (text: String) in
            String(String.UnicodeScalarView(text.unicodeScalars.filter {
                !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
            }))
        }
        return !squeezed(text).isEmpty && squeezed(typed) == squeezed(text)
    }

    /// What's typed in Claude's input box on `screen`, faint text left out,
    /// lines joined by newlines; nil when no box shows or Claude works.
    static func boxText(in screen: String) -> String? {
        guard TicketDelivery.input(in: screen) != .none else { return nil }
        let lines = TicketDelivery.lines(of: screen)
        guard let row = lines.indices.last(where: {
            $0 > 0 && lines[$0].text.hasPrefix("❯") && TicketDelivery.isRule(lines[$0 - 1].text)
        }) else { return nil }
        let close = lines[(row + 1)...].firstIndex { TicketDelivery.isRule($0.text) } ?? lines.endIndex
        let first = lines[row].bright.hasPrefix("❯") ? String(lines[row].bright.dropFirst()) : lines[row].bright
        return ([first] + lines[(row + 1)..<close].map(\.bright))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A canvas pane, read through the tmux session it shows when it has one,
/// so faint suggestion text isn't taken for typing.
@MainActor
final class OrcaSurfacePane: OrcaTypingPane {
    private weak var view: Ghostty.SurfaceView?
    private let session: String?
    private var watch: AnyCancellable?
    private(set) var turnStarted = false
    let id: UUID

    init(_ view: Ghostty.SurfaceView, session: String?) {
        self.view = view
        self.session = session
        id = view.id
    }

    func screen() -> String {
        view.map { TicketDelivery.screen(of: $0, session: session) } ?? ""
    }

    var isWorking: Bool { !ClaudeRuntime.shared.phase(id).isOff }

    func write(_ text: String) -> Bool {
        view?.surfaceModel?.perform(action: TicketDelivery.textAction(text)) ?? false
    }

    func pressReturn() {
        let id = id
        watch = watch ?? ClaudeRuntime.shared.$phases.sink { [weak self] phases in
            guard phases[id] != nil else { return }
            MainActor.assumeIsolated { self?.turnStarted = true }
        }
        guard let model = view?.surfaceModel else { return }
        model.sendKeyEvent(Ghostty.Input.KeyEvent(key: .enter, action: .press, mods: []))
        model.sendKeyEvent(Ghostty.Input.KeyEvent(key: .enter, action: .release, mods: []))
    }
}
#endif
