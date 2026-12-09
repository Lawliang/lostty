#if os(macOS)
import AppKit
import SwiftUI

/// Orca: one bottom bar's edit mode and the drag in it. Not saved: the
/// bar's modules are (`OrcaBarStore`). Editing shows the modules the bar
/// lacks as pills under the card; a drag from a pill or from the bar
/// carries a pill under the pointer and previews where it would land.
@MainActor
final class OrcaBarEdit: ObservableObject {
    struct Target: Equatable {
        let lane: OrcaBarGroups.Lane
        let index: Int
    }

    @Published private(set) var editing = false
    /// The pills are down; false while they slide back up.
    @Published private(set) var pillsOpen = false
    @Published private(set) var dragging: OrcaBarModule?
    /// The drag started on a module in the bar, not on a pill.
    @Published private(set) var fromInstalled = false
    @Published private(set) var target: Target?
    /// A module from the bar is held outside the card: a drop removes it.
    @Published private(set) var outside = false

    /// Where the bar's modules, drop targets and lanes are, in the bar.
    var frames: [String: CGRect] = [:]
    var laneFrames: [OrcaBarGroups.Lane: CGRect] = [:]
    weak var anchor: OrcaBarAnchorView?

    private let store = OrcaBarStore.shared
    private let pills = OrcaFloat(), ghost = OrcaFloat(), tip = OrcaFloat()
    private var monitors: [Any] = []
    private var follow: Timer?
    /// The module the drag last swapped places with, until the pointer
    /// is off it.
    private var passed: OrcaBarModule?
    /// Escape ended the drag; the press is still down.
    private var cancelled = false
    private var tipOwner: String?

    static let pillsHeight: CGFloat = 8 + 34 + 25
    static let slideIn = Animation.timingCurve(0.2, 0.75, 0.25, 1, duration: 0.17)

    func toggle() {
        if editing { end() } else { begin() }
    }

