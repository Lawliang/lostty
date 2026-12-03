#if os(macOS)
import AppKit
import Combine
import Foundation
import Testing
@testable import Lostty

@MainActor
struct OrcaAgentKeepAwakeTests {
    final class Activities {
        var begun = 0
        var ended = 0
        var held: Int { begun - ended }
    }

    func make(_ activities: Activities, url: URL? = nil) -> OrcaAgentKeepAwake {
        let url = url ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("orca-keep-awake-\(UUID().uuidString)/keep-awake.json")
        return OrcaAgentKeepAwake(
            settingURL: url,
            begin: { activities.begun += 1; return NSObject() },
            end: { _ in activities.ended += 1 })
    }

    @Test func holdsOnlyWhileOnAndAnAgentWorks() {
        let activities = Activities()
        let keepAwake = make(activities)
        let phases = PassthroughSubject<[UUID: TracePhase], Never>()
        keepAwake.start(phases: phases.eraseToAnyPublisher())
        let pane = UUID()

        phases.send([pane: .racing(since: Date())])
        #expect(activities.held == 0)
        keepAwake.set(true)
        #expect(activities.held == 1)
        #expect(keepAwake.isHolding)
        phases.send([pane: .racing(since: Date()), UUID(): .racing(since: Date())])
        #expect(activities.begun == 1)
        phases.send([:])
        #expect(activities.held == 0)
        #expect(!keepAwake.isHolding)
        phases.send([pane: .racing(since: Date())])
        keepAwake.set(false)
        #expect(activities.held == 0)
        #expect(activities.begun == 2)
    }

    @Test func theSettingLastsAcrossLaunches() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("orca-keep-awake-\(UUID().uuidString)/keep-awake.json")
        #expect(!make(Activities(), url: url).isOn)
        make(Activities(), url: url).set(true)
        #expect(make(Activities(), url: url).isOn)
        #expect(url.path.hasSuffix("keep-awake.json"))
        #expect(OrcaAgentKeepAwake.defaultURL.path.hasSuffix("Lostty/editions/orca/keep-awake.json"))
    }

    @Test func theMenuItemIsTickedWhenOn() {
        let keepAwake = make(Activities())
        #expect(keepAwake.menuItem().state == .off)
        keepAwake.set(true)
        let item = keepAwake.menuItem()
        #expect(item.state == .on)
        #expect(item.title == "Stay Awake While Agents Work")
    }
}
#endif
