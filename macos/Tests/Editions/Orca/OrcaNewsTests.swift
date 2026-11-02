#if os(macOS)
import Foundation
import Testing
@testable import Lostty

@MainActor
struct OrcaNewsTests {
    private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("orca-news-\(UUID().uuidString)/news.json")
    private let manager = UUID(), worker = UUID()

    @Test func newsWaitsInOrderOnceEachAndSurvivesARestart() {
        let news = OrcaNews(file: file)
        news.tell(manager, "Lostty: TB-8 · Login is blocked.")
        news.tell(manager, "Lostty: TB-9 · Login is ready for review.")
        news.tell(manager, "Lostty: TB-8 · Login is blocked.")
        news.tell(worker, "Lostty: your last report didn't count.")
        let restarted = OrcaNews(file: file)
        #expect(restarted.lines[manager] == ["Lostty: TB-8 · Login is blocked.", "Lostty: TB-9 · Login is ready for review."])
        #expect(restarted.lines[worker] == ["Lostty: your last report didn't count."])
    }

    @Test func deliveredLinesGoAndLinesQueuedMeanwhileStay() {
        let news = OrcaNews(file: file)
        news.tell(manager, "one")
        let typed = news.lines[manager] ?? []
        news.tell(manager, "two")
        news.delivered(typed, to: manager)
        #expect(news.lines[manager] == ["two"])
        news.delivered(["two"], to: manager)
        #expect(news.lines[manager] == nil)
        #expect(OrcaNews(file: file).lines.isEmpty)
    }

    @Test func aPaneKeepsOnlyItsLatestNews() {
        let news = OrcaNews(file: file)
        for number in 1...(OrcaNews.limit + 5) { news.tell(manager, "line \(number)") }
        #expect(news.lines[manager]?.count == OrcaNews.limit)
        #expect(news.lines[manager]?.last == "line \(OrcaNews.limit + 5)")
    }

    @Test func aClosedPanesNewsIsSweptAway() {
        let news = OrcaNews(file: file)
        news.tell(manager, "kept")
        news.tell(worker, "gone")
        news.sweep(keeping: [manager])
        #expect(OrcaNews(file: file).lines == [manager: ["kept"]])
    }
}
#endif
