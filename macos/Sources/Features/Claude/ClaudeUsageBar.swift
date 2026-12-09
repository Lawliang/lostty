#if os(macOS)
import AppKit
import CoreText
import LosttyRemote
import SwiftUI

/// The strip along the bottom of the window, as tall as the title bar and
/// the same color as it and the sidebar, in the terminal's font. At the
/// left, `Context ▓▓░░░░░░░░ 50K   CPU 12%  Mem 340M`: the focused pane's
/// context and what the pane's processes use (`PaneResourceMonitor`). The
/// plan's weekly limit is the canvas dock's Usage app. Context is hidden without
/// a Claude session in the focused pane; CPU and memory show for any pane
/// on Lostty's tmux. At the right, `✳ Opus 5.5`, then the apps button;
/// while it's on, the window's apps (`ExtensionAppsRow`) take the bar's
/// place of the meters and model. A narrow window drops the model first,
/// then shortens the meters (`ClaudeUsageFit`), so every window still
/// shows how it's doing.
struct ClaudeUsageBar: View {
    /// A standard title bar's height, or as tall as a card's title bar in
    /// the Mockup window style, where its contents keep to the bottom.
    static var height: CGFloat { LosttyWindowStyle.isMockup ? 46 : LosttyWindowStyle.barHeight }

    @ObservedObject var model: ExtensionSidebarModel
    @ObservedObject private var usage = ClaudeUsageRuntime.shared
    @ObservedObject private var skins = SkinsRuntime.shared.manager
    @ObservedObject private var style = WindowStylePreferences.shared
    @ObservedObject private var sharpens = PaneSharpens.shared
    @ObservedObject private var switches = ClaudeModelQueue.shared
    @ObservedObject private var agentModels = PaneAgentModels.shared
    @State private var width: CGFloat = 0
    /// This bar's pane only: observing the monitor would redraw every
    /// card's bar whenever any pane's numbers moved.
    @State private var resources: PaneResources?
    @State private var showsReadings = false

    private var pane: UUID? { model.focusedSurfaceID }
    private var chrome: NSColor { model.cardColor ?? model.chromeColor ?? .windowBackgroundColor }
    private var ink: Color { chrome.isLight ? .black : .white }
    private var accent: Color {
        pane.flatMap { skins.effectiveSkin($0) }.map { Color(rgb: $0.accent) } ?? ink.opacity(0.8)
    }
    private var hasSession: Bool { pane.map { usage.sessions.contains($0) } ?? false }

