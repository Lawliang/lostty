#if os(macOS)
import AppKit
import SwiftUI

/// Under the bottom bar while the focused pane's Claude has subagents or
/// background shells: a row each, what it is, its last line and how long
/// it has run. Failed ones come first and stay until dismissed; done ones
/// fade, then go. Past `cap` rows, the rest fold under "+N more".
/// Tapping a row shows it in the terminal's place (PaneTaskView). The
/// window grows to make room for the rows.
struct PaneTaskStrip: View {
    static let rowHeight: CGFloat = 26
    static let cap = 3
    static let expandedCap = 8
    static let moreHeight: CGFloat = 22
    /// A working task whose output hasn't changed this long says so.
    static let quietAfter: TimeInterval = 180

    /// The strip's height for `rows` rows.
    static func height(rows: Int, expanded: Bool) -> CGFloat {
        guard rows > 0 else { return 0 }
        let shown = min(rows, expanded ? expandedCap : cap)
        return CGFloat(shown) * rowHeight + (rows > cap ? moreHeight : 0)
    }

    @ObservedObject var model: ExtensionSidebarModel
    @ObservedObject private var tasks = PaneTasks.shared
    @StateObject private var feed = TaskFeedModel()

    private var chrome: NSColor { model.chromeColor ?? .windowBackgroundColor }
    private var ink: Color { chrome.isLight ? .black : .white }
    private var list: [PaneTask] {
        PaneTasks.ordered(model.focusedSurfaceID.flatMap { tasks.lists[$0] } ?? [])
    }

    var body: some View {
        let list = list
        let rows = model.tasksExpanded ? list : Array(list.prefix(Self.cap))
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: model.tasksExpanded) {
                VStack(spacing: 0) {
                    ForEach(rows) { task in
                        PaneTaskRow(
                            task: task, entry: feed.entries[task.id], changed: feed.stamps[task.id], ink: ink,
                            open: model.openTaskID == task.id,
                            dismiss: { if let pane = model.focusedSurfaceID { tasks.dismiss(task.id, from: pane) } })
                            .onTapGesture { model.openTask(task.id) }
                    }
                }
            }
            .scrollDisabled(!model.tasksExpanded)
            .frame(maxHeight: CGFloat(min(rows.count, Self.expandedCap)) * Self.rowHeight)
            if list.count > Self.cap {
                Button { model.toggleTasksExpanded() } label: {
                    Text(model.tasksExpanded ? "Show fewer" : "+\(list.count - Self.cap) more")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ink.opacity(0.55))
                        .frame(maxWidth: .infinity, minHeight: Self.moreHeight, alignment: .leading)
                        .padding(.leading, 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: model.taskStripHeight, alignment: .top)
        .clipped()
        .background(Color(nsColor: chrome))
        .overlay(alignment: .top) { Rectangle().fill(ink.opacity(0.08)).frame(height: 0.5) }
        .task(id: list) { await feed.watch(list, limit: 1) }
    }

    /// Grows `window` downward by `delta`, or shrinks it for a negative one,
    /// keeping its top. False when it can't grow: full screen, or no room
    /// left on the screen; the strip then takes its height from the
    /// terminal.
    static func resize(_ window: NSWindow, by delta: CGFloat) -> Bool {
        guard !window.styleMask.contains(.fullScreen) else { return false }
        var frame = window.frame
        frame.origin.y -= delta
        frame.size.height += delta
        if delta > 0, let visible = window.screen?.visibleFrame {
            if frame.minY < visible.minY { frame.origin.y = visible.minY }
            guard frame.maxY <= visible.maxY else { return false }
        }
        window.setFrame(frame, display: false)
        return true
    }

    /// "42s", "4m 12s", "1h 5m".
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        return "\(total / 3600)h \(total % 3600 / 60)m"
    }
}

/// One subagent or shell in the strip: its state, its name, its last line,
/// and how long it has run (or been quiet).
private struct PaneTaskRow: View {
    let task: PaneTask
    let entry: TaskFeedEntry?
    let changed: Date?
    let ink: Color
    let open: Bool
    let dismiss: () -> Void
    @State private var hovering = false

