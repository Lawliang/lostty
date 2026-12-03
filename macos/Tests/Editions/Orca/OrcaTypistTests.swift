#if os(macOS)
import Foundation
import Testing
@testable import Lostty

/// A Claude pane whose box holds what was written, and whose turn starts
/// on the Returns listed in `turnOn`.
@MainActor
private final class FakePane: OrcaTypingPane {
    let id = UUID()
    var box = ""
    var isWorking = false
    var turnStarted = false
    var writes: [String] = []
    var returns = 0
    /// Which Returns (1-based) start a turn and clear the box.
    var turnOn: Set<Int> = [1]
    /// Run right after the write lands: the owner typing too, say.
    var afterWrite: (FakePane) -> Void = { _ in }
    /// Run on a Return that starts no turn.
    var onIdleReturn: (FakePane) -> Void = { _ in }

    func screen() -> String {
        let rule = String(repeating: "─", count: 60)
        let lines = box.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
            (index == 0 ? "❯\u{00A0}" : "  ") + line
        }
        return (["⏺ Done.", "", rule] + (lines.isEmpty ? ["❯\u{00A0}"] : lines) + [rule, "  ? for shortcuts", ""])
            .joined(separator: "\n")
    }

    func write(_ text: String) -> Bool {
        writes.append(text)
        box += text
        afterWrite(self)
        return true
    }

    func pressReturn() {
        returns += 1
        turnStarted = false
        if turnOn.contains(returns) {
            turnStarted = true
            box = ""
        } else {
            onIdleReturn(self)
        }
    }
}

@MainActor
struct OrcaTypistTests {
    private let typist = OrcaTypist(sleep: { _ in await Task.yield() })

    @Test func anIdleEmptyBoxTakesTheTextAndOneReturnStartsTheTurn() async {
        let pane = FakePane()
        #expect(await typist.type("TB-7 · Login: Add the button", into: pane) == .sent)
        #expect(pane.writes == ["TB-7 · Login: Add the button"])
        #expect(pane.returns == 1)
    }

    @Test func nothingIsTypedIntoABusyOrHalfTypedPane() async {
        let working = FakePane()
        working.isWorking = true
        let typed = FakePane()
        typed.box = "ok, keep go"
        #expect(await typist.type("news", into: working) == .refused)
        #expect(await typist.type("news", into: typed) == .refused)
        #expect(working.writes.isEmpty && typed.writes.isEmpty)
    }

    @Test func oneTypingAtATimePerPane() async {
        let pane = FakePane()
        pane.turnOn = []
        pane.onIdleReturn = { $0.box = "" }
        let first = typist.start("first", into: pane)
        #expect(first != nil)
        pane.box = ""
        #expect(typist.start("second", into: pane) == nil)
        _ = await first?.value
        #expect(pane.writes == ["first"])
    }

    @Test func returnIsSkippedWhenTheBoxNoLongerHoldsExactlyTheText() async {
        let pane = FakePane()
        pane.afterWrite = { $0.box += " and the owner's words" }
        #expect(await typist.type("TB-7 · Login: Add the button", into: pane) == .typedNotSubmitted)
        #expect(pane.returns == 0)
    }

    @Test func aSwallowedReturnIsPressedOnceMoreWhileTheTextWaits() async {
        let pane = FakePane()
        pane.turnOn = [2]
        #expect(await typist.type("Lostty: TB-8 · Login is blocked.", into: pane) == .sent)
        #expect(pane.returns == 2)
    }

    @Test func noTurnAndTheTextGoneGivesItBack() async {
        let pane = FakePane()
        pane.turnOn = []
        pane.onIdleReturn = { $0.box = "" }
        #expect(await typist.type("TB-7 · Login: Add the button", into: pane) == .requeued)
        #expect(pane.returns == 1)
    }

    @Test func noTurnAfterTheSecondReturnGivesItBack() async {
        let pane = FakePane()
        pane.turnOn = []
        #expect(await typist.type("TB-7 · Login: Add the button", into: pane) == .requeued)
        #expect(pane.returns == 2)
    }

    @Test func theBoxHoldsTheTextWrappedOrCollapsedButNotWithMore() {
        let rule = String(repeating: "─", count: 40)
        let screen = { (box: [String]) in (["", rule] + box + [rule]).joined(separator: "\n") }
        let text = "TB-7 · Login: Add a \"Continue with Google\" button\n\nWhen it's done, run review"
        let wrapped = screen(["❯ TB-7 · Login: Add a \"Continue with", "  Google\" button", "", "  When it's done, run review"])
        #expect(OrcaTypist.box(in: wrapped, holds: text))
        #expect(OrcaTypist.box(in: screen(["❯ [Pasted text #1 +3 lines]"]), holds: text))
        #expect(!OrcaTypist.box(in: screen(["❯ TB-7 · Login: Add a \"Continue with Google\" button", "  When it's done, run review now"]), holds: text))
        #expect(!OrcaTypist.box(in: screen(["❯ \u{1B}[2mTB-7 · Login: Add a \"Continue with Google\" button When it's done, run review\u{1B}[0m"]), holds: text))
        #expect(!OrcaTypist.box(in: screen(["❯ "]), holds: ""))
    }
}
#endif
