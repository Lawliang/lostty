#if os(macOS)
import SwiftUI

/// "Ready for response": shown over a pane whose Claude finished (or asks
/// for permission) while you were elsewhere, worded for why it waits
/// ("Needs your OK", "Has a question", "Failed"). The pane dims and blurs, and
/// the words type out in the middle, small and lowercase (see
/// `ReadyAnimation`). Clicks pass through, so clicking the pane focuses it,
/// which dismisses the overlay.
struct ClaudeReadyOverlay: View {
    let surfaceID: UUID
    /// The pane's cell size in points, to match the terminal's text size.
    let cellSize: CGSize
    @StateObject private var claude: PaneClaude

    init(surfaceID: UUID, cellSize: CGSize) {
        self.surfaceID = surfaceID
        self.cellSize = cellSize
        _claude = StateObject(wrappedValue: PaneClaude(surfaceID))
    }

    var body: some View {
        if claude.awaiting {
            ReadyLine(
                text: (claude.wait ?? .finished).readyText,
                fontSize: Self.fontSize(cellHeight: cellSize.height))
                .id(claude.wait)
                .allowsHitTesting(false)
        }
    }

    /// About 60% of the terminal's text size (SF Mono's line is about
    /// 1.2em tall).
    static func fontSize(cellHeight: CGFloat) -> CGFloat {
        0.6 * (cellHeight > 0 ? cellHeight / 1.2 : 13)
    }
}

/// The "Ready for response" entrance, as a function of time since the
/// overlay appeared: the dark overlay fades in, then the words fade in as
/// they type out quickly.
enum ReadyAnimation {
    static let text = "Ready for response"
    static let overlayFade: Double = 0.35
    static let promptFade: Double = 0.2
    static let perCharacter: Double = 0.032

    static var typingStart: Double { overlayFade }
    static var typingEnd: Double { typingEnd(text) }
    static func typingEnd(_ text: String) -> Double { typingStart + perCharacter * Double(text.count) }

    /// The finished line, shown once the entrance is over.
    static var settledFrame: Frame { settledFrame(text) }
    static func settledFrame(_ text: String) -> Frame { frame(at: typingEnd(text) + 1, reduceMotion: false, text: text) }

    struct Frame: Equatable {
        /// Opacity of the dark overlay, 0...1.
        var overlay: Double
        /// Opacity of the words, 0...1.
        var prompt: Double
        /// Characters of `text` typed so far.
        var typed: Int
        /// True while characters are still appearing.
        var typing: Bool
    }

    static func frame(at t: Double, reduceMotion: Bool, text: String = text) -> Frame {
        guard !reduceMotion else { return Frame(overlay: 1, prompt: 1, typed: text.count, typing: false) }
        func ramp(_ x: Double) -> Double { min(1, max(0, x)) }
        let overlay = ramp(t / overlayFade)
        let prompt = ramp((t - overlayFade) / promptFade)
        let typed = t < typingStart ? 0 : min(text.count, Int(((t - typingStart) / perCharacter).rounded(.down)) + 1)
        return Frame(overlay: overlay, prompt: prompt, typed: typed, typing: typed > 0 && typed < text.count)
    }
}

/// The dimmed pane with one typed-out line: "Ready for response" and its
/// kin, and a sleeping pane's "Idle" (SleepVeil).
struct ReadyLine: View {
    let text: String
    let fontSize: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    /// Once the words are typed out the per-frame timeline stops.
    @State private var settled = false

    var body: some View {
        let line = text.lowercased()
        TimelineView(.animation(paused: settled)) { timeline in
            let frame = settled ? ReadyAnimation.settledFrame(line)
                : ReadyAnimation.frame(at: timeline.date.timeIntervalSince(start), reduceMotion: reduceMotion, text: line)
            ZStack {
                // Dimmed, softly blurred pane.
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.6)
                    Color.black.opacity(0.45)
                }
                .opacity(frame.overlay)

                // The finished line reserves its space, so typing never shifts it.
                ZStack(alignment: .leading) {
                    Text(line).opacity(0)
                    Text(String(line.prefix(frame.typed)))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .opacity(frame.prompt)
                }
                .font(.system(size: fontSize, weight: .regular, design: .monospaced))
                .lineLimit(1)
                .fixedSize()
            }
        }
        .task {
            if !reduceMotion {
                try? await Task.sleep(for: .seconds(ReadyAnimation.typingEnd(line)))
            }
            settled = true
        }
    }
}
#endif
