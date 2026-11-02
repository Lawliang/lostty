#if os(macOS)
import Combine
import Foundation

/// The canvas's attention, kept current: each pane's (silent stops in),
/// each zone's rollup, and the panes on the canvas that need you in Jump
/// order. What the card dots, zone labels, Jump and its count read.
@MainActor
final class CanvasAttention: ObservableObject {
    static let shared = CanvasAttention()

    @Published private(set) var byPane: [UUID: AgentAttention] = [:]
    @Published private(set) var rollups: [UUID: AttentionRollup] = [:]
    /// The canvas's panes that need you, in the order Jump visits them.
    @Published private(set) var waiting: [UUID] = []

    private var triage = AttentionTriage()
    private var panes = CanvasPaneZones()
    private var model = CanvasModel()
    private let now: () -> Date
    private var watch: AnyCancellable?

    convenience init() {
        self.init(attention: AgentAttentionModel.shared.$byPane, silentStops: OrcaSilentStops.shared.$byPane)
    }

    init(
        attention: some Publisher<[UUID: AgentAttention], Never>,
        silentStops: some Publisher<[UUID: String], Never>,
        now: @escaping () -> Date = Date.init
    ) {
        self.now = now
        watch = attention.combineLatest(silentStops).sink { [weak self] attention, stopped in
            self?.attentionChanged(AgentAttention.effective(attention, silentStops: stopped.keys))
        }
    }

    /// The canvas's panes or zones changed (`zoneMembershipDidChange`).
    func canvasChanged(_ panes: CanvasPaneZones, model: CanvasModel) {
        self.panes = panes
        self.model = model
        refresh()
    }

    /// Jump's next pane after `current`, of `among`.
    func next(after current: UUID?, among: Set<UUID>) -> UUID? {
        AttentionTriage.next(after: current, in: triage.order(byPane, among: among))
    }

    /// The attention of a card's panes together.
    func card(_ panes: some Sequence<UUID>) -> AgentAttention? {
        AgentAttention.rollup(panes.compactMap { byPane[$0] })
    }

    private func attentionChanged(_ next: [UUID: AgentAttention]) {
        triage.update(next, now: now())
        if byPane != next { byPane = next }
        refresh()
    }

    private func refresh() {
        let rollups = model.attentionRollups(byPane, paneZones: panes.zones)
        if self.rollups != rollups { self.rollups = rollups }
        let waiting = triage.order(byPane, among: panes.panes)
        if self.waiting != waiting { self.waiting = waiting }
    }
}

extension CanvasController {
    /// The zone pane `pane` is in, as its agents are told it.
    func zoneTitle(ofPane pane: UUID) -> String? {
        membership.panes.zones[pane].flatMap(model.zoneTitle)
    }
}
#endif