    private func begin() {
        guard let window = anchor?.window else { return }
        hideTip()
        editing = true
        pills.show(OrcaBarPills(edit: self), in: window, interactive: true)
        placePills()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.editing else { return }
            self.pillsOpen = true
        }
        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.keyCode == 53 else { return event }
                if self.dragging != nil { self.cancelDrag() } else { self.end() }
                return nil
            },
            // A click outside the bar and its pills ends the edit.
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self else { return event }
                let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
                let inBar = self.anchor?.onScreen?.contains(point) ?? false
                if !inBar, !(self.pills.frame?.contains(point) ?? false) { self.end() }
                return event
            },
        ].compactMap { $0 }
        // The card may move or zoom under the pills.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.placePills()
                // Escape with the pointer held still.
                if self.dragging != nil, CGEventSource.keyState(.combinedSessionState, key: 53) { self.cancelDrag() }
            }
        }
        // Common modes: it must tick while a press holds the event loop.
        RunLoop.main.add(timer, forMode: .common)
        follow = timer
    }

    func end() {
        guard editing else { return }
        resetDrag()
        editing = false
        pillsOpen = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        follow?.invalidate()
        follow = nil
        // Once the pills have slid back up.
        let wait = 0.19 + 0.04 * Double(max(0, store.groups.available.count - 1))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, !self.editing else { return }
            self.pills.hide()
        }
    }

    private func placePills() {
        guard editing, let anchor, anchor.window != nil, let card = anchor.cardOnScreen else { return end() }
        pills.place(NSRect(x: card.minX, y: card.minY - Self.pillsHeight, width: card.width, height: Self.pillsHeight))
    }

    // MARK: Removing

    func remove(_ module: OrcaBarModule) {
        withAnimation(Self.slideIn) { store.update { $0.remove(module) } }
    }

    // MARK: Dragging

    /// The pointer moved with `module` held, from the bar (`installed`) or
    /// from a pill.
    func dragChanged(_ module: OrcaBarModule, installed: Bool) {
        guard editing, !cancelled, let anchor, let window = anchor.window else { return }
        // A press holds the event loop, so Escape never reaches the key
        // monitor: its key is read here, as the pointer moves.
        if dragging != nil, CGEventSource.keyState(.combinedSessionState, key: 53) { return cancelDrag() }
        let mouse = NSEvent.mouseLocation
        if dragging == nil {
            hideTip()
            dragging = module
            fromInstalled = installed
            // The resting pill: the lit one is the edited bar's own color.
            ghost.show(OrcaBarPill(module: module, lit: false), in: window, interactive: false)
        }
        if let size = ghost.frame?.size {
            ghost.place(NSRect(x: mouse.x - size.width / 2, y: mouse.y - size.height / 2, width: size.width, height: size.height))
        }
        guard let card = anchor.cardOnScreen, let point = anchor.local(mouse) else { return }
        let nowOutside = fromInstalled && !card.contains(mouse)
        if nowOutside != outside {
            outside = nowOutside
            pills.setHidden(nowOutside)
            // Off the card the held pill turns red, with an X: a drop removes it.
            let size = ghost.show(OrcaBarPill(module: module, lit: false, removing: nowOutside), in: window, interactive: false)
            ghost.place(NSRect(x: mouse.x - size.width / 2, y: mouse.y - size.height / 2, width: size.width, height: size.height))
        }
        var next: Target?
        if anchor.bounds.contains(point) {
            let lane = lane(at: point.x)
            // Over the gap it opened, it stays: the gap moving under the
            // pointer would otherwise flip it back and forth.
            let others = store.groups[lane].filter { $0 != module }
            let under = others.firstIndex { other in frames[other.rawValue].map { $0.minX...$0.maxX ~= point.x } ?? false }
            if under.map({ others[$0] }) != passed { passed = nil }
            if let target, target.lane == lane, let gap = frames["target." + lane.rawValue], gap.minX...gap.maxX ~= point.x {
                next = target
            } else if let under, let target, target.lane == lane {
                // Onto a neighbour: it's taken as headed past it, so the
                // two swap at once. Once per pass, or the neighbour sliding
                // under the pointer would swap them back.
                if passed == nil {
                    passed = others[under]
                    next = Target(lane: lane, index: target.index <= under ? under + 1 : under)
                } else {
                    next = target
                }
            } else {
                let midpoints = others.compactMap { frames[$0.rawValue]?.midX }
                next = Target(lane: lane, index: OrcaBarGroups.insertionIndex(x: point.x, midpoints: midpoints, reversed: lane == .right))
                passed = under.map { others[$0] }
            }
        } else {
            passed = nil
        }
        if next != target {
            withAnimation(OrcaLook.slide) { target = next }
        }
    }

    /// The press ended: on a target the module lands there; a module from
    /// the bar let go outside the card is removed; anywhere else nothing
    /// changes.
    func dragEnded() {
        defer { cancelled = false }
        guard let module = dragging, !cancelled else { return resetDrag() }
        let target = target, removes = outside && fromInstalled
        withAnimation(Self.slideIn) {
            if let target {
                store.update { $0.place(module, in: target.lane, at: target.index) }
            } else if removes {
                store.update { $0.remove(module) }
            }
            resetDrag()
        }
    }

    private func cancelDrag() {
        cancelled = true
        withAnimation(OrcaLook.slide) { resetDrag() }
    }

    private func resetDrag() {
        dragging = nil
        passed = nil
        fromInstalled = false
        target = nil
        outside = false
        ghost.hide()
        pills.setHidden(false)
    }

    /// The lane a drag at `x` is over: whichever side of the middle of the
    /// room between them.
    private func lane(at x: CGFloat) -> OrcaBarGroups.Lane {
        let leftEnd = laneFrames[.left]?.maxX ?? 0
        let rightStart = laneFrames[.right]?.minX ?? anchor?.bounds.maxX ?? 0
        return x < (leftEnd + rightStart) / 2 ? .left : .right
    }

    /// How wide a drop target for `module` is: its own width and a little.
    func targetWidth(_ module: OrcaBarModule) -> CGFloat {
        let own = frames[module.rawValue]?.width ?? OrcaBarPill.estimate(module)
        return max(34, own + 8)
    }

    // MARK: The usage ring's tip

    /// Shows `text` over (or under) `frame`, a rect in the bar.
    func showTip(_ text: String, owner: String, at frame: CGRect, above: Bool) {
        guard !editing, let anchor, let window = anchor.window else { return }
        tipOwner = owner
        let rect = window.convertToScreen(anchor.convert(frame, to: nil))
        let size = tip.show(OrcaBarTip(text: text), in: window, interactive: false)
        tip.place(NSRect(
            x: rect.minX, y: above ? rect.maxY + 7 : rect.minY - 7 - size.height, width: size.width, height: size.height))
    }

    func hideTip(owner: String? = nil) {
        guard owner == nil || owner == tipOwner else { return }
        tipOwner = nil
        tip.hide()
    }
}

/// A borderless panel over the window, for what the bar shows outside its
/// card: the pills, the pill under the pointer, a tip.
@MainActor
final class OrcaFloat {
    private var panel: NSPanel?

    var frame: NSRect? { panel?.frame }

