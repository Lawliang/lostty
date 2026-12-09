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
    /// The quietest level so far: the room.
    var room: Int?

    /// Typing in the pane: the send waits for you.
    mutating func typed(now: Date) {
        heard = now
        sendsAt = nil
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
            heard = now
            sendsAt = nil
            return .wait
        }
        if let sendsAt {
            let waits = loud ? max(sendsAt, now.addingTimeInterval(Self.listen)) : sendsAt
            self.sendsAt = waits
            return now >= waits ? .send : .wait
        }
        if let heard, now.timeIntervalSince(heard) >= Self.quiet {
            sendsAt = now.addingTimeInterval(Self.countdown)
        }
        return .wait
    }
}

/// The words as the pill shows them while you talk: each pass hears the
/// whole recording again, so the words both passes agree on are settled
/// and the rest may still change.
struct VoiceText: Equatable {
    private(set) var settled = ""
    private(set) var changing = ""
    private var last: [Substring] = []

    var all: String { [settled, changing].filter { !$0.isEmpty }.joined(separator: " ") }

    mutating func heard(_ text: String) {
        let words = text.split(whereSeparator: \.isWhitespace)
        let agreed = zip(words, last).prefix { $0 == $1 }.count
        settled = words.prefix(agreed).joined(separator: " ")
        changing = words.dropFirst(agreed).joined(separator: " ")
        last = words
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
