#if os(macOS)
import AppKit
import AVFoundation
import os

/// Backtick dictation for every agent: in a pane running Claude, Codex or
/// Gemini, the backtick key starts Lostty listening (Parakeet, on this
/// Mac) and a pill at the bottom of the pane shows the words as they come,
/// settling as it hears more. When you stop talking (VoiceWatch) the words
/// are typed into the agent and sent. Backtick again sends at once, Escape
/// drops it, and typing in the pane holds the send. Elsewhere backtick is
/// just a backtick.
@MainActor
final class VoiceDictation {
    static let shared = VoiceDictation()
    static let key = "`"
    static let tick: TimeInterval = 0.3
    /// How long it listens to nothing before it gives up.
    static let giveUp: TimeInterval = 20
    private static let escape: UInt16 = 53
    private static let log = Logger(subsystem: "com.lawliang.lostty", category: "voice")

    /// The one dictation: the pane it types into.
    @MainActor
    private final class Take {
        let pane: UUID
        let recorder = VoiceRecorder()
        let pill = VoicePill()
        let started = Date()
        var watch = VoiceWatch()
        var text = VoiceText()
        var levels: [Int] = []
        var listening = false

        init(pane: UUID) { self.pane = pane }
    }

    private var take: Take?
    private var timer: Timer?

    func start() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { VoiceDictation.shared.keyDown(event) }
        }
    }

    private func keyDown(_ event: NSEvent) -> NSEvent? {
        guard let view = NSApp.keyWindow?.firstResponder as? Ghostty.SurfaceView else { return event }
        let isKey = event.characters == Self.key && event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        if let take, take.pane == view.id {
            if isKey {
                if !event.isARepeat { finish() }
                return nil
            }
            if event.keyCode == Self.escape {
                drop()
                return nil
            }
            take.watch.typed(now: Date())
            return event
        }
        guard isKey, PaneAgentModels.shared.agents[view.id] != nil else { return event }
        if !event.isARepeat {
            finish()
            begin(view)
        }
        return nil
    }

    private func begin(_ view: Ghostty.SurfaceView) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                guard granted else { return }
                Task { @MainActor in VoiceDictation.shared.begin(view) }
            }
            return
        default:
            VoicePill.flash("Allow Lostty the microphone in System Settings › Privacy", on: view)
            return
        }
        let take = Take(pane: view.id)
        do {
            try take.recorder.start()
        } catch {
            Self.log.error("voice: no mic: \(error.localizedDescription, privacy: .public)")
            VoicePill.flash("Lostty can't hear the microphone", on: view)
            return
        }
        self.take = take
        take.pill.attach(to: view)
        take.pill.show(nil, levels: [])
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { _ in
            MainActor.assumeIsolated { VoiceDictation.shared.listen() }
        }
    }

    /// One pass over everything heard so far.
    private func listen() {
        guard let take else { return }
        guard PaneTyping.surface(take.pane) != nil else { return drop() }
        let heard = take.recorder.heard
        take.levels = (take.levels + [heard.level]).suffix(3)
        guard !take.listening else { return }
        take.listening = true
        Task {
            let words = try? await VoiceEngine.shared.text(of: heard.samples)
            take.listening = false
            guard self.take === take else { return }
            if let words { take.text.heard(words) }
            take.pill.show(words == nil && take.text.all.isEmpty ? nil : take.text, levels: take.levels)
            let step = take.watch.update(VoiceFrame(words: take.text.all, level: heard.level), now: Date())
            if step == .send { finish() }
            if take.text.all.isEmpty && Date().timeIntervalSince(take.started) > Self.giveUp { drop() }
        }
    }

    /// Stops listening and types what it heard into the pane, then Return.
    private func finish() {
        guard let take = end() else { return }
        let samples = take.recorder.heard.samples
        take.pill.sending()
        Task {
            let words = (try? await VoiceEngine.shared.text(of: samples)) ?? take.text.all
            take.pill.remove()
            let message = words.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { return }
            PaneTyping.type(take.pane, [.text(message)])
            try? await Task.sleep(for: .seconds(TicketDelivery.enterDelay))
            PaneTyping.type(take.pane, [.enter])
        }
    }

    private func drop() {
        end()?.pill.remove()
    }

    @discardableResult
    private func end() -> Take? {
        guard let take else { return nil }
        self.take = nil
        timer?.invalidate()
        timer = nil
        take.recorder.stop()
        return take
    }
}

/// The pill at the bottom of a pane while it listens: a red dot, the last
/// few sound levels, and the words, the settled ones bright and the ones
/// that may still change dim. Long lines show their end.
@MainActor
final class VoicePill: NSView {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0x2B / 255, green: 0x28 / 255, blue: 0x31 / 255, alpha: 0.96).cgColor
        layer?.cornerRadius = 14
        translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingHead
        label.maximumNumberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func attach(to view: NSView) {
        view.addSubview(self)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
            widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
        ])
    }

    /// The words so far, or nil while the voice models load.
    func show(_ text: VoiceText?, levels: [Int]) {
        let line = NSMutableAttributedString()
        line.append(Self.run("● ", .systemRed))
        let bars = String(levels.map { VoiceFrame.bars[max(0, min(7, $0 - 1))] })
        line.append(Self.run(bars.isEmpty ? "" : bars + "  ", .secondaryLabelColor))
        guard let text else {
            line.append(Self.run("Getting voice ready…", .secondaryLabelColor))
            label.attributedStringValue = line
            return
        }
        if text.all.isEmpty { line.append(Self.run("Listening…", .secondaryLabelColor)) }
        line.append(Self.run(text.settled, .labelColor))
        if !text.settled.isEmpty && !text.changing.isEmpty { line.append(Self.run(" ", .labelColor)) }
        line.append(Self.run(text.changing, .secondaryLabelColor))
        label.attributedStringValue = line
    }

    func sending() {
        alphaValue = 0.7
    }

    func remove() {
        removeFromSuperview()
    }

    /// A note in the pill for a few seconds.
    static func flash(_ note: String, on view: NSView) {
        let pill = VoicePill()
        pill.attach(to: view)
        pill.label.attributedStringValue = run(note, .secondaryLabelColor)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { pill.remove() }
    }

    private static func run(_ text: String, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: color])
    }
}
#endif