    /// Shows `view`, at its own size until placed.
    @discardableResult
    func show<Content: View>(_ view: Content, in parent: NSWindow, interactive: Bool) -> CGSize {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let panel = self.panel ?? {
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .floating
            parent.addChildWindow(panel, ordered: .above)
            self.panel = panel
            return panel
        }()
        panel.ignoresMouseEvents = !interactive
        panel.contentView = host
        panel.setContentSize(size)
        return size
    }

    func place(_ frame: NSRect) {
        guard let panel, panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    func setHidden(_ hidden: Bool) {
        panel?.alphaValue = hidden ? 0 : 1
    }

    func hide() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
    }
}

/// Fills the bar, to say where it and its card are on screen.
final class OrcaBarAnchorView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var onScreen: NSRect? {
        window?.convertToScreen(convert(bounds, to: nil))
    }

    /// The card it's in; a window's whole content when it isn't on a canvas.
    var cardOnScreen: NSRect? {
        var view: NSView? = self
        while let next = view, !(next is CardView) { view = next.superview }
        guard let card = view ?? window?.contentView else { return nil }
        return window?.convertToScreen(card.convert(card.bounds, to: nil))
    }

    /// A screen point in the bar, from its top left.
    func local(_ screen: NSPoint) -> CGPoint? {
        window.map { convert($0.convertPoint(fromScreen: screen), from: nil) }
    }
}

struct OrcaBarAnchor: NSViewRepresentable {
    let edit: OrcaBarEdit

    func makeNSView(context: Context) -> OrcaBarAnchorView {
        let view = OrcaBarAnchorView()
        edit.anchor = view
        return view
    }

    func updateNSView(_ view: OrcaBarAnchorView, context: Context) {
        edit.anchor = view
    }
}

/// A module as a pill: under the card while the bar is edited, and under
/// the pointer in a drag.
struct OrcaBarPill: View {
    let module: OrcaBarModule
    let lit: Bool
    /// Held off the card: red, with the bar's X.
    var removing = false

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 20, height: 20).foregroundStyle(OrcaLook.meta)
            Text(module.name).font(.system(size: 13)).foregroundStyle(OrcaLook.text)
            if removing { OrcaBarCross().padding(.leading, 2) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(removing ? OrcaBarCross.red.opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .background(lit ? OrcaLook.tint : OrcaLook.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .fixedSize()
    }

    @ViewBuilder private var icon: some View {
        switch module {
        case .model: OrcaBarArt.stroked(OrcaBarArt.model, width: 1.25 * 20 / 16)
        case .wand: OrcaBarArt.stroked(OrcaBarArt.wand, width: 1.25 * 20 / 16)
        default: OrcaBarArt.stroked(OrcaBarArt.cpu, width: 1.2 * 20 / 16)
        }
    }

    /// About how wide `module` is in the bar, before it has been there.
    static func estimate(_ module: OrcaBarModule) -> CGFloat {
        switch module {
        case .usage: 30
        case .model: 104
        case .wand: 66
        case .context: 96
        case .cpu: 52
        case .ram: 70
        }
    }
}

/// The modules the bar lacks, as pills that drop down from behind the
/// card's bottom edge, one after another. One under the pointer says
/// "Drag to add" beneath it.
struct OrcaBarPills: View {
    @ObservedObject var edit: OrcaBarEdit
    @ObservedObject private var store = OrcaBarStore.shared
    @State private var hovered: OrcaBarModule?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(store.groups.available.enumerated()), id: \.element) { index, module in
                    let lit = hovered == module && edit.dragging == nil
                    OrcaBarPill(module: module, lit: hovered == module)
                        .overlay(alignment: .bottom) {
                            Text("Drag to add")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.top, 3)
                                .offset(y: lit ? 0 : -20)
                                .opacity(lit ? 1 : 0)
                                .frame(width: 110, height: 22, alignment: .top)
                                .clipped()
                                .offset(y: 22)
                                .animation(reduceMotion ? nil : .timingCurve(0.2, 0.75, 0.25, 1, duration: 0.14), value: lit)
                                .allowsHitTesting(false)
                        }
                        .animation(OrcaLook.quick, value: hovered)
                        .onHover { inside in
                            if inside { hovered = module } else if hovered == module { hovered = nil }
                        }
                        .gesture(DragGesture(minimumDistance: 3)
                            .onChanged { _ in edit.dragChanged(module, installed: false) }
                            .onEnded { _ in edit.dragEnded() })
                        .modifier(drop(index))
                        .accessibilityLabel("\(module.name): drag to add")
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 25)
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: OrcaBarEdit.pillsHeight, alignment: .top)
    }

    /// The drop for the `index`th pill.
    private func drop(_ index: Int) -> OrcaBarDrop {
        OrcaBarDrop(open: edit.pillsOpen, delay: reduceMotion ? nil : Double(index) * 0.04)
    }
}