    var body: some View {
        let fit = self.fit
        return ZStack {
            if model.showsApps {
                ExtensionAppsRow(model: model, ink: ink)
                    // Clear of the apps button.
                    .padding(.leading, 12)
                    .padding(.trailing, 44)
                    .transition(.opacity)
            }
            HStack(spacing: 0) {
                if !model.showsApps { meters(fit.style).transition(.opacity) }
                Spacer(minLength: 0)
                if let agent, !model.showsApps, fit.showsModel {
                    if agent == .claude {
                        sharpenSwitch
                            .transition(.opacity)
                    }
                    modelLabel(agent)
                        .padding(.trailing, ClaudeUsageFit.gap)
                        .transition(.opacity)
                }
                if !model.available.isEmpty { appsButton }
            }
            .padding(.leading, ClaudeUsageFit.leading)
            .padding(.trailing, 8)
        }
        .animation(.easeOut(duration: 0.15), value: model.showsApps)
        // Sampled while the bar shows this pane.
        .task(id: pane) {
            resources = nil
            guard let pane else { return }
            let monitor = PaneResourceMonitor.shared
            monitor.watch(pane)
            defer { monitor.unwatch(pane) }
            for await reading in monitor.$resources.map({ $0[pane] }).removeDuplicates().values {
                resources = reading
            }
        }
        .font(ClaudeUsageFont.font(size: 12))
        .lineLimit(1)
        // Never wider than the window: a narrow one truncates the text.
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: LosttyWindowStyle.barHeight)
        .frame(height: Self.height, alignment: .bottom)
        .clipped()
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { width = geo.size.width }
                .onChange(of: geo.size.width) { width = $0 }
        })
        .background(Color(nsColor: chrome))
    }

    /// The pane's agent whose model the bar shows: Claude with a session,
    /// else Codex or Gemini once their hooks named theirs.
    private var agent: TerminalAgent? {
        if hasSession { return .claude }
        return pane.flatMap { agentModels.models[$0]?.agent }
    }

    private var modelName: String {
        guard let pane else { return "" }
        if hasSession { return usage.models[pane] ?? "" }
        _ = agentModels.lists
        return agentModels.models[pane].map(agentModels.name) ?? ""
    }

    /// The model a switch waits to change to.
    private var nextModel: String? { pane.flatMap { switches.queued[$0]?.model.name } }
    private var modelText: String { "✳ " + modelName + (nextModel.map { " → " + $0 } ?? "") }

    /// The meters' style at the bar's width, and whether the model fits.
    private var fit: (style: ClaudeUsageFit.Style, showsModel: Bool) {
        ClaudeUsageFit.fit(
            width: width,
            model: modelName.isEmpty ? nil
                : ClaudeUsageFont.width(modelText) + (agent == .claude ? Self.sharpenSwitchWidth : 0),
            meters: ClaudeUsageFit.styles.map(metersWidth))
    }

    /// The chips in a style: their text, padding and the space between.
    private func metersWidth(_ style: ClaudeUsageFit.Style) -> CGFloat {
        var width: CGFloat = 0
        if hasSession { width += 16 + 19 + ClaudeUsageFont.width("1000K/1000K") }
        if let resources, Self.isHot(resources) {
            width += 6 + 16 + 44 + ClaudeUsageFont.width(ClaudeUsageFormat.percent(resources.cpu) + PaneResourceMath.memory(resources.memory))
        }
        return width
    }

    /// CPU and memory show only while one is high.
    static func isHot(_ resources: PaneResources) -> Bool {
        resources.cpu > 50 || resources.memory > 1 << 30
    }

    private static let hot = Color(red: 0.92, green: 0.75, blue: 0.24)

    /// Context as a ring and its tokens (84K), always; CPU and memory beside it,
    /// in amber, only while one is high.
    private func meters(_ style: ClaudeUsageFit.Style) -> some View {
        let context = pane.flatMap { usage.contexts[$0] }
        // The ring fills toward auto-compact, not the whole window.
        let percent = context?.compactPercent ?? 0
        let full = percent >= 80
        return HStack(spacing: 6) {
            if hasSession {
                // A click shows every reading, the hidden ones too.
                Button { showsReadings.toggle() } label: {
                    chip(HStack(spacing: 5) {
                    ZStack {
                        Circle().stroke(ink.opacity(0.2), lineWidth: 2)
                        Circle().trim(from: 0, to: min(1, percent / 100))
                            .stroke(full ? Self.hot : ink.opacity(0.8), lineWidth: 2)
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 11, height: 11)
                    Text(ClaudeUsageFormat.thousands(context?.used ?? 0)).foregroundColor(full ? Self.hot : ink.opacity(0.9))
                        + Text("/" + ClaudeUsageFormat.thousands(context?.compactPoint ?? 0)).foregroundColor(ink.opacity(0.5))
                })
                }
                .buttonStyle(.plain)
                .help("Context: about \(ClaudeUsageFormat.percent(percent)) of the way to auto-compact")
                .background(ReadingsAnchor(isShown: $showsReadings) { readings(context) })
            }
            if let resources, Self.isHot(resources) {
                chip(HStack(spacing: 5) {
                    Image(systemName: "cpu").font(.system(size: 10.5)).foregroundStyle(ink.opacity(0.55))
                    Text(ClaudeUsageFormat.percent(resources.cpu))
                    Image(systemName: "memorychip").font(.system(size: 10.5)).foregroundStyle(ink.opacity(0.55)).padding(.leading, 5)
                    Text(PaneResourceMath.memory(resources.memory))
                }
                .foregroundColor(Self.hot)
                .help("CPU and memory used by what runs in this pane"))
            }
        }
    }

    /// Every reading in full, the hidden ones too: a plain card under the
    /// bar.
    private func readings(_ context: ClaudeUsageReport.Context?) -> some View {
        let rows: [(String, String)] = [
            ("Context", context.map { "\(ClaudeUsageFormat.thousands($0.used))/\(ClaudeUsageFormat.thousands($0.compactPoint))" } ?? "–"),
            ("CPU", resources.map { ClaudeUsageFormat.percent($0.cpu) } ?? "–"),
            ("Memory", resources.map { PaneResourceMath.memory($0.memory) } ?? "–"),
        ]
        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(rows, id: \.0) { row in
                GridRow {
                    Text(row.0).foregroundStyle(Color(nsColor: LosttyWindowStyle.nsColor(LosttyWindowStyle.mockupText)).opacity(0.55))
                    Text(row.1).foregroundStyle(Color(nsColor: LosttyWindowStyle.nsColor(LosttyWindowStyle.mockupText)))
                }
            }
        }
        .font(ClaudeUsageFont.font(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(nsColor: LosttyWindowStyle.nsColor(LosttyWindowStyle.mockupBar)), in: RoundedRectangle(cornerRadius: 8))
        .fixedSize()
    }

    private func chip(_ content: some View) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
    }

    /// A 2x2 grid; lit while the bar shows the apps.
    private var appsButton: some View {
        Button { model.toggleApps() } label: {
            Image(systemName: model.showsApps ? "square.grid.2x2.fill" : "square.grid.2x2")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(model.showsApps ? 0.9 : 0.5))
                .frame(width: 24, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(ink.opacity(model.showsApps ? 0.12 : 0)))
                .frame(width: 28, height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.showsApps ? "Hide apps" : "Show apps")
        .help("Apps")
    }

    static let sharpenSwitchWidth: CGFloat = 28

    /// This pane's prompt sharpener (`PaneSharpens`), off in a new
    /// terminal; lit while on.
    private var sharpenSwitch: some View {
        let isOn = pane.map(sharpens.isOn) ?? false
        return Button {
            guard let pane else { return }
            sharpens.setOn(!isOn, for: pane)
        } label: {
            Image(systemName: "wand.and.sparkles")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOn ? accent : ink.opacity(0.4))
                .frame(width: 24, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(ink.opacity(isOn ? 0.12 : 0)))
                .frame(width: Self.sharpenSwitchWidth, height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isOn ? "Stop sharpening prompts" : "Sharpen prompts")
        .help(isOn
            ? "Sharpening this terminal's prompts. Click to send them as typed."
            : "Sharpen this terminal's prompts: a sloppy one is rewritten before Claude reads it.")
    }

    /// Picks the pane's model (`ClaudeModelQueue`): at once when its agent
    /// is free, else once its turn ends, shown as `Opus → Sonnet` till then.
    private func modelLabel(_ agent: TerminalAgent) -> some View {
        Menu {
            ForEach(ClaudeModelSwitch.menuModels(for: agent), id: \.id) { choice in
                Button {
                    if let pane { switches.pick(choice, in: pane, agent: agent, current: modelName) }
                } label: {
                    if choice.name == (nextModel ?? modelName) {
                        Label(choice.name, systemImage: "checkmark")
                    } else {
                        Text(choice.name)
                    }
                }
            }
            if let pane, let nextModel {
                Divider()
                Button("Don't Switch to \(nextModel)") { switches.cancel(pane) }
            }
        } label: {
            Self.mark(agent)
                + Text(modelName).foregroundColor(ink.opacity(0.6))
                + Text(nextModel.map { " → " + $0 } ?? "").foregroundColor(ink.opacity(0.9))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(nextModel.map { "Switches to \($0) when \(agent.name) finishes" } ?? "Switch model")
    }

    /// The agent's mark before its model: Claude's ✳, Codex's </>, Gemini's ✦.
    private static func mark(_ agent: TerminalAgent) -> Text {
        switch agent {
        case .claude: Text("✳ ").foregroundColor(Color(red: 0.85, green: 0.47, blue: 0.34))
        case .codex: Text(Image(systemName: "chevron.left.forwardslash.chevron.right")) + Text(" ")
        case .agy: Text("✦ ").foregroundColor(Color(red: 0.32, green: 0.55, blue: 0.98))
        }
    }

    /// `Context ▓▓░░░░░░░░ 50K`, as `contextLine` draws it in `style`.
    private func contextText(_ style: ClaudeUsageFit.Style) -> String {
        let context = pane.flatMap { usage.contexts[$0] }
        return (style.labels ? "Context " : "") + ClaudeUsageBlocks.string(context?.percent ?? 0, cells: style.cells)
            + (style.cells > 0 ? " " : "") + ClaudeUsageFormat.thousands(context?.used ?? 0)
    }

    /// `CPU 12%  Mem 340M`, as `resourcesLine` draws it in `style`.
    private func resourcesText(_ resources: PaneResources, _ style: ClaudeUsageFit.Style) -> String {
        let cpu = ClaudeUsageFormat.percent(resources.cpu), memory = PaneResourceMath.memory(resources.memory)
        return style.labels ? "CPU \(cpu)  Mem \(memory)" : "\(cpu) \(memory)"
    }

    private func resourcesLine(_ resources: PaneResources, _ style: ClaudeUsageFit.Style) -> some View {
        let cpu = ClaudeUsageFormat.percent(resources.cpu), memory = PaneResourceMath.memory(resources.memory)
        let label = ink.opacity(0.6), value = ink.opacity(0.9)
        return Group {
            if style.labels {
                Text("CPU ").foregroundColor(label) + Text(cpu).foregroundColor(value)
                    + Text("  Mem ").foregroundColor(label) + Text(memory).foregroundColor(value)
            } else {
                Text(cpu + " " + memory).foregroundColor(value)
            }
        }
        .help("CPU and memory used by what runs in this pane")
    }

    /// The number alone takes the meter's color, so it still shows how full.
    private func number(_ percent: Double, _ style: ClaudeUsageFit.Style) -> Color {
        style.cells > 0 ? ink.opacity(0.9) : ClaudeUsageBlocks.fill(for: percent, accent: accent)
    }

    private func contextLine(_ style: ClaudeUsageFit.Style) -> some View {
        let context = pane.flatMap { usage.contexts[$0] }
        let percent = context?.percent ?? 0

        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            if style.labels { Text("Context ").foregroundColor(ink.opacity(0.6)) }
            if style.cells > 0 {
                ClaudeUsageBlocks.text(percent, accent: accent, empty: ink.opacity(0.28), cells: style.cells)
            }
            Text((style.cells > 0 ? " " : "") + ClaudeUsageFormat.thousands(context?.used ?? 0))
                .foregroundColor(number(percent, style))
        }
        .help(style.labels ? "" : "Context")
    }
}

