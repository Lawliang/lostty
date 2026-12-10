#if os(macOS)
import Foundation

/// What a dictation has so far: the words heard, and the sound level
/// (1, quiet, to 8, loud).
struct VoiceFrame: Equatable {
    var words: String
    var level: Int?

    static let bars: [Character] = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]
}

/// When a dictation sends itself: once words have come in and none has for
/// `quiet` seconds, an unseen `countdown` starts, and when it runs out the
/// message goes. New words call it off. A sound level `maybeSpeech` over
/// the quietest so far (the room's) may be you talking again before the
/// words land, so the send waits `listen` seconds past it.
struct VoiceWatch: Equatable {
    /// The pause after your last word before the countdown starts.
    static let quiet: TimeInterval = 1
    static let countdown: TimeInterval = 3
    /// How far over the room's level counts as maybe speech.
    static let maybeSpeech = 2
    /// How long the send waits after maybe speech, for its words.
    static let listen: TimeInterval = 2

    enum Step: Equatable { case wait, send }

    var words = ""
    var heard: Date?
    var sendsAt: Date?
    /// When the countdown started.
    var countdownFrom: Date?
    /// The quietest level so far: the room.
    var room: Int?

    /// Typing in the pane: the send waits for you.
    mutating func typed(now: Date) {
        heard = now
        sendsAt = nil
        countdownFrom = nil
    }

    /// How far the countdown to the send has gone, 0 to 1: the send bar.
    func progress(now: Date) -> Double {
        guard let sendsAt, let countdownFrom, sendsAt > countdownFrom else { return 0 }
        return min(1, max(0, now.timeIntervalSince(countdownFrom) / sendsAt.timeIntervalSince(countdownFrom)))
    }

    mutating func update(_ frame: VoiceFrame, now: Date) -> Step {
        var loud = false
        if let level = frame.level {
            let room = min(self.room ?? level, level)
            self.room = room
            loud = level >= room + Self.maybeSpeech
        }
        if frame.words != words {
            words = frame.words
            typed(now: now)
            return .wait
        }
        if let sendsAt {
            let waits = loud ? max(sendsAt, now.addingTimeInterval(Self.listen)) : sendsAt
            self.sendsAt = waits
            return now >= waits ? .send : .wait
        }
        if let heard, now.timeIntervalSince(heard) >= Self.quiet {
            sendsAt = now.addingTimeInterval(Self.countdown)
            countdownFrom = now
        }
        return .wait
    }
}

/// The words as the captions show them. Each pass hears the whole
/// recording again: a word already shown that a pass changes is fixed in
/// place, and new words queue to come in one by one, `pace` apart, so
/// the captions read as live rather than jumping a chunk each pass.
struct VoiceWords: Equatable {
    struct Word: Equatable, Identifiable {
        let id: Int
        var text: String
        /// When it comes in.
        var shows: Date
        /// When a pass last changed it, after it showed.
        var fixed: Date?
    }

    static let pace: TimeInterval = 0.07
    private(set) var words: [Word] = []
    private var made = 0

    var text: String { words.map(\.text).joined(separator: " ") }

    mutating func heard(_ text: String, now: Date) {
        let heard = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count > heard.count { words.removeLast(words.count - heard.count) }
        for index in words.indices where words[index].text != heard[index] {
            words[index].text = heard[index]
            if words[index].shows <= now { words[index].fixed = now }
        }
        var at = words.last.map { max(now, $0.shows + Self.pace) } ?? now
        for word in heard.dropFirst(words.count) {
            words.append(Word(id: made, text: word, shows: at))
            made += 1
            at += Self.pace
        }
    }
}

/// The mic's loudness (RMS of 16 kHz samples) as a level from 1 to 8:
/// -60 dB and under is 1, -15 dB and over is 8.
enum VoiceLevel {
    static func of(_ rms: Float) -> Int {
        let db = 20 * log10(max(rms, 1e-6))
        let step = (db + 60) / 45 * 7
        return min(8, max(1, Int(step.rounded()) + 1))
    }
}
#endif