/// Down from behind the card when `open`, back up when not; `delay` nil
/// is no motion.
private struct OrcaBarDrop: ViewModifier {
    let open: Bool
    let delay: Double?

    func body(content: Content) -> some View {
        content
            .offset(y: open ? 0 : -48)
            .opacity(open ? 1 : 0)
            .animation(delay.map { OrcaBarEdit.slideIn.delay($0) }, value: open)
    }
}

/// The red X that removes a module.
struct OrcaBarCross: View {
    static let red = Color(red: 1, green: 0x45 / 255, blue: 0x4F / 255)

    var body: some View {
        ZStack {
            Capsule().frame(width: 15, height: 2).rotationEffect(.degrees(45))
            Capsule().frame(width: 15, height: 2).rotationEffect(.degrees(-45))
        }
        .foregroundStyle(Self.red)
        .frame(width: 12, height: 12)
    }
}

struct OrcaBarTip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(OrcaLook.text)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color(red: 0x30 / 255, green: 0x2D / 255, blue: 0x35 / 255), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(red: 0x49 / 255, green: 0x44 / 255, blue: 0x4F / 255)))
            .fixedSize()
    }
}

/// A menu at the pointer, each item running its own closure.
@MainActor
final class OrcaMenu: NSObject {
    struct Item {
        let title: String
        let checked: Bool
        let action: () -> Void
    }

    private var actions: [() -> Void] = []

    /// Shows `items` (nil is a separator) and waits for a pick.
    static func pop(_ items: [Item?]) {
        guard let event = NSApp.currentEvent, let view = event.window?.contentView else { return }
        let holder = OrcaMenu()
        let menu = NSMenu()
        for item in items {
            guard let item else {
                menu.addItem(.separator())
                continue
            }
            let entry = NSMenuItem(title: item.title, action: #selector(run(_:)), keyEquivalent: "")
            entry.target = holder
            entry.tag = holder.actions.count
            entry.state = item.checked ? .on : .off
            holder.actions.append(item.action)
            menu.addItem(entry)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func run(_ sender: NSMenuItem) {
        actions[sender.tag]()
    }
}

/// The design's icons, from its SVG path data, each in a 16 point box.
enum OrcaBarArt {
    static let model = OrcaSVG.path("M8 1.5v13M1.5 8h13M3.4 3.4l9.2 9.2m0-9.2-9.2 9.2")
    static let wand = OrcaSVG.path("m3 13 8-8 2 2-8 8zM3 2v4M1 4h4M12 1v4m-2-2h4M12 11v4m-2-2h4")
    static let chevron = OrcaSVG.path("m2 4 3 3 3-3")
    static let context: Path = {
        var path = Path(ellipseIn: CGRect(x: 2.5, y: 2.5, width: 11, height: 11))
        path.addPath(OrcaSVG.path("M8 2.5v5.5h5.5"))
        return path
    }()
    static let cpu: Path = {
        var path = Path(roundedRect: CGRect(x: 4, y: 4, width: 8, height: 8), cornerRadius: 1.3)
        path.addRoundedRect(in: CGRect(x: 6.5, y: 6.5, width: 3, height: 3), cornerSize: CGSize(width: 0.4, height: 0.4))
        path.addPath(OrcaSVG.path("M6 2v2m4-2v2M6 12v2m4-2v2M2 6h2m-2 4h2m8-4h2m-2 4h2"))
        return path
    }()
    static let ram: Path = {
        var path = Path(roundedRect: CGRect(x: 2, y: 4, width: 12, height: 7), cornerRadius: 1.2)
        path.addPath(OrcaSVG.path("M5 6.5v2M8 6.5v2m3-2v2M4 11v2m3-2v2m3-2v2m3-2v2"))
        return path
    }()

    /// `path`, drawn in a 16 point box, as a line `width` wide in the
    /// view's own size.
    static func stroked(_ path: Path, box: CGFloat = 16, width: CGFloat) -> some View {
        OrcaGlyph(path: path, box: CGRect(x: 0, y: 0, width: box, height: box))
            .stroke(style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}

/// A path drawn in `box`, scaled to the view.
struct OrcaGlyph: Shape {
    let path: Path
    let box: CGRect

    func path(in rect: CGRect) -> Path {
        path.applying(CGAffineTransform(translationX: -box.minX, y: -box.minY))
            .applying(CGAffineTransform(scaleX: rect.width / box.width, y: rect.height / box.height))
    }
}
#endif