/// How the bar fits its width. The meters sit at the left and take the
/// roomiest style that fits clear of the apps button; the model, the least
/// needed, shows between them only beside the roomiest. The narrowest
/// window keeps the meters as `▓▓░░░ 50K  ▓░░░░ 2%  12% 340M`, or just the
/// numbers in the meters' colors.
enum ClaudeUsageFit {
    struct Style: Equatable {
        let labels: Bool
        let cells: Int
    }

    /// Roomiest first.
    static let styles = [
        Style(labels: true, cells: ClaudeUsageBlocks.cells),
        Style(labels: true, cells: 5),
        Style(labels: false, cells: 5),
        Style(labels: false, cells: 0),
    ]
    /// Space kept between the meters and what's beside them.
    static let gap: CGFloat = 12
    /// The meters' inset from the left edge; their chips pad the text to 12.
    static let leading: CGFloat = 4
    /// The apps button and its inset from the right edge.
    static let trailing: CGFloat = 36

    /// The style for a bar `width` wide, given the model's width (nil with
    /// none) and the meters' in each of `styles`, and whether the model shows.
    static func fit(width: CGFloat, model: CGFloat?, meters: [CGFloat]) -> (style: Style, showsModel: Bool) {
        // The meters, a gap, the model and its gap when shown, the apps button.
        func fits(_ meters: CGFloat, beside model: CGFloat) -> Bool {
            leading + meters + gap + model + trailing <= width
        }
        if let model, let roomiest = meters.first, fits(roomiest, beside: model + gap) {
            return (styles[0], true)
        }
        let index = meters.firstIndex { fits($0, beside: 0) } ?? styles.count - 1
        return (styles[index], false)
    }
}

