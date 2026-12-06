#if os(macOS)
import AppKit
import SwiftUI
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

    @Test func anOffScreenReceiverGetsATagAfterTheStreamLands() {
        let card = UUID(), start = Date(timeIntervalSince1970: 1000)
        let shown = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let away = MessageTrail.Flight(
            from: CGRect(x: 100, y: 300, width: 200, height: 100), to: CGRect(x: 3000, y: 300, width: 200, height: 100),
            card: card, name: "wt-41", start: start)
        let near = MessageTrail.Flight(
            from: CGRect(x: 100, y: 300, width: 200, height: 100), to: CGRect(x: 600, y: 300, width: 200, height: 100),
            card: UUID(), name: "wt-40", start: start)
        func tags(_ after: TimeInterval) -> [MessageTrail.Tag] {
            MessageTrail.tags([away, near], at: start.addingTimeInterval(after), shown: shown, zoom: 1, size: size)
        }
        #expect(tags(0.5).isEmpty)
        let landed = tags(MessageTrail.travel + 3)
        #expect(landed.map(\.card) == [card])
        #expect(landed.first?.name == "wt-41")
        #expect((landed.first?.center.x ?? 0) <= size.width - MessageTrail.tagSize.width / 2)
        #expect(tags(MessageTrail.travel + MessageTrail.tagLife + 0.1).isEmpty)
    }

    @Test @MainActor func clicksPassThroughButOnATag() {
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 1000, height: 600))
        let view = MessageTrailView()
        view.frame = container.bounds
        container.addSubview(view)
        view.state.tagFrames = [CGRect(x: 700, y: 100, width: 240, height: 40)]
        let onTag = CGPoint(x: 800, y: 480)
        let below = CGPoint(x: 800, y: 120)
        #expect(view.isOnTag(onTag))
        #expect(!view.isOnTag(below))
        #expect(view.hitTest(below) == nil)
    }

    @Test func aSentMessageNamesItsTarget() {
        #expect(ClaudeMessage.sent(#"{"v":1,"state":"tool","action":"SendMessage","sent":"wt-41"}"#) == "wt-41")
        #expect(ClaudeMessage.sent(#"{"v":1,"state":"tool","action":"SendMessage","denied":"wt-41"}"#) == nil)
    }
}
#endif
