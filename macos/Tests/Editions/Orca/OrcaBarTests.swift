#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import Lostty

@MainActor
struct OrcaBarTests {
    @Test func aNewBarHasUsageModelAndWandOnTheLeft() {
        let groups = OrcaBarGroups()
        #expect(groups.left == [.usage, .model, .wand])
        #expect(groups.right.isEmpty)
        #expect(groups.available == [.context, .cpu, .ram])
    }

    @Test func aModuleGoesInAtAnyBoundaryOfEitherLane() {
        var groups = OrcaBarGroups()
        groups.place(.cpu, in: .left, at: 0)
        #expect(groups.left == [.cpu, .usage, .model, .wand])
        groups.place(.ram, in: .left, at: 2)
        #expect(groups.left == [.cpu, .usage, .ram, .model, .wand])
        groups.place(.context, in: .left, at: 99)
        #expect(groups.left.last == .context)
        groups.place(.context, in: .right, at: 0)
        #expect(groups.right == [.context])
        #expect(!groups.left.contains(.context))
    }

    @Test func aMoveNeverLeavesAModuleTwice() {
        var groups = OrcaBarGroups()
        // Within its lane: the index counts its other modules.
        groups.place(.usage, in: .left, at: 2)
        #expect(groups.left == [.model, .wand, .usage])
        // Across lanes.
        groups.place(.model, in: .right, at: 0)
        groups.place(.wand, in: .right, at: 1)
        #expect(groups.left == [.usage])
        #expect(groups.right == [.model, .wand])
        #expect(Set(groups.installed).count == groups.installed.count)
    }

    @Test func removingTakesItOutAndMakesItAvailable() {
        var groups = OrcaBarGroups()
        groups.remove(.model)
        #expect(groups.left == [.usage, .wand])
        #expect(groups.available.contains(.model))
        groups.remove(.model)
        #expect(groups.left == [.usage, .wand])
    }

    @Test func aSavedBarWithAModuleTwiceKeepsItOnce() {
        let saved = OrcaBarGroups(left: [.usage, .cpu, .usage], right: [.cpu, .ram])
        #expect(saved.deduped() == OrcaBarGroups(left: [.usage, .cpu], right: [.ram]))
    }

    @Test func theBarSavesAndComesBack() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orca-bar-\(UUID().uuidString)/bar.json")
        let store = OrcaBarStore(url: url)
        store.update { $0.place(.ram, in: .right, at: 0) }
        #expect(OrcaBarStore(url: url).groups == OrcaBarGroups(left: [.usage, .model, .wand], right: [.ram]))
    }

    @Test func aDragLandsBeforeTheFirstModuleWhoseMiddleItHasntPassed() {
        let mids: [CGFloat] = [20, 100, 180]
        #expect(OrcaBarGroups.insertionIndex(x: 5, midpoints: mids, reversed: false) == 0)
        #expect(OrcaBarGroups.insertionIndex(x: 60, midpoints: mids, reversed: false) == 1)
        #expect(OrcaBarGroups.insertionIndex(x: 150, midpoints: mids, reversed: false) == 2)
        #expect(OrcaBarGroups.insertionIndex(x: 500, midpoints: mids, reversed: false) == 3)
        #expect(OrcaBarGroups.insertionIndex(x: 50, midpoints: [], reversed: false) == 0)
        // The right lane's order runs from the right edge in.
        let right: [CGFloat] = [700, 620, 540]
        #expect(OrcaBarGroups.insertionIndex(x: 760, midpoints: right, reversed: true) == 0)
        #expect(OrcaBarGroups.insertionIndex(x: 660, midpoints: right, reversed: true) == 1)
        #expect(OrcaBarGroups.insertionIndex(x: 400, midpoints: right, reversed: true) == 3)
    }

    @Test func theLanesKeepTheirWidthsUntilTheyMeetThenShare() {
        let roomy = OrcaBarGroups.widths(left: 200, right: 100, available: 400)
        #expect(roomy.left == 200 && roomy.right == 100 && !roomy.crowded)
        // The short lane keeps its width; the long one takes the rest.
        let lopsided = OrcaBarGroups.widths(left: 400, right: 100, available: 404)
        #expect(lopsided.left == 300 && lopsided.right == 100 && lopsided.crowded)
        // Both long: half each, less the seam.
        let both = OrcaBarGroups.widths(left: 400, right: 400, available: 404)
        #expect(both.left == 200 && both.right == 200 && both.crowded)
        let none = OrcaBarGroups.widths(left: 50, right: 50, available: 0)
        #expect(none.left == 0 && none.right == 0)
    }

    @Test func svgPathDataBecomesTheSameShape() {
        // A closed triangle, relative and absolute commands mixed.
        let triangle = OrcaSVG.path("M0 0h10v10z").boundingRect
        #expect(triangle == CGRect(x: 0, y: 0, width: 10, height: 10))
        // Numbers run together: ".75.75" is two, "1.1-1" is two.
        let packed = OrcaSVG.path("M1 1l.75.75 1.1-1").boundingRect
        #expect(abs(packed.maxX - 2.85) < 0.001 && abs(packed.minY - 0.75) < 0.001)
        // A half circle from an arc: as wide as its diameter, one radius tall.
        let arc = OrcaSVG.path("M2 8a5 5 0 0 1 10 0").boundingRect
        #expect(abs(arc.width - 10) < 0.01 && abs(arc.height - 5) < 0.01 && abs(arc.minY - 3) < 0.01)
    }
}
#endif
