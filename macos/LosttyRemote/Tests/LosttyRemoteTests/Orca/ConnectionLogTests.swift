import Foundation
import Testing
@testable import LosttyRemote

struct ConnectionLogTests {
    let start = Date(timeIntervalSince1970: 2_000_000_000)

    func event(_ seconds: TimeInterval, _ kind: ConnectionEvent.Kind = .connected) -> ConnectionEvent {
        ConnectionEvent(date: start.addingTimeInterval(seconds), kind: kind, host: "mac.ts.net", detail: "\(seconds)")
    }

    @Test func newestFirstAndOnlyTheLastFifty() {
        var log = ConnectionLog()
        for i in 0..<60 { log.record(event(TimeInterval(i))) }
        #expect(log.events.count == ConnectionLog.limit)
        #expect(log.events.first?.detail == "59.0")
        #expect(log.events.last?.detail == "10.0")
    }

    @Test func anEventFromASlowAttemptStillSortsByItsTime() {
        var log = ConnectionLog()
        log.record(event(10))
        log.record(event(5, .failed))
        #expect(log.events.map(\.detail) == ["10.0", "5.0"])
    }

    @Test func theLogSurvivesASaveAndCanBeCleared() {
        var log = ConnectionLog()
        log.record(event(1, .failed))
        log.record(event(2, .testPassed))
        #expect(ConnectionLog.load(log.data()) == log)
        #expect(ConnectionLog.load(nil).events.isEmpty)
        log.clear()
        #expect(log.events.isEmpty)
    }

    @Test func failuresAndDropsAreProblems() {
        let problems = [ConnectionEvent.Kind.failed, .dropped, .testFailed].map(\.isProblem)
        let fine = [ConnectionEvent.Kind.connected, .testPassed].map(\.isProblem)
        #expect(problems == [true, true, true])
        #expect(fine == [false, false])
    }
}
