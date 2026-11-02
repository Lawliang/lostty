#if os(macOS)
import Foundation
import Testing
@testable import Lostty

@MainActor
struct OrcaAgentStateTests {
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    let clock = Clock()
    let pane = UUID()

    func makeRuntime() -> ClaudeRuntime {
        let clock = self.clock
        return ClaudeRuntime(now: { clock.now }, schedule: { _, _ in })
    }

    func send(_ runtime: ClaudeRuntime, _ json: String) {
        runtime.userVarChanged(pane, name: "LOSTTY_CLAUDE", value: json)
    }

    // MARK: - Why it waits

    @Test func eachWaitHasItsOwnWords() {
        #expect(PaneWait.permission.readyText == "Needs your OK")
        #expect(PaneWait.question.readyText == "Has a question")
        #expect(PaneWait.failed.readyText == "Failed")
        #expect(PaneWait.finished.readyText == "Ready for response")
    }

    @Test func aPermissionWaitIsKeptWithWhatItAsksUntilClaudeWorksAgain() {
        let runtime = makeRuntime()
        runtime.focusChanged(pane, focused: false)
        send(runtime, #"{"v":1,"state":"busy","from":"claude"}"#)
        send(runtime, #"{"v":1,"state":"idle","wait":"permission","action":"Run the tests","from":"claude"}"#)
        #expect(runtime.waits[pane] == .permission)
        #expect(runtime.actions[pane] == "Run the tests")
        #expect(runtime.awaiting.contains(pane))
        // Seeing it doesn't answer it.
        runtime.focusChanged(pane, focused: true)
        #expect(runtime.waits[pane] == .permission)
        // The owner approves: the call's PostToolUse says Claude works again.
        send(runtime, #"{"v":1,"state":"tool","action":"Run the tests","from":"claude"}"#)
        #expect(runtime.waits[pane] == nil)
        #expect(!runtime.phase(pane).isOff)
    }

    @Test func aQuestionAsksTheOwnerAndShowsTheQuestion() {
        let runtime = makeRuntime()
        send(runtime, #"{"v":1,"state":"busy"}"#)
        send(runtime, #"{"v":1,"state":"idle","wait":"question","action":"Asking: Red or blue?"}"#)
        #expect(runtime.waits[pane] == .question)
        #expect(runtime.actions[pane] == "Asking: Red or blue?")
    }

    @Test func aStopWithNoReasonIsFinishedAndAPromptClearsIt() {
        let runtime = makeRuntime()
        send(runtime, #"{"v":1,"state":"busy"}"#)
        send(runtime, #"{"v":1,"state":"idle"}"#)
        #expect(runtime.waits[pane] == .finished)
        send(runtime, #"{"v":1,"state":"busy"}"#)
        #expect(runtime.waits[pane] == nil)
        send(runtime, #"{"v":1,"state":"exit"}"#)
        #expect(runtime.waits[pane] == nil)
    }

    @Test func aFailedTurnEndsTheRequestButAQuestionDoesNot() {
        let runtime = makeRuntime()
        var ended: [UUID] = []
        runtime.requestEnded = { id, _, _ in ended.append(id) }
        send(runtime, #"{"v":1,"state":"busy"}"#)
        send(runtime, #"{"v":1,"state":"idle","wait":"question","transcript":"/t.jsonl"}"#)
        #expect(ended.isEmpty)
        send(runtime, #"{"v":1,"state":"tool","action":"AskUserQuestion"}"#)
        send(runtime, #"{"v":1,"state":"idle","wait":"failed","transcript":"/t.jsonl"}"#)
        #expect(ended == [pane])
        #expect(runtime.waits[pane] == .failed)
        #expect(runtime.actions[pane] == nil)
    }

    @Test func theAgentComesFromTheMessage() {
        let runtime = makeRuntime()
        var seen: [HookAgent?] = []
        runtime.agentSeen = { _, agent in seen.append(agent) }
        send(runtime, #"{"v":1,"state":"start","from":"codex"}"#)
        // A Codex session starting changes nothing on the card.
        #expect(runtime.phase(pane).isOff)
        send(runtime, #"{"v":1,"state":"busy","from":"codex"}"#)
        #expect(seen == [.codex, .codex])
        #expect(ClaudeMessage.agentKind(#"{"v":1,"state":"busy"}"#) == nil)
        #expect(ClaudeMessage.agentKind(#"{"v":1,"state":"tool","action":"x","from":"codex"}"#) == .codex)
    }

    @Test func aRestartHandsTheWaitOn() {
        let runtime = makeRuntime()
        runtime.focusChanged(pane, focused: false)
        send(runtime, #"{"v":1,"state":"busy"}"#)
        send(runtime, #"{"v":1,"state":"idle","wait":"failed"}"#)
        let carried = runtime.carry()
        let next = makeRuntime()
        next.restore(carried, at: clock.now)
        #expect(next.waits[pane] == .failed)
        #expect(next.awaiting.contains(pane))
        #expect(next.restoredAt == clock.now)
    }

    // MARK: - Attention

    @Test func attentionFollowsWhatTheAgentNeeds() {
        let racing = TracePhase.racing(since: clock.now)
        #expect(AgentAttention.of(phase: .off, awaiting: false, wait: .permission, quietSince: nil) == .needsPermission)
        #expect(AgentAttention.of(phase: .off, awaiting: false, wait: .failed, quietSince: nil) == .failed)
        #expect(AgentAttention.of(phase: .off, awaiting: false, wait: .question, quietSince: nil) == .needsYou)
        #expect(AgentAttention.of(phase: .off, awaiting: true, wait: .finished, quietSince: nil) == .needsYou)
        #expect(AgentAttention.of(phase: .off, awaiting: false, wait: .finished, quietSince: nil) == .done)
        #expect(AgentAttention.of(phase: racing, awaiting: false, wait: nil, quietSince: nil) == .working)
        #expect(AgentAttention.of(phase: racing, awaiting: false, wait: nil, quietSince: clock.now) == .quiet(since: clock.now))
        #expect(AgentAttention.of(phase: .off, awaiting: false, wait: nil, quietSince: nil) == nil)
    }

    @Test func aZoneShowsItsMostUrgentPane() {
        let old = clock.now.addingTimeInterval(-7200)
        let all: [AgentAttention] = [.done, .working, .quiet(since: clock.now), .needsYou, .failed, .needsPermission]
        #expect(AgentAttention.rollup(all) == .needsPermission)
        #expect(AgentAttention.rollup([.done, .needsYou, .failed]) == .failed)
        #expect(AgentAttention.rollup([.working, .needsYou]) == .needsYou)
        #expect(AgentAttention.rollup([.done, .quiet(since: clock.now), .working]) == .working)
        #expect(AgentAttention.rollup([.quiet(since: clock.now), .quiet(since: old)]) == .quiet(since: old))
        #expect(AgentAttention.rollup([AgentAttention]()) == nil)
    }

    @Test func theModelListsOnlyPanesWithAnAgent() {
        let other = UUID()
        let idle = UUID()
        let byPane = AgentAttentionModel.attention(
            phases: [pane: .racing(since: clock.now)], awaiting: [other], waits: [other: .question, idle: .finished],
            quiet: [:])
        #expect(byPane == [pane: .working, other: .needsYou, idle: .done])
    }

    // MARK: - Quiet lights

    @Test func aLightWithNoNewsForHalfAnHourIsQuietNeverDone() {
        let runtime = makeRuntime()
        send(runtime, #"{"v":1,"state":"agents"}"#)
        let start = clock.now
        let later = start.addingTimeInterval(AgentStaleness.after - 1)
        #expect(AgentStaleness.quiet(phases: runtime.phases, heard: runtime.heard, now: later).isEmpty)
        let quietAt = start.addingTimeInterval(AgentStaleness.after)
        let quiet = AgentStaleness.quiet(phases: runtime.phases, heard: runtime.heard, now: quietAt)
        #expect(quiet == [pane: start])
        #expect(AgentAttention.of(phase: runtime.phase(pane), awaiting: false, wait: nil, quietSince: quiet[pane])
            == .quiet(since: start))
        #expect(AgentStaleness.label(since: start, now: start.addingTimeInterval(34 * 60)) == "no update in 34m")
        #expect(AgentStaleness.label(since: start, now: start.addingTimeInterval(3 * 3600)) == "no update in 3h")
    }

    @Test func aHookOrTheWorkingLineVouchesForTheLight() {
        let runtime = makeRuntime()
        send(runtime, #"{"v":1,"state":"busy"}"#)
        clock.now = clock.now.addingTimeInterval(20 * 60)
        send(runtime, #"{"v":1,"state":"tool","action":"Editing a.swift"}"#)
        clock.now = clock.now.addingTimeInterval(20 * 60)
        #expect(AgentStaleness.quiet(phases: runtime.phases, heard: runtime.heard, now: clock.now).isEmpty)
        clock.now = clock.now.addingTimeInterval(15 * 60)
        runtime.confirmWorking(pane)
        clock.now = clock.now.addingTimeInterval(20 * 60)
        #expect(AgentStaleness.quiet(phases: runtime.phases, heard: runtime.heard, now: clock.now).isEmpty)
    }

    // MARK: - While Lostty was down

    @Test func theTmuxListingGivesEachPaneItsNewestRecord() {
        let other = UUID()
        let listing = """
            \(pane.uuidString)\t{"state":"busy","from":"claude","at":100}
            \(pane.uuidString)\t{"state":"idle","wait":"permission","from":"claude","at":200}
            \(other.uuidString)\t
            not-a-pane\t{"state":"busy","at":1}
            """
        let records = OrcaHookSeed.parse(listing)
        #expect(records.count == 1)
        #expect(records[pane]?.claudeState == .idle)
        #expect(records[pane]?.paneWait == .permission)
        #expect(records[pane]?.date == Date(timeIntervalSince1970: 200))
    }

    @Test func onlyRecordsAfterTheLastLosttyWasAliveCount() {
        let alive = Date(timeIntervalSince1970: 500)
        let restart = Date(timeIntervalSince1970: 700)
        #expect(OrcaHookSeed.cutoff(lastAlive: alive, restoredAt: restart) == restart)
        #expect(OrcaHookSeed.cutoff(lastAlive: alive, restoredAt: nil) == alive)
        #expect(OrcaHookSeed.cutoff(lastAlive: nil, restoredAt: nil) == .distantFuture)
    }

    @Test func aSeedPutsBackAWaitUnlessAHookSpokeSince() {
        let runtime = makeRuntime()
        let at = clock.now.addingTimeInterval(-60)
        runtime.seed(pane, state: .idle, wait: .permission, at: at)
        #expect(runtime.waits[pane] == .permission)
        #expect(runtime.awaiting.contains(pane))
        #expect(runtime.heard[pane] == at)

        let live = UUID()
        runtime.userVarChanged(live, name: "LOSTTY_CLAUDE", value: #"{"v":1,"state":"busy"}"#)
        runtime.seed(live, state: .idle, wait: .failed, at: at)
        #expect(runtime.waits[live] == nil)
        #expect(!runtime.phase(live).isOff)

        let working = UUID()
        runtime.seed(working, state: .agents, wait: nil, at: at)
        #expect(runtime.phase(working) == .racing(since: at, subagents: true))
    }
}
#endif
