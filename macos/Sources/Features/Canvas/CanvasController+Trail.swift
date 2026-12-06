#if os(macOS)
import AppKit

extension CanvasController {
    /// Pane `pane`'s agent messaged `target`: the trail between their
    /// cards. Nothing when the trail is off, the target isn't on this
    /// canvas, or both are in one card.
    func messageSent(from pane: UUID, to target: ClaudeRuntime.MessageTarget, arrives: Bool) {
        guard !UserDefaults.ghostty.bool(forKey: MessageTrail.offKey),
              let sender = cards.first(where: { $0.surfaceTree.contains { $0.id == pane } }),
              let from = model.card(sender.id)?.frame else { return }
        let receiver: CardController? = switch target {
        case .pane(let id): cards.first { $0.surfaceTree.contains { $0.id == id } }
        case .agent(let name): cards.first { $0.surfaceTree.contains { self.agentName(of: $0.id) == name } }
        }
        guard let receiver, receiver.id != sender.id, let to = model.card(receiver.id)?.frame else { return }
        let name: String = if case .agent(let name) = target { name } else { CanvasModel.noticeTitle(receiver.title) }
        surface.trailState.fire(MessageTrail.Flight(
            from: from, to: to, card: receiver.id, name: name, arrives: arrives,
            still: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    }
}
#endif
