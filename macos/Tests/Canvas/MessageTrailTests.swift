#if os(macOS)
import Foundation
import Testing
@testable import Lostty

struct MessageTrailTests {
    let size = CGSize(width: 1000, height: 800)

    @Test func theArcRunsBetweenTheFacingEdgesAndBowsUp() throws {
        let from = CGRect(x: 100, y: 300, width: 200, height: 100), to = CGRect(x: 700, y: 300, width: 200, height: 100)
        let found = try #require(MessageTrail.arc(from: from, to: to, size: size))
        #expect(found.arc.start == CGPoint(x: 300, y: 350))
        #expect(found.arc.end == CGPoint(x: 700, y: 350))
        #expect(found.arc.control.y < 350)
        #expect(!found.clipped)
        #expect(found.arc.point(0) == found.arc.start)
        #expect(found.arc.point(1) == found.arc.end)
    }

    @Test func aReceiverOffScreenIsMetAtTheEdgeTowardIt() throws {
        let from = CGRect(x: 100, y: 300, width: 200, height: 100), to = CGRect(x: 3000, y: 300, width: 200, height: 100)
        let found = try #require(MessageTrail.arc(from: from, to: to, size: size))
        #expect(found.clipped)
        #expect(found.arc.end.x == size.width - MessageTrail.inset)
    }

    @Test func noArcWhenNeitherCardShows() {
        let from = CGRect(x: -900, y: 0, width: 200, height: 100), to = CGRect(x: 3000, y: 0, width: 200, height: 100)
        #expect(MessageTrail.arc(from: from, to: to, size: size) == nil)
    }

    @Test func aCardIsPlacedByWhatTheCanvasShows() {
        let placed = MessageTrail.place(
            CGRect(x: 500, y: 400, width: 200, height: 100), shown: CGRect(x: 400, y: 300, width: 800, height: 600), zoom: 0.5)
        #expect(placed == CGRect(x: 50, y: 50, width: 100, height: 50))
    }

    @Test func aSentMessageNamesItsTarget() {
        #expect(ClaudeMessage.sent(#"{"v":1,"state":"tool","action":"SendMessage","sent":"wt-41"}"#) == "wt-41")
        #expect(ClaudeMessage.sent(#"{"v":1,"state":"tool","action":"SendMessage","denied":"wt-41"}"#) == nil)
    }
}
#endif
