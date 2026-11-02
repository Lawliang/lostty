#if os(macOS)
import AppKit
import Combine
import Foundation
import Testing
@testable import Lostty

@MainActor
struct OrcaCanvasAttentionTests {
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    let project = UUID(), login = UUID(), onboarding = UUID()
    let clock = Clock()
    let attention = CurrentValueSubject<[UUID: AgentAttention], Never>([:])
    let silent = CurrentValueSubject<[UUID: String], Never>([:])

    /// Textberry, with features Login and Onboarding.
    var textberry: CanvasModel {
        var model = CanvasModel()
        model.addZone(CanvasZone(id: project, frame: CGRect(x: 0, y: 0, width: 4000, height: 2000), name: "Textberry"))
        model.addZone(CanvasZone(
            id: login, frame: CGRect(x: 100, y: 100, width: 1000, height: 1000), name: "Login", parent: project))
        model.addZone(CanvasZone(
            id: onboarding, frame: CGRect(x: 1200, y: 100, width: 1000, height: 1000), name: "Onboarding", parent: project))
        return model
    }

    func make() -> CanvasAttention {
        let clock = self.clock
        return CanvasAttention(attention: attention, silentStops: silent, now: { clock.now })
    }

    func zones(_ zones: [UUID: UUID?]) -> CanvasPaneZones {
        CanvasPaneZones(panes: Set(zones.keys), zones: zones.compactMapValues { $0 })
    }

    // MARK: - Rollup