/// A text meter of block characters: `▓` used, `░` free. The used part
/// turns amber past 70% and red past 90% (`UsageMeter`, which the phone
/// draws too).
enum ClaudeUsageBlocks {
    static let cells = UsageMeter.cells

    /// Used cells for `percent`: any use shows at least one.
    static func filled(_ percent: Double, cells: Int = cells) -> Int {
        UsageMeter.filled(percent, cells: cells)
    }

    static func fill(for percent: Double, accent: Color) -> Color {
        switch UsageMeter.level(percent) {
        case .critical: Color(red: 0.95, green: 0.33, blue: 0.30)
        case .high: Color(red: 0.96, green: 0.68, blue: 0.25)
        case .normal: accent
        }
    }

    static func text(_ percent: Double, accent: Color, empty: Color, cells: Int = cells) -> Text {
        let used = filled(percent, cells: cells)
        return Text(String(repeating: "▓", count: used)).foregroundColor(fill(for: percent, accent: accent))
            + Text(String(repeating: "░", count: cells - used)).foregroundColor(empty)
    }

    /// The meter's characters, uncolored.
    static func string(_ percent: Double, cells: Int = cells) -> String {
        let used = filled(percent, cells: cells)
        return String(repeating: "▓", count: used) + String(repeating: "░", count: cells - used)
    }
}

