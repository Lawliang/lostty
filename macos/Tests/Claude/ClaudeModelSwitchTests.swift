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
        var sent: [String] = []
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
            stash: { _ in fake.sent.append("ctrl-s"); return true },
            type: { _, text in fake.sent.append(text); return true },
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
        #expect(switches.queued[pane] == sonnet)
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
        #expect(switches.queued[pane] == sonnet)
        fake.idle = nil
        fake.runLater()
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
#endif
