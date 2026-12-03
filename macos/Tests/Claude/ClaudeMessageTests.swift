#if os(macOS)
import Foundation
import Testing
@testable import Lostty

/// The core base64-decodes SetUserVar values (Surface.decodeUserVar), so
/// the app receives the JSON text itself.
struct ClaudeMessageTests {
    @Test func decodesEachState() {
        #expect(ClaudeMessage.decode(#"{"v":1,"state":"busy"}"#) == .busy)
        #expect(ClaudeMessage.decode(#"{"v":1,"state":"idle"}"#) == .idle)
        #expect(ClaudeMessage.decode(#"{"v":1,"state":"exit"}"#) == .exit)
    }

    @Test func ignoresExtraFields() {
        #expect(ClaudeMessage.decode(#"{"v":1,"state":"busy","tokens":42}"#) == .busy)
    }

    @Test func rejectsUnknownVersionStateAndGarbage() {
        #expect(ClaudeMessage.decode(#"{"v":2,"state":"busy"}"#) == nil)
        #expect(ClaudeMessage.decode(#"{"v":1,"state":"thinking"}"#) == nil)
        #expect(ClaudeMessage.decode(#"{"state":"busy"}"#) == nil)
        #expect(ClaudeMessage.decode("[1]") == nil)
        #expect(ClaudeMessage.decode("eyJ2IjoxLCJzdGF0ZSI6ImJ1c3kifQ==") == nil)
        #expect(ClaudeMessage.decode("") == nil)
    }

    @Test func readsAToolCallsAction() {
        // Exact JSON `+claude-state tool` encodes (see protocol.zig).
        #expect(ClaudeMessage.action(#"{"v":1,"state":"tool","action":"Editing Foo.swift"}"#) == "Editing Foo.swift")
        #expect(ClaudeMessage.decode(#"{"v":1,"state":"tool","action":"Editing Foo.swift"}"#) == nil)
        #expect(ClaudeMessage.action(#"{"v":1,"state":"tool","action":""}"#) == nil)
        #expect(ClaudeMessage.action(#"{"v":1,"state":"busy","action":"x"}"#) == nil)
        #expect(ClaudeMessage.action(#"{"v":2,"state":"tool","action":"x"}"#) == nil)
    }

    @Test func readsAMessageKeptInsideTheZone() {
        let kept = #"{"v":1,"state":"tool","action":"SendMessage","denied":"lostty-a9"}"#
        #expect(ClaudeMessage.denied(kept) == "lostty-a9")
        #expect(ClaudeMessage.action(kept) == "SendMessage")
        #expect(ClaudeMessage.decode(kept) == nil)
        #expect(ClaudeMessage.denied(#"{"v":1,"state":"tool","action":"SendMessage"}"#) == nil)
        #expect(ClaudeMessage.denied(#"{"v":1,"state":"tool","denied":""}"#) == nil)
        #expect(ClaudeMessage.denied(#"{"v":1,"state":"busy","denied":"x"}"#) == nil)
        #expect(ClaudeMessage.denied(#"{"v":2,"state":"tool","denied":"x"}"#) == nil)
    }

    @Test func readsAPermissionWait() {
        #expect(ClaudeMessage.wait(#"{"v":1,"state":"idle","wait":"permission"}"#) == .permission)
        #expect(ClaudeMessage.decode(#"{"v":1,"state":"idle","wait":"permission"}"#) == .idle)
        #expect(ClaudeMessage.wait(#"{"v":1,"state":"idle"}"#) == nil)
        #expect(ClaudeMessage.wait(#"{"v":1,"state":"idle","wait":"bored"}"#) == nil)
    }

    @Test func readsAStopsPendingWork() {
        #expect(ClaudeMessage.pending(#"{"v":1,"state":"idle","pending":true}"#) == true)
        #expect(ClaudeMessage.pending(#"{"v":1,"state":"agents","pending":false}"#) == false)
        #expect(ClaudeMessage.pending(#"{"v":1,"state":"idle","permission":true}"#) == nil)
    }

    @Test func matchesTheZigEncoder() {
        // Exact JSON `+claude-state busy` encodes (see protocol.zig).
        #expect(ClaudeMessage.decode(#"{"v":1,"state":"busy"}"#) == .busy)
    }

    @Test func readsAnIdlesTranscript() {
        // Exact JSON `+claude-state idle` encodes (see protocol.zig).
        #expect(ClaudeMessage.transcript(#"{"v":1,"state":"idle","transcript":"/Users/a/.claude/projects/p/s.jsonl"}"#)
            == "/Users/a/.claude/projects/p/s.jsonl")
        #expect(ClaudeMessage.transcript(#"{"v":1,"state":"idle","wait":"permission","transcript":"/t.jsonl"}"#) == "/t.jsonl")
        #expect(ClaudeMessage.decode(#"{"v":1,"state":"idle","transcript":"/t.jsonl"}"#) == .idle)
        #expect(ClaudeMessage.transcript(#"{"v":1,"state":"idle"}"#) == nil)
        #expect(ClaudeMessage.transcript(#"{"v":1,"state":"idle","transcript":""}"#) == nil)
        #expect(ClaudeMessage.transcript(#"{"v":1,"state":"busy","transcript":"/t.jsonl"}"#) == nil)
        #expect(ClaudeMessage.transcript(#"{"v":2,"state":"idle","transcript":"/t.jsonl"}"#) == nil)
    }
}
#endif
