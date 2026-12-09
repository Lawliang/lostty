#if os(macOS)
import Foundation
import LosttyRemote
import Testing
@testable import Lostty

struct ClaudeModelSwitchTests {
    @Test func readsTheCatalogInOrder() {
        let json = #"""
        {"catalog": {"config": {"models": [
            {"id": "claude-opus-5-5", "name": "Opus 5.5"},
            {"id": "claude-fable-5-2", "name": "Fable 5.2"},
            {"id": "claude-opus-5-5", "name": "Again"},
            {"id": "bad id; rm", "name": "Bad"},
            {"id": "claude-x"}
        ]}}}
        """#
        #expect(ClaudeModelSwitch.models(fromCatalog: Data(json.utf8)) == [
            AgentModel(id: "claude-opus-5-5", name: "Opus 5.5"),
            AgentModel(id: "claude-fable-5-2", name: "Fable 5.2"),
            AgentModel(id: "claude-x", name: "claude-x"),
        ])
    }

    @Test func noCatalogFallsBackToTheAliases() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(ClaudeModelSwitch.models(in: folder) == TerminalAgent.claude.fallbackModels)
    }
}

@MainActor
struct ClaudeModelQueueTests {
    let pane = UUID()
    let sonnet = AgentModel(id: "claude-sonnet-5-5", name: "Sonnet 5.5")

    /// A pane the test runs by hand: what Claude is doing, what's in its
    /// box, and every key Lostty sent it, in order.
    final class Pane {
        var idle: Bool? = true
        var input = TicketDelivery.Input.empty
        var draft = TicketDelivery.Draft.empty
        var asks = false
        var sent: [String] = []
        var switched: [UUID: ClaudeModelQueue.Switch] = [:]
        var later: [@MainActor () -> Void] = []

        @MainActor
        func runLater() {
            let work = later
            later = []
            work.forEach { $0() }
        }
    }

    func queue(_ fake: Pane) -> ClaudeModelQueue {
        ClaudeModelQueue(hands: .init(
            idle: { _ in fake.idle },
            input: { _ in fake.input },
            draft: { _, _ in fake.draft },
            keys: { _, keys in
                fake.sent.append([ClaudeModelQueue.stashKey: "ctrl-s", ClaudeModelQueue.cutKeys: "cut",
                                  ClaudeModelQueue.pasteKey: "paste", ClaudeModelQueue.returnKey: "return"][keys] ?? keys)
                return true
            },
            type: { _, text in fake.sent.append(text); return true },
            asksToSwitch: { _ in fake.asks },
            switched: { pane, next in fake.switched[pane] = next },
            schedule: { _, work in fake.later.append(work) }))
    }

    @Test func anIdleClaudeSwitchesAtOnce() {
        let fake = Pane()
        let switches = queue(fake)
        switches.pick(sonnet, in: pane, current: "Opus 5.5")
        #expect(fake.sent == ["/model claude-sonnet-5-5"])
        #expect(switches.queued.isEmpty)
    }

    @Test func aWorkingClaudeSwitchesOnceItsTurnEnds() {
        let fake = Pane()
        fake.idle = false
        let switches = queue(fake)
        switches.pick(sonnet, in: pane, current: "Opus 5.5")
        #expect(fake.sent.isEmpty)
        #expect(switches.queued[pane]?.model == sonnet)
        fake.runLater()
        #expect(fake.sent.isEmpty)
        fake.idle = true
        fake.runLater()
        #expect(fake.sent == ["/model claude-sonnet-5-5"])
        #expect(switches.queued.isEmpty)
    }

    @Test func typedTextIsStashedAndTheSwitchTypedAfter() {
        let fake = Pane()
        fake.input = .typed
        let switches = queue(fake)
        switches.pick(sonnet, in: pane, current: "Opus 5.5")
        #expect(fake.sent == ["ctrl-s"])
        fake.runLater()
        #expect(fake.sent == ["ctrl-s", "/model claude-sonnet-5-5"])
        #expect(switches.queued.isEmpty)
    }

    @Test func noInputBoxWaitsAndAGonePaneDropsTheSwitch() {
        let fake = Pane()
        fake.input = .none
        let switches = queue(fake)
        switches.pick(sonnet, in: pane, current: "Opus 5.5")
        fake.runLater()
        #expect(fake.sent.isEmpty)
        #expect(switches.queued[pane]?.model == sonnet)
        fake.idle = nil
        fake.runLater()
        #expect(switches.queued.isEmpty)
    }

    @Test func claudesSwitchQuestionIsAnsweredYes() {
        let fake = Pane()
        let switches = queue(fake)
        switches.pick(sonnet, in: pane, current: "Opus 5.5")
        fake.runLater()
        #expect(fake.sent == ["/model claude-sonnet-5-5"])
        fake.asks = true
        fake.runLater()
        #expect(fake.sent == ["/model claude-sonnet-5-5", "return"])
        fake.runLater()
        #expect(fake.sent == ["/model claude-sonnet-5-5", "return"])
    }

    @Test func noQuestionMeansNoReturnAfterAFewLooks() {
        let fake = Pane()
        let switches = queue(fake)
        switches.pick(sonnet, in: pane, current: "Opus 5.5")
        for _ in 0...ClaudeModelQueue.confirmTries { fake.runLater() }
        #expect(fake.sent == ["/model claude-sonnet-5-5"])
        fake.asks = true
        fake.runLater()
        #expect(fake.sent == ["/model claude-sonnet-5-5"])
    }

    @Test func theQuestionIsReadOffTheScreen() {
        let dialog = "Switch model?\nYour next response will be slower and use more tokens\n❯ 1. Yes, switch to Sonnet 5.5\n  2. No, go back"
        #expect(ClaudeModelQueue.asksToSwitch(in: dialog))
        #expect(!ClaudeModelQueue.asksToSwitch(in: "❯ /model claude-sonnet-5-5"))
    }

    let luna = AgentModel(id: "gpt-6-luna", name: "GPT-6-Luna")

    @Test func anIdleCodexSwitchesAtOnceAndTheBarLearnsItsModel() {
        let fake = Pane()
        fake.input = .none
        let switches = queue(fake)
        switches.pick(luna, in: pane, agent: .codex, current: "GPT-6.1-Sol")
        #expect(fake.sent == ["/model gpt-6-luna"])
        #expect(fake.switched[pane] == .init(model: luna, agent: .codex))
    }

    @Test func oneTypedLineIsCutAndPastedBackAroundTheSwitch() {
        let fake = Pane()
        fake.draft = .line
        let switches = queue(fake)
        switches.pick(luna, in: pane, agent: .agy, current: "Gemini 4 Neon (High)")
        #expect(fake.sent == ["cut"])
        fake.runLater()
        #expect(fake.sent == ["cut", "/model gpt-6-luna"])
        fake.runLater()
        #expect(fake.sent == ["cut", "/model gpt-6-luna", "paste"])
    }

    @Test func severalTypedLinesWaitForAnEmptyBox() {
        let fake = Pane()
        fake.draft = .lines
        let switches = queue(fake)
        switches.pick(luna, in: pane, agent: .codex, current: "GPT-6.1-Sol")
        fake.runLater()
        #expect(fake.sent.isEmpty)
        #expect(switches.queued[pane]?.model == luna)
        fake.draft = .empty
        fake.runLater()
        #expect(fake.sent == ["/model gpt-6-luna"])
        #expect(switches.queued.isEmpty)
    }

    @Test func pickingTheCurrentModelOrCancellingDropsAWaitingSwitch() {
        let fake = Pane()
        fake.idle = false
        let switches = queue(fake)
        switches.pick(sonnet, in: pane, current: "Opus 5.5")
        switches.pick(AgentModel(id: "claude-opus-5-5", name: "Opus 5.5"), in: pane, current: "Opus 5.5")
        #expect(switches.queued.isEmpty)
        switches.pick(sonnet, in: pane, current: "Opus 5.5")
        switches.cancel(pane)
        fake.idle = true
        fake.runLater()
        #expect(fake.sent.isEmpty)
    }
}

struct AgentDraftTests {
    @Test func codexAndGeminiHooksNameTheirModel() {
        #expect(ClaudeMessage.model(#"{"v":1,"state":"idle","kind":"codex","model":"gpt-6.1-sol"}"#) == "gpt-6.1-sol")
        #expect(ClaudeMessage.model(#"{"v":1,"state":"busy","kind":"agy","model":"a b"}"#) == nil)
        #expect(ClaudeMessage.model(#"{"v":1,"state":"busy"}"#) == nil)
    }

    let rule = String(repeating: "─", count: 40)

    @Test func codexBoxEmptyOneLineOrMore() {
        let footer = "  GPT-6.1-Sol low · ~/agent-test"
        let empty = "› earlier prompt\n\n• reply\n\n› Ask Codex to do anything\n\n\(footer)"
        #expect(TicketDelivery.draft(in: empty, of: .codex) == .empty)
        let faint = "\u{1B}[1m›\u{1B}[0m \u{1B}[2mAsk a follow-up question\u{1B}[0m\n\n\(footer)"
        #expect(TicketDelivery.draft(in: faint, of: .codex) == .empty)
        #expect(TicketDelivery.draft(in: "› one line draft\n\n\(footer)", of: .codex) == .line)
        #expect(TicketDelivery.draft(in: "› one line draft\n  second line\n\n\(footer)", of: .codex) == .lines)
    }

    @Test func codexPickerAndAShellAreNoBox() {
        let picker = "  Select Model and Effort\n› 2. GPT-6.1-Sol (current)  Previous generation\n\n  enter select · esc back"
        #expect(TicketDelivery.draft(in: picker, of: .codex) == .none)
        #expect(TicketDelivery.draft(in: "~/agent-test $ ls\n~/agent-test $", of: .codex) == .none)
    }

    @Test func geminiBoxEmptyOneLineOrMore() {
        let footer = "? for shortcuts                auto · Gemini 4 Neon · high"
        let empty = "\(rule)\n> Auto mode: edits & safe commands auto-approved (shift+tab to cycle)\n\(rule)\n\(footer)"
        #expect(TicketDelivery.draft(in: empty, of: .agy) == .empty)
        #expect(TicketDelivery.draft(in: "\(rule)\n>\n\(rule)\n\(footer)", of: .agy) == .empty)
        #expect(TicketDelivery.draft(in: "\(rule)\n> one line draft\n\(rule)\n\(footer)", of: .agy) == .line)
        #expect(TicketDelivery.draft(in: "\(rule)\n> one\n  two\n\(rule)\n\(footer)", of: .agy) == .lines)
        #expect(TicketDelivery.draft(in: "> Yes, I trust this folder\n  No, exit", of: .agy) == .none)
    }
}
#endif
