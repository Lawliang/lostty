#if os(macOS)
import Foundation
import Testing
@testable import Lostty

struct OrcaUsageTests {
    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("orca-usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A stand-in `claude` that answers like `-p --output-format json` on Haiku.
    func fakeClaude(in dir: URL, answer: String) throws -> String {
        let script = dir.appendingPathComponent("claude")
        let reply = #"{"type":"result","is_error":false,"result":"\#(answer)","#
            + #""modelUsage":{"claude-haiku-5-5":{"inputTokens":120,"outputTokens":6}}}"#
        try "#!/bin/sh\ncat >/dev/null\necho '\(reply)'\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script.path
    }

    @Test func aRecapTitleRunIsCountedAsATabTitleNotAsNotes() async throws {
        let dir = try tempDir()
        let claude = try fakeClaude(in: dir, answer: "Branches panel summaries")
        let ledger = UsageLedger(url: dir.appendingPathComponent("ledger.json"))
        let title = await RecapTitles.title("※ recap: summaries in the Branches panel", kind: .claude(claude), ledger: ledger)
        #expect(title == "Branches panel summaries")
        #expect(ledger.runs().map(\.source) == [.recapTitle])
        #expect(ledger.runs().first?.tokens["claude-haiku-5-5"] == TokenCounts(input: 120, output: 6))
    }

    @Test func theObserverStillCountsAsNotes() async throws {
        let dir = try tempDir()
        let claude = try fakeClaude(in: dir, answer: "{}")
        let ledger = UsageLedger(url: dir.appendingPathComponent("ledger.json"))
        _ = await Summarizer.run(.claude(claude), prompt: "notes", handle: RunHandle(), ledger: ledger)
        #expect(ledger.runs().map(\.source) == [.observer])
    }

    @MainActor
    @Test func theBreakdownSplitsLosttysPartBySource() async throws {
        let dir = try tempDir()
        let now = Date()
        let core = UsageLedger(url: dir.appendingPathComponent("core.json"))
        let edition = UsageLedger(url: dir.appendingPathComponent("edition.json"))
        core.record(["claude-haiku-5-5": TokenCounts(input: 300)], source: .observer, at: now - 60)
        edition.record(["claude-haiku-5-5": TokenCounts(input: 100)], source: .recapTitle, at: now - 60)
        let runtime = UsageBreakdownRuntime(ledger: core, editionLedger: edition, counter: UsageCounter(), now: { now })
        await runtime.refresh()?.value
        let usage = ClaudeUsageRuntime(defaults: UserDefaults(suiteName: "OrcaUsageTests-\(UUID().uuidString)")!, now: { now })
        let reset = Int(now.timeIntervalSince1970) + 3600
        usage.userVarChanged(UUID(), name: "LOSTTY_USAGE", value: #"{"v":1,"five":{"pct":8,"reset":\#(reset)},"week":{"pct":8,"reset":\#(reset + 86400)}}"#)
        #expect(runtime.line(.session, usage: usage) == "Claude Code ≈ 0 · Lostty ≈ 8 (notes ≈ 6, tab titles ≈ 2)")
    }

    @Test func oneSourceAloneAddsNoSplit() {
        #expect(UsageBreakdown(claudeCode: 5, lostty: 2, losttyBySource: [.observer: 2]).text
            == "Claude Code ≈ 5 · Lostty ≈ 2")
        #expect(UsageBreakdown(claudeCode: 5, lostty: 2, losttyBySource: [.observer: 1.7, .branchSummary: 0.3]).text
            == "Claude Code ≈ 5 · Lostty ≈ 2 (notes ≈ 2, branch summaries <1)")
    }

    @Test func theEditionKeepsItsOwnLedgerFile() {
        #expect(OrcaUsage.ledgerURL.path.hasSuffix("Lostty/editions/orca/usage-ledger.json"))
        #expect(OrcaUsage.ledgerURL != UsageLedger.defaultURL)
    }
}
#endif
