#if os(macOS)
import AppKit
import Combine

/// Stay Awake While Agents Work, from Orca: while it's on and an agent in
/// any pane is working, the Mac doesn't idle-sleep. The display can still
/// sleep, and closing the lid still sleeps the Mac; no power settings
/// change, so there's nothing to put back.
@MainActor
final class OrcaAgentKeepAwake: NSObject {
    static let shared = OrcaAgentKeepAwake()
    static let title = "Stay Awake While Agents Work"

    private struct Setting: Codable {
        var whileAgentsWork: Bool
    }

    private(set) var isOn: Bool
    private var activity: NSObjectProtocol?
    private var working = false
    private var watch: AnyCancellable?
    private let settingURL: URL
    private let begin: () -> NSObjectProtocol
    private let end: (NSObjectProtocol) -> Void

    init(
        settingURL: URL = OrcaAgentKeepAwake.defaultURL,
        begin: @escaping () -> NSObjectProtocol = {
            ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Agents are working")
        },
        end: @escaping (NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) }
    ) {
        self.settingURL = settingURL
        self.begin = begin
        self.end = end
        isOn = (try? Data(contentsOf: settingURL))
            .flatMap { try? JSONDecoder().decode(Setting.self, from: $0) }?.whileAgentsWork ?? false
    }

    nonisolated static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lostty/editions/orca/keep-awake.json")
    }

    /// The Mac is kept from idle sleep right now.
    var isHolding: Bool { activity != nil }

    /// At launch: follows whether any pane's agent is working.
    func start() {
        start(phases: ClaudeRuntime.shared.$phases.eraseToAnyPublisher())
    }

    func start(phases: AnyPublisher<[UUID: TracePhase], Never>) {
        watch = phases
            .map { $0.values.contains { !$0.isOff } }
            .removeDuplicates()
            .sink { [weak self] working in
                MainActor.assumeIsolated { self?.agentsWorking(working) }
            }
    }

    func set(_ on: Bool) {
        isOn = on
        try? FileManager.default.createDirectory(at: settingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Setting(whileAgentsWork: on)) { try? data.write(to: settingURL, options: .atomic) }
        reconcile()
    }

    func agentsWorking(_ working: Bool) {
        self.working = working
        reconcile()
    }

    private func reconcile() {
        let hold = isOn && working
        if hold, activity == nil {
            activity = begin()
        } else if !hold, let activity {
            end(activity)
            self.activity = nil
        }
    }

    /// The menu bar's item, ticked when on, with what it's doing now.
    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: Self.title, action: #selector(toggle), keyEquivalent: "")
        item.target = self
        item.state = isOn ? .on : .off
        item.toolTip = "Keeps the Mac from idle sleep only while an agent is working. Closing the lid still sleeps it."
        if #available(macOS 14.4, *), isOn {
            item.subtitle = isHolding ? "An agent is working: the Mac stays awake" : "No agent working: the Mac can sleep"
        }
        return item
    }

    @objc private func toggle() {
        set(!isOn)
    }
}
#endif
