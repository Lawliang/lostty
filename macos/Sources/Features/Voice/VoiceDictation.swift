#if os(macOS)
import AppKit
import AVFoundation
import os

/// Backtick dictation for every agent: in a pane running Claude, Codex or
/// Gemini, the backtick key starts Lostty listening (Parakeet, on this
/// Mac) and captions across the bottom of the pane show the words as they
/// come (VoiceCaptions). When you stop talking the send bar fills
/// (VoiceWatch), and when it's full the words are typed into the agent and
/// sent. Backtick again sends at once, Escape
/// drops it, and typing in the pane holds the send. Elsewhere backtick is
/// just a backtick.
@MainActor
final class VoiceDictation {
    static let shared = VoiceDictation()
    static let key = "`"
    static let tick: TimeInterval = 0.3
    /// How often the sound wave moves.
    static let waveTick: TimeInterval = 0.05
    /// How long it listens to nothing before it gives up.
    static let giveUp: TimeInterval = 20
    private static let escape: UInt16 = 53
    private static let log = Logger(subsystem: "com.lawliang.lostty", category: "voice")

    /// The one dictation: the pane it types into.
    @MainActor
    private final class Take {
        let pane: UUID
        let recorder = VoiceRecorder()
        let captions = VoiceCaptions()
        let started = Date()
        var watch = VoiceWatch()
        var listening = false

        init(pane: UUID) { self.pane = pane }
    }

    private var take: Take?
    private var timer: Timer?
    private var waveTimer: Timer?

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
            VoiceCaptions.flash("Allow Lostty the microphone in System Settings › Privacy", on: view)
            return
        }
        let take = Take(pane: view.id)
        do {
            try take.recorder.start()
        } catch {
            Self.log.error("voice: no mic: \(error.localizedDescription, privacy: .public)")
            VoiceCaptions.flash("Lostty can't hear the microphone", on: view)
            return
        }
        self.take = take
        take.captions.model.progress = { [weak take] now in take?.watch.progress(now: now) ?? 0 }
        take.captions.attach(to: view)
        timer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { _ in
            MainActor.assumeIsolated { VoiceDictation.shared.listen() }
        }
        waveTimer = Timer.scheduledTimer(withTimeInterval: Self.waveTick, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let take = VoiceDictation.shared.take else { return }
                take.captions.model.level(Double(VoiceLevel.of(take.recorder.level) - 1) / 7)
            }
        }
    }

    /// One pass over everything heard so far.
    private func listen() {
        guard let take else { return }
        guard PaneTyping.surface(take.pane) != nil else { return drop() }
        let heard = take.recorder.heard
        guard !take.listening else { return }
        take.listening = true
        Task {
            let words = try? await VoiceEngine.shared.text(of: heard.samples)
            take.listening = false
            guard self.take === take else { return }
            let model = take.captions.model
            let now = Date()
            model.note = words == nil && model.words.words.isEmpty ? "Getting voice ready…" : nil
            if let words { model.words.heard(words, now: now) }
            let step = take.watch.update(VoiceFrame(words: model.words.text, level: heard.level), now: now)
            if step == .send { finish() }
            if model.words.words.isEmpty && now.timeIntervalSince(take.started) > Self.giveUp { drop() }
        }
    }

    /// Stops listening and types what it heard into the pane, then Return.
    private func finish() {
        guard let take = end() else { return }
        let samples = take.recorder.heard.samples
        let model = take.captions.model
        Task {
            if let words = try? await VoiceEngine.shared.text(of: samples) { model.words.heard(words, now: Date()) }
            model.note = nil
            model.sent = true
            take.captions.remove(after: 0.6)
            let message = model.words.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { return }
            PaneTyping.type(take.pane, [.text(message)])
            try? await Task.sleep(for: .seconds(TicketDelivery.enterDelay))
            PaneTyping.type(take.pane, [.enter])
        }
    }

    private func drop() {
        end()?.captions.remove()
    }

    @discardableResult
    private func end() -> Take? {
        guard let take else { return nil }
        self.take = nil
        timer?.invalidate()
        timer = nil
        waveTimer?.invalidate()
        waveTimer = nil
        take.recorder.stop()
        return take
    }
}
#endif
