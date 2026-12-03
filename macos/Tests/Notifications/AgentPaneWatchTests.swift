#if os(macOS)
import Testing
@testable import Lostty

struct AgentPaneWatchTests {
    @Test func findsGeminiAndCodexInThisAppsPanes() {
        let output = [
            "41\tantigravity\t/dev/ttys001",
            "41\tnode\t/dev/ttys002",
            "41\tnode\t/dev/ttys003",
            "41\tzsh\t/dev/ttys004",
            "99\tcodex\t/dev/ttys005",
            "\tantigravity\t/dev/ttys006",
        ].joined(separator: "\n")
        let lines = ["/dev/ttys002": "node /opt/homebrew/bin/codex", "/dev/ttys003": "node server.js"]
        let found = AgentPaneWatch.running(output, ownedBy: 41, processes: { lines[$0] ?? "" })
        #expect(found == [.agy, .codex])
    }

    @Test func aShellOrAnotherAppsPaneIsNoAgent() {
        let found = AgentPaneWatch.running("41\tzsh\t/dev/ttys004\n99\tantigravity\t/dev/ttys005", ownedBy: 41, processes: { _ in "" })
        #expect(found.isEmpty)
    }
}
#endif
