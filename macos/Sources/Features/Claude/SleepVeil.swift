#if os(macOS)
import SwiftUI

/// Over a sleeping pane (`PaneSleep`): the same dimmed pane and typed
/// line as "Ready for response", saying "Idle". Clicks pass through to the
/// pane, and a click there wakes it.
struct SleepVeil: View {
    static let text = "Idle"

    let surfaceID: UUID
    /// The pane's cell size in points, to match the terminal's text size.
    let cellSize: CGSize
    @ObservedObject private var sleep = PaneSleep.shared
    @ObservedObject private var skins = SkinsRuntime.shared.manager

    var body: some View {
        if sleep.isVeiled(surfaceID) {
            ReadyLine(
                text: Self.text,
                fontSize: ClaudeReadyOverlay.fontSize(cellHeight: cellSize.height),
                accent: ClaudeReadyOverlay.accent(for: skins.effectiveSkin(surfaceID)))
                .allowsHitTesting(false)
        }
    }
}
#endif