    private static let failedColor = Color(red: 0.95, green: 0.45, blue: 0.47)
    private static let doneColor = Color(red: 0.4, green: 0.8, blue: 0.5)
    private static let quietColor = Color(red: 0.94, green: 0.75, blue: 0.4)

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 14)
            Text(name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ink.opacity(0.9))
                .lineLimit(1)
                .frame(maxWidth: 280, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Text(entry?.lines.last?.text ?? "")
                .font(ClaudeUsageFont.font(size: 11))
                .foregroundStyle(ink.opacity(0.42))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 12)
        .frame(height: PaneTaskStrip.rowHeight)
        .background(Rectangle().fill(ink.opacity(open ? 0.1 : hovering ? 0.06 : 0)))
        .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.05)).frame(height: 0.5) }
        .opacity(task.status == .done ? 0.55 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help("Show it in the terminal's place")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// "✦ Explore · Find where zones load" for a subagent, the shell's
    /// description (or command) for a shell.
    private var name: String {
        guard task.kind == .subagent else { return task.title }
        guard let caption = entry?.caption else { return "✦ \(task.title)" }
        return "✦ \(task.title) · \(caption)"
    }

    @ViewBuilder private var icon: some View {
        switch task.status {
        case .running:
            ProgressView().controlSize(.mini).scaleEffect(0.7)
        case .done:
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Self.doneColor)
        case .failed:
            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Self.failedColor)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch task.status {
        case .running:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let quiet = changed.map { context.date.timeIntervalSince($0) } ?? 0
                if quiet >= PaneTaskStrip.quietAfter {
                    Text("\(PaneTaskStrip.duration(quiet)) quiet").foregroundStyle(Self.quietColor)
                } else {
                    Text(PaneTaskStrip.duration(context.date.timeIntervalSince(task.started ?? context.date)))
                        .foregroundStyle(ink.opacity(0.55))
                }
            }
            .font(.system(size: 11).monospacedDigit())
        case .done:
            Text(took).font(.system(size: 11).monospacedDigit()).foregroundStyle(ink.opacity(0.55))
        case .failed:
            HStack(spacing: 6) {
                Text("failed").font(.system(size: 11, weight: .semibold)).foregroundStyle(Self.failedColor)
                Button(action: dismiss) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(ink.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .opacity(hovering ? 1 : 0)
                .accessibilityLabel("Dismiss")
            }
        }
    }

    private var took: String {
        guard let started = task.started, let ended = task.ended else { return "done" }
        return PaneTaskStrip.duration(ended.timeIntervalSince(started))
    }
}

/// The open subagent or shell in the terminal's place, following it live,
/// with a way back to the terminal (its button, or Esc).
struct PaneTaskView: View {
    static let lines = 2000

    let task: PaneTask
    @ObservedObject var model: ExtensionSidebarModel
    @StateObject private var feed = TaskFeedModel()

    private var chrome: NSColor { model.chromeColor ?? .windowBackgroundColor }
    private var ink: Color { chrome.isLight ? .black : .white }
    private var entry: TaskFeedEntry? { feed.entries[task.id] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { model.closeTask() } label: {
                    Label("Terminal", systemImage: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(ink.opacity(0.9))
                .keyboardShortcut(.cancelAction)
                .help("Back to the terminal (Esc)")
                Text(heading)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.75))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.08)).frame(height: 0.5) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(entry?.lines ?? []) { line in
                            Text(line.text)
                                .font(ClaudeUsageFont.font(size: 12))
                                .foregroundStyle(Self.color(line.style, ink: ink))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(height: 1).id(Self.end)
                    }
                    .textSelection(.enabled)
                    .padding(12)
                }
                .onChange(of: entry?.lines.last) { _ in proxy.scrollTo(Self.end, anchor: .bottom) }
            }
        }
        .background(Color(nsColor: chrome))
        .task(id: task.id) { await feed.watch([task], limit: Self.lines) }
    }

    private static let end = "end"

    private var heading: String {
        guard task.kind == .subagent, let caption = entry?.caption else { return task.title }
        return "\(task.title) · \(caption)"
    }

    static func color(_ style: FeedLine.Style, ink: Color) -> Color {
        switch style {
        case .brief: ink.opacity(0.45)
        case .action: ink.opacity(0.7)
        case .failed: Color(red: 0.95, green: 0.4, blue: 0.4)
        case .words: ink.opacity(0.9)
        case .done: Color(red: 0.4, green: 0.8, blue: 0.5)
        }
    }
}

/// PaneTaskView over the terminal while one is open.
struct PaneTaskOverlay: View {
    @ObservedObject var model: ExtensionSidebarModel
    @ObservedObject private var tasks = PaneTasks.shared

    var body: some View {
        if let id = model.openTaskID, let pane = model.focusedSurfaceID,
           let task = tasks.lists[pane]?.first(where: { $0.id == id }) {
            PaneTaskView(task: task, model: model)
                .transition(.opacity)
        }
    }
}
#endif
