#if os(macOS)
import AppKit
import SwiftUI

/// Orca: the owner changes a card's tier from its title bar menu. Make
/// Royal cuts a peasant's link to its royal (a stranded one just goes
/// up). Make Peasant… lets go the terminals a royal opened, then waits for
/// a click on the royal card it will serve; Esc or a click off the cards
/// cancels.
extension CanvasController {
    func orcaTierItem(for card: CardController) -> NSMenuItem? {
        let panes = card.surfaceTree.map(\.id)
        guard !panes.isEmpty else { return nil }
        switch OrcaTier.of(panes, parents: SpawnCap.shared.parents) {
        case .peasant:
            return OrcaMenuAction.item("Make Royal") { SpawnCap.shared.makeRoyal(panes) }
        case .royal:
            return OrcaMenuAction.item("Make Peasant…") { [weak self, weak card] in
                guard let self, let card else { return }
                OrcaRoyalPick.start(for: card, on: self)
            }
        }
    }
}

/// Make Peasant…'s wait for a click on the royal card: a hint at the top
/// of the canvas until then.
@MainActor
final class OrcaRoyalPick {
    private static var current: OrcaRoyalPick?

    private weak var card: CardController?
    private weak var canvas: CanvasController?
    private let hint: NSView
    private var monitor: Any?

    static func start(for card: CardController, on canvas: CanvasController) {
        current?.end()
        current = OrcaRoyalPick(card: card, canvas: canvas)
    }

    private init(card: CardController, canvas: CanvasController) {
        self.card = card
        self.canvas = canvas
        hint = NSHostingView(rootView: OrcaRoyalPickHint(name: card.agentName ?? "this card"))
        let surface = canvas.surface
        hint.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.topAnchor.constraint(equalTo: surface.topAnchor, constant: 14),
            hint.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
        ])
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.take(event) ? nil : event
        }
    }

    /// Whether the pick took `event`.
    private func take(_ event: NSEvent) -> Bool {
        guard let canvas, let card, event.window === canvas.surface.window else {
            end()
            return false
        }
        if event.type == .keyDown {
            guard event.keyCode == 53 else { return false }
            end()
            return true
        }
        let point = canvas.scrollView.document.convert(event.locationInWindow, from: nil)
        guard !canvas.surface.floats(at: event.locationInWindow), let id = canvas.model.card(at: point),
              let royal = canvas.cards.first(where: { $0.id == id }) else {
            end()
            return false
        }
        let panes = royal.surfaceTree.map(\.id)
        guard royal !== card, !panes.isEmpty,
              OrcaTier.of(panes, parents: SpawnCap.shared.parents) == .royal,
              let pane = royal.focusedSurface?.id ?? panes.first else {
            NSSound.beep()
            return true
        }
        SpawnCap.shared.makePeasant(card.surfaceTree.map(\.id), of: pane)
        end()
        return true
    }

    private func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hint.removeFromSuperview()
        if Self.current === self { Self.current = nil }
    }
}

private struct OrcaRoyalPickHint: View {
    let name: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "crown.fill").foregroundStyle(Color(nsColor: NSColor(srgbRed: 0.97, green: 0.76, blue: 0.22, alpha: 1)))
            Text("Click the royal card \(name) will serve").fontWeight(.medium)
            Text("Esc to cancel").foregroundStyle(.secondary)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .fixedSize()
    }
}
#endif