/// The terminal's default font (JetBrains Mono, bundled from Ghostty's
/// embedded copy), registered for the app on first use; SF Mono if that
/// fails.
enum ClaudeUsageFont {
    private static let name: String? = {
        guard let url = Bundle.main.url(forResource: "JetBrainsMonoNoNF-Regular", withExtension: "ttf"),
              let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first,
              let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String else { return nil }
        if NSFont(name: name, size: 12) == nil {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return NSFont(name: name, size: 12) == nil ? nil : name
    }()

    static func font(size: CGFloat) -> Font {
        name.map { .custom($0, size: size) } ?? .system(size: size, design: .monospaced)
    }

    /// Widths measured so far: the bar measures every style's text each
    /// time any pane's usage changes, and the texts mostly repeat.
    private static let widths: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 512
        return cache
    }()

    /// How wide `text` is in the font, for fitting the bar.
    static func width(_ text: String, size: CGFloat = 12) -> CGFloat {
        let key = "\(size) \(text)" as NSString
        if let width = widths.object(forKey: key) { return CGFloat(width.doubleValue) }
        let font = name.flatMap { NSFont(name: $0, size: size) } ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        let width = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        widths.setObject(NSNumber(value: Double(width)), forKey: key)
        return width
    }
}

/// The Usage app's popover: the weekly limit, when it resets, and how much
/// of it Claude Code and Lostty used; then each model's own weekly limit,
/// such as Fable's (`ClaudeModelLimits`).
struct ClaudeUsageDetails: View {
    @ObservedObject var usage: ClaudeUsageRuntime
    let accent: Color
    @ObservedObject var breakdown: UsageBreakdownRuntime = .shared
    @ObservedObject var modelLimits: ClaudeModelLimits = .shared

    var body: some View {
        let percent = usage.percent(.weekly) ?? 0
        VStack(alignment: .leading, spacing: 3) {
            meter(ClaudeUsageMetric.weekly.title, percent)
            Text(usage.sevenDay?.resetsAt.map { ClaudeUsageFormat.reset($0, now: usage.now()) } ?? " ")
                .font(ClaudeUsageFont.font(size: 10))
                .foregroundStyle(.secondary)
            if let line = breakdown.line(.weekly, usage: usage) {
                Text(line)
                    .font(ClaudeUsageFont.font(size: 10))
                    .foregroundStyle(.secondary)
            }
            ForEach(modelLimits.limits, id: \.name) { limit in
                meter(limit.name, limit.percent).padding(.top, 8)
                Text(limit.reset.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? " ")
                    .font(ClaudeUsageFont.font(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .font(ClaudeUsageFont.font(size: 12))
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(width: 320)
        .onAppear {
            breakdown.refresh()
            modelLimits.refresh()
        }
    }

    private func meter(_ title: String, _ percent: Double) -> some View {
        HStack(spacing: 0) {
            Text(title)
            Spacer(minLength: 10)
            (ClaudeUsageBlocks.text(percent, accent: accent, empty: Color.primary.opacity(0.25))
                + Text(" " + ClaudeUsageFormat.percent(percent)))
                .fixedSize()
        }
    }
}

extension NSColor {
    /// Relative luminance above the midpoint: dark ink reads better on it.
    var isLight: Bool {
        guard let c = usingColorSpace(.sRGB) else { return false }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.6
    }
}
/// Shows `content` in a plain borderless panel just under the view it
/// backs, left edges together: no arrow, no material. A click anywhere
/// else closes it.
private struct ReadingsAnchor<Content: View>: NSViewRepresentable {
    @Binding var isShown: Bool
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        guard isShown, let window = view.window else { return coordinator.close() }
        let host = NSHostingView(rootView: content())
        let size = host.fittingSize
        let anchor = window.convertToScreen(view.convert(view.bounds, to: nil))
        let frame = NSRect(x: anchor.minX, y: anchor.minY - 6 - size.height, width: size.width, height: size.height)
        if let panel = coordinator.panel {
            panel.contentView = host
            panel.setFrame(frame, display: true)
            return
        }
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.contentView = host
        window.addChildWindow(panel, ordered: .above)
        coordinator.panel = panel
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak view] event in
            // A click on the ring itself toggles through its own button.
            if let view, event.window === view.window, view.convert(view.bounds, to: nil).contains(event.locationInWindow) { return event }
            isShown = false
            return event
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.close() }

    @MainActor
    final class Coordinator {
        var panel: NSPanel?
        var monitor: Any?

        func close() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            panel?.parent?.removeChildWindow(panel!)
            panel?.orderOut(nil)
            panel = nil
        }
    }
}

#endif
