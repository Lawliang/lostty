#if os(macOS)
import AppKit
import Combine

/// An extension reachable from the bottom bar's apps button. Order is the
/// order the bar shows them in.
enum LosttyExtension: String, CaseIterable, Identifiable {
    case branches
    case skins

    /// How an open extension shows: over the terminal, or over the whole
    /// window below the title bar (the bottom bar included), until closed
    /// from its own close button.
    enum Presentation: Equatable {
        case overlay
        case window
    }

    var id: String { rawValue }

    /// Branches is hidden in every build for now: the owner is retiring
    /// it, and the code stays until that's settled.
    static let branchesHidden = true

    /// The extensions `channel` offers, in sidebar order: Branches is beta
    /// only and hidden for now, and Skins is hidden while skins are off.
    static func available(
        in channel: LosttyChannel, skinsPaused: Bool = SkinsRuntime.paused, branchesHidden: Bool = LosttyExtension.branchesHidden
    ) -> [LosttyExtension] {
        allCases.filter {
            ($0 != .branches || (channel.hasBranches && !branchesHidden)) && ($0 != .skins || !skinsPaused)
        }
    }

    var title: String {
        switch self {
        case .branches: "Branches"
        case .skins: "Skins"
        }
    }

    var presentation: Presentation {
        switch self {
        case .branches: .window
        case .skins: .overlay
        }
    }
}

/// Per-window sidebar state: which extension (if any) is open in the
/// terminal area, the pane extensions act on, and the window's title bar
/// color, which the sidebar matches.
@MainActor
final class ExtensionSidebarModel: ObservableObject {
    @Published private(set) var active: LosttyExtension? {
        didSet {
            guard active != oldValue else { return }
            if active == .branches {
                branches.open(focused: focusedSurfaceID)
            } else if oldValue == .branches {
                branches.close()
            }
            // A closing app may hold keyboard focus (the Branches panel takes
            // it, for Esc); hand it back to the pane. Branches giving way to
            // another app does the same, since that app doesn't take focus.
            if oldValue != nil, active == nil || oldValue == .branches {
                focusTerminal()
            }
        }
    }
    /// The window's focused (or last focused) pane, set by the controller.
    @Published var focusedSurfaceID: UUID? {
        didSet {
            if active == .branches, focusedSurfaceID != oldValue { branches.focusChanged(focusedSurfaceID) }
        }
    }
    /// The title bar's color (the top pane's background), set by the window.
    @Published var chromeColor: NSColor?
    /// A canvas card's panes' own background: in the Mockup window style
    /// its bars are one surface with them. Nil in a window.
    @Published var cardColor: NSColor?
    /// The bottom bar shows the apps in place of Claude's usage.
    @Published private(set) var showsApps = false
    /// A new window's "what's it for?" question, over everything in it.
    @Published var newWindowPrompt: NewWindowPrompt?

    /// Gives keyboard focus back to the window's focused pane. Set by the
    /// window's controller.
    var focusTerminal: @MainActor () -> Void = {}

    /// The strip of the focused pane's subagents and shells shows under the
    /// bottom bar (PaneTaskStrip).
    var showsTasks: Bool { taskStripHeight > 0 }
    /// The strip's height: a row each, up to its cap. While it shows it
    /// only grows, so rows coming and going don't bounce the window; it
    /// fits its rows again when it empties, folds, or another pane is
    /// focused.
    @Published private(set) var taskStripHeight: CGFloat = 0
    /// Whether the strip shows all its rows rather than the first few.
    @Published private(set) var tasksExpanded = false
    /// The one shown in the terminal's place (PaneTaskView), by id.
    @Published private(set) var openTaskID: String?
    /// Grows the window (or card) by `delta`, or shrinks it for a negative
    /// one, so the terminal keeps its size as the strip comes and goes;
    /// false when it can't. Set by the window's controller.
    var resizeForTasks: @MainActor (CGFloat) -> Bool = { _ in false }
    /// How much the window grew for the strip, to give back when it goes.
    private var grownForTasks: CGFloat = 0
    private var tasksPane: UUID?
    private var tasksWatch: AnyCancellable?

    /// The Branches panel's state; idle until Branches opens.
    let branches: BranchesModel

    /// The extensions this build offers, in sidebar order.
    let available: [LosttyExtension]
    /// The notification bubbles at the terminal's top right (not on canvas
    /// cards: the canvas shows one stack for all of them).
    let showsNotifications: Bool

    init(
        branches: BranchesModel? = nil, channel: LosttyChannel = .current, notifications: Bool = true,
        skinsPaused: Bool = SkinsRuntime.paused, branchesHidden: Bool = LosttyExtension.branchesHidden
    ) {
        self.branches = branches ?? BranchesModel()
        available = LosttyExtension.available(in: channel, skinsPaused: skinsPaused, branchesHidden: branchesHidden)
        showsNotifications = notifications
        tasksWatch = PaneTasks.shared.$lists.combineLatest($focusedSurfaceID)
            .sink { [weak self] lists, pane in
                MainActor.assumeIsolated { self?.tasksChanged(pane.flatMap { lists[$0] } ?? [], pane: pane) }
            }
    }

    /// Shows a subagent or shell in the terminal's place. The pane gives up
    /// keyboard focus meanwhile, so Esc comes back rather than reaching it.
    func openTask(_ id: String) {
        openTaskID = id
        if let pane = focusedSurfaceID, let window = (NSApp.delegate as? AppDelegate)?.findSurface(forUUID: pane)?.window {
            window.makeFirstResponder(nil)
        }
    }

    func closeTask() {
        guard openTaskID != nil else { return }
        openTaskID = nil
        focusTerminal()
    }

    /// Shows all the strip's rows, or folds it back to the first few.
    func toggleTasksExpanded() {
        tasksExpanded.toggle()
        let list = focusedSurfaceID.flatMap { PaneTasks.shared.lists[$0] } ?? []
        setTaskStripHeight(PaneTaskStrip.height(rows: list.count, expanded: tasksExpanded))
    }

    /// The focused pane's tasks changed: the strip comes, grows or goes,
    /// resizing the window first so the terminal is laid out once.
    private func tasksChanged(_ list: [PaneTask], pane: UUID?) {
        if let open = openTaskID, !list.contains(where: { $0.id == open }) { closeTask() }
        if list.isEmpty || pane != tasksPane { tasksExpanded = false }
        let fits = PaneTaskStrip.height(rows: list.count, expanded: tasksExpanded)
        let samePane = pane == tasksPane
        tasksPane = pane
        setTaskStripHeight(list.isEmpty || !samePane ? fits : max(fits, taskStripHeight))
    }

    private func setTaskStripHeight(_ height: CGFloat) {
        guard height != taskStripHeight else { return }
        let target = height > 0 ? height : 0
        let delta = target - grownForTasks
        // Grow only from a window that grew for the strip already, or for
        // its first rows; shrink by no more than it grew.
        if delta != 0, grownForTasks > 0 || taskStripHeight == 0 || delta < 0, resizeForTasks(delta) {
            grownForTasks += delta
        }
        taskStripHeight = target
    }

    /// Clicking an icon opens its extension; clicking the open one closes it.
    /// One this build doesn't offer stays shut.
    func select(_ ext: LosttyExtension) {
        guard available.contains(ext) else { return }
        active = active == ext ? nil : ext
    }

    /// The bottom bar's apps button: shows the apps, or puts the usage back.
    /// An open app stays open either way.
    func toggleApps() {
        showsApps.toggle()
    }

    /// A panel's back button and Esc.
    func close() {
        active = nil
    }
}
#endif
