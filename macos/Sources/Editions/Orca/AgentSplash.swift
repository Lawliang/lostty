#if os(macOS)
import AppKit
import SwiftUI

/// Orca: a new terminal whose agent is starting shows the Lostty wordmark,
/// a band of light crossing it, until the agent's start hook reports in
/// (`ClaudeMessage.isStart`), a key is pressed in it, or `longest` passes.
@MainActor
final class AgentSplash: ObservableObject {
    static let shared = AgentSplash()
    /// The splash never stays longer than this.
    static let longest: TimeInterval = 5
    /// After the start hook, time for the agent to draw its first screen.
    static let settle: TimeInterval = 0.2

    /// Each pane showing the splash, with its agent's name.
    @Published private(set) var showing: [UUID: String] = [:]
    private var keys: Any?

    func show(_ pane: UUID, agent: String) {
        showing[pane] = agent
        watchKeys()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.longest) {
            MainActor.assumeIsolated { AgentSplash.shared.lift(pane) }
        }
    }

    func started(_ pane: UUID) {
        guard showing[pane] != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) {
            MainActor.assumeIsolated { AgentSplash.shared.lift(pane) }
        }
    }

    func lift(_ pane: UUID) {
        guard showing.removeValue(forKey: pane) != nil else { return }
        if showing.isEmpty, let keys {
            NSEvent.removeMonitor(keys)
            self.keys = nil
        }
    }

    private func watchKeys() {
        guard keys == nil else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if let view = event.window?.firstResponder as? Ghostty.SurfaceView {
                    AgentSplash.shared.lift(view.id)
                }
            }
            return event
        }
    }
}

/// The splash over one pane, in the terminal's own background colour.
struct AgentSplashOverlay: View {
    let surfaceID: UUID
    let background: Color
    @ObservedObject private var splash = AgentSplash.shared

    var body: some View {
        ZStack {
            if let agent = splash.showing[surfaceID] {
                ZStack {
                    background
                    VStack(spacing: 10) {
                        ShiningWord(text: "Lostty")
                        Text("Starting \(agent)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.4))
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: splash.showing[surfaceID] != nil)
        .allowsHitTesting(false)
    }
}

/// A word with a band of light running through it, as Claude Code draws
/// its working word (the phone's `WorkingLine`): one pass every `sweep`.
/// Still under Reduce Motion.
private struct ShiningWord: View {
    static let sweep: TimeInterval = 2.2

    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let word = Text(text).font(.system(size: 44, weight: .bold)).tracking(-1)
        if reduceMotion {
            word.foregroundStyle(Color.white.opacity(0.8))
        } else {
            TimelineView(.animation) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.sweep) / Self.sweep
                // The band's centre runs from just left of the word to just right of it.
                let x = -0.3 + 1.6 * phase
                word
                    .foregroundStyle(Color.white.opacity(0.28))
                    .overlay {
                        word
                            .foregroundStyle(Color.white)
                            .mask(LinearGradient(
                                colors: [.clear, .white, .clear],
                                startPoint: UnitPoint(x: x - 0.25, y: 0.5),
                                endPoint: UnitPoint(x: x + 0.25, y: 0.5)))
                    }
            }
        }
    }
}
#endif
