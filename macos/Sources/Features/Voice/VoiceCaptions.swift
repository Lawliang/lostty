#if os(macOS)
import AppKit
import SwiftUI

/// What the captions show: the words, the mic's recent levels (0 to 1,
/// oldest first), how far the send bar has filled, and a note in place of
/// words (the models loading, no mic).
@MainActor
final class VoiceCaptionsModel: ObservableObject {
    static let waveBars = 9

    @Published var words = VoiceWords()
    @Published var levels = [Double](repeating: 0, count: waveBars)
    @Published var note: String?
    @Published var sent = false
    var progress: (Date) -> Double = { _ in 0 }

    func level(_ level: Double) {
        levels = Array((levels + [level]).suffix(Self.waveBars))
    }
}

/// Live captions across the bottom of a pane while it listens: up to three
/// lines of words, newest at the bottom, the top line fading only when
/// there's more above it; under them a red dot, the sound wave, and the
/// send bar, which fills while you're quiet and sends when it's full.
@MainActor
final class VoiceCaptions {
    let model = VoiceCaptionsModel()
    private let host: VoiceCaptionsHost

    init() {
        host = VoiceCaptionsHost(rootView: VoiceCaptionsView(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = [.intrinsicContentSize]
    }

    func attach(to view: NSView) {
        view.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    /// Fades out, then leaves the pane.
    func remove(after delay: TimeInterval = 0) {
        let host = host
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.3
                host.animator().alphaValue = 0
            }, completionHandler: { host.removeFromSuperview() })
        }
    }

    /// A note across the bottom of the pane for a few seconds.
    static func flash(_ note: String, on view: NSView) {
        let captions = VoiceCaptions()
        captions.model.note = note
        captions.attach(to: view)
        captions.remove(after: 4)
    }
}

/// Clicks go through the captions to the terminal under them.
private final class VoiceCaptionsHost: NSHostingView<VoiceCaptionsView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct VoiceCaptionsView: View {
    @ObservedObject var model: VoiceCaptionsModel
    @State private var tall = false

    static let size: CGFloat = 14
    static let spacing: CGFloat = 3
    static let lines: CGFloat = 3
    private static let ink = Color(red: 0xEC / 255, green: 0xEA / 255, blue: 0xF0 / 255)
    private static let dim = Color(red: 0x8C / 255, green: 0x87 / 255, blue: 0x96 / 255)
    private static let shade = Color(red: 0x14 / 255, green: 0x13 / 255, blue: 0x18 / 255)
    private static var limit: CGFloat {
        NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: size)) * lines + spacing * (lines - 1)
    }

    var body: some View {
        TimelineView(.animation) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 8) {
                words(now)
                    .font(.system(size: Self.size))
                    .lineSpacing(Self.spacing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { Color.clear.preference(key: Natural.self, value: $0.size.height) })
                    .frame(maxHeight: Self.limit, alignment: .bottom)
                    .clipped()
                    .mask(LinearGradient(
                        stops: [.init(color: tall ? .clear : .black, location: 0), .init(color: .black, location: tall ? 0.3 : 0)],
                        startPoint: .top, endPoint: .bottom))
                if model.note == nil { meta(now) }
            }
            .padding(.horizontal, 18)
            .padding(.top, 30)
            .padding(.bottom, 12)
            .background(LinearGradient(
                stops: [.init(color: Self.shade.opacity(0), location: 0), .init(color: Self.shade.opacity(0.98), location: 0.4)],
                startPoint: .top, endPoint: .bottom))
        }
        // Measured on the words' own layout, which no animation moves, so the top fade never flickers.
        .onPreferenceChange(Natural.self) { tall = $0 > Self.limit + 1 }
    }

    private func words(_ now: Date) -> Text {
        if let note = model.note { return Text(note).foregroundColor(Self.dim) }
        let shown = model.words.words.filter { $0.shows <= now }
        guard !shown.isEmpty else { return Text(" ") }
        return shown.reduce(Text("")) { line, word in
            let coming = min(1, now.timeIntervalSince(word.shows) / 0.22)
            let fixing = word.fixed.map { 0.25 + 0.75 * min(1, now.timeIntervalSince($0) / 0.35) } ?? 1
            return line + Text(word.text + " ").foregroundColor(Self.ink.opacity(min(coming, fixing)))
        }
    }

    private func meta(_ now: Date) -> some View {
        let pulse = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
        let progress = model.sent ? 1 : model.progress(now)
        return HStack(spacing: 10) {
            Circle().fill(Color.red).frame(width: 7, height: 7)
                .background(Circle().fill(Color.red.opacity(0.45 * (1 - pulse))).scaleEffect(1 + pulse * 1.7))
            HStack(spacing: 2) {
                ForEach(Array(model.levels.enumerated()), id: \.offset) { _, level in
                    Capsule().fill(Self.ink.opacity(0.8)).frame(width: 2.5, height: 3 + level * 11)
                }
            }
            .frame(height: 14)
            .animation(.linear(duration: 0.09), value: model.levels)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(LinearGradient(colors: [Self.dim, Self.ink], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geometry.size.width * progress)
                }
            }
            .frame(height: 3)
            Text("↵").font(.system(size: 12)).foregroundColor(model.sent ? Self.ink : Self.dim.opacity(0.6))
        }
    }

    private struct Natural: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}
#endif