    @Test func aRollupCountsInOrcasOrderAndShowsTheMostUrgent() throws {
        let rollup = try #require(AttentionRollup([
            .working, .needsYou, .done, .needsYou, .quiet(since: clock.now), .needsPermission, .working,
        ]))
        #expect(rollup.top == .needsPermission)
        #expect(rollup.label == "1 needs permission · 2 need you · 3 working")
        #expect(AttentionRollup([.failed, .failed, .done])?.label == "2 failed")
        #expect(AttentionRollup([.done, .done])?.label == "2 done")
        #expect(AttentionRollup([.done, .done])?.top == .done)
        #expect(AttentionRollup([.needsYou])?.label == "1 needs you")
        #expect(AttentionRollup([AgentAttention]()) == nil)
    }

    @Test func aProjectLabelRollsUpItsFeaturesAndAFeatureOnlyItsOwn() {
        let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())
        let rollups = textberry.attentionRollups(
            [a: .working, b: .needsPermission, c: .needsYou, d: .done],
            paneZones: [a: login, b: onboarding, c: project, d: login])
        #expect(rollups[login]?.label == "1 working")
        #expect(rollups[login]?.top == .working)
        #expect(rollups[onboarding]?.label == "1 needs permission")
        #expect(rollups[project]?.label == "1 needs permission · 1 needs you · 1 working")
        #expect(rollups[project]?.top == .needsPermission)
    }

    @Test func aZoneWithNoAgentHasNoRollup() {
        let rollups = textberry.attentionRollups([:], paneZones: [UUID(): login])
        #expect(rollups.isEmpty)
    }

    @Test func aSilentStopNeedsYouOnTheCardAndInTheZone() {
        let (quietPane, failedPane) = (UUID(), UUID())
        let canvas = make()
        canvas.canvasChanged(zones([quietPane: login, failedPane: onboarding]), model: textberry)
        attention.send([quietPane: .done, failedPane: .failed])
        silent.send([quietPane: "TB-8", failedPane: "TB-9"])
        #expect(canvas.byPane[quietPane] == .needsYou)
        // A worse state stays.
        #expect(canvas.byPane[failedPane] == .failed)
        #expect(canvas.card([quietPane]) == .needsYou)
        #expect(canvas.rollups[login]?.label == "1 needs you")
        #expect(canvas.rollups[project]?.label == "1 failed · 1 needs you")
    }

    // MARK: - Jump

    @Test func jumpVisitsPermissionThenFailedThenTheOldestWait() {
        let (oldWait, newWait, failed, permission, working) = (UUID(), UUID(), UUID(), UUID(), UUID())
        let canvas = make()
        canvas.canvasChanged(zones([oldWait: nil, newWait: login, failed: nil, permission: onboarding, working: nil]), model: textberry)
        attention.send([oldWait: .needsYou, working: .working])
        clock.now += 60
        attention.send([oldWait: .needsYou, working: .working, failed: .failed])
        clock.now += 60
        attention.send([oldWait: .needsYou, working: .working, failed: .failed, newWait: .needsYou])
        clock.now += 60
        attention.send([oldWait: .needsYou, working: .working, failed: .failed, newWait: .needsYou, permission: .needsPermission])

        #expect(canvas.waiting == [permission, failed, oldWait, newWait])
        let all = Set([oldWait, newWait, failed, permission, working])
        #expect(canvas.next(after: nil, among: all) == permission)
        #expect(canvas.next(after: permission, among: all) == failed)
        #expect(canvas.next(after: newWait, among: all) == permission)
        #expect(canvas.next(after: working, among: all) == permission)
    }

    @Test func aPaneThatStopsNeedingYouGoesToTheBackWhenItNeedsYouAgain() {
        let (a, b) = (UUID(), UUID())
        let canvas = make()
        canvas.canvasChanged(zones([a: nil, b: nil]), model: textberry)
        attention.send([a: .needsYou])
        clock.now += 60
        attention.send([a: .needsYou, b: .needsYou])
        #expect(canvas.waiting == [a, b])
        attention.send([a: .working, b: .needsYou])
        clock.now += 60
        attention.send([a: .needsYou, b: .needsYou])
        #expect(canvas.waiting == [b, a])
    }

    @Test func theJumpCountIsTheCanvasPanesThatNeedYou() {
        let (onCanvas, inWindow, working) = (UUID(), UUID(), UUID())
        let canvas = make()
        attention.send([onCanvas: .needsYou, inWindow: .needsPermission, working: .working])
        #expect(canvas.waiting.isEmpty)
        canvas.canvasChanged(zones([onCanvas: nil, working: nil]), model: textberry)
        #expect(canvas.waiting == [onCanvas])
        #expect(canvas.next(after: nil, among: [onCanvas, working]) == onCanvas)
        silent.send([working: "TB-3"])
        #expect(canvas.waiting.count == 2)
    }

    // MARK: - Palette and dot

    @Test func aPaletteRowSaysWhatItsAgentNeedsAndItsZone() {
        #expect(AttentionPaletteRow.subtitle(attention: .needsPermission, zone: "Textberry › Login", folder: "~/src/textberry")
            == "Needs permission · Textberry › Login · ~/src/textberry")
        #expect(AttentionPaletteRow.subtitle(attention: .quiet(since: clock.now), zone: nil, folder: "~/src")
            == "No recent update · ~/src")
        #expect(AttentionPaletteRow.subtitle(attention: nil, zone: nil, folder: "~/src") == "~/src")
        #expect(AttentionPaletteRow.subtitle(attention: nil, zone: nil, folder: nil) == nil)
    }

    @Test func eachStateHasItsOwnDotColor() {
        let states: [AgentAttention] = [.needsPermission, .failed, .needsYou, .working, .done]
        #expect(Set(states.map { $0.color.hexString }).count == states.count)
    }

    @Test func theCardDotIsAsBigOnScreenZoomedOutAsAt100Percent() {
        let header = CGRect(x: 0, y: 0, width: 600, height: 28)
        let full = OrcaCardDot.frame(in: header, buttonsEnd: 64, zoom: 1)
        #expect(full.width == OrcaCardDot.diameter)
        #expect(full.minX > 64 && full.maxX < CardHeaderContent.titleInset)
        for zoom: CGFloat in [0.25, 0.5] {
            #expect(OrcaCardDot.frame(in: header, buttonsEnd: 64, zoom: zoom).width * zoom == OrcaCardDot.diameter)
        }
        #expect(OrcaCardDot.frame(in: header, buttonsEnd: 64, zoom: 2).width == OrcaCardDot.diameter)
    }
}

private extension NSColor {
    var hexString: String {
        let c = usingColorSpace(.sRGB)!
        return String(format: "%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}
#endif
