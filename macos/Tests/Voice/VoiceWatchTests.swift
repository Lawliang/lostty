#if os(macOS)
import Foundation
import Testing
@testable import Lostty

struct VoiceWatchTests {
    @Test func noNewWordsCountsDownThenSends() {
        let start = Date()
        var watch = VoiceWatch()
        #expect(watch.update(VoiceFrame(words: ""), now: start) == .wait)
        #expect(watch.update(VoiceFrame(words: "Just"), now: start + 1) == .wait)
        #expect(watch.update(VoiceFrame(words: "Just testing"), now: start + 1.5) == .wait)
        #expect(watch.update(VoiceFrame(words: "Just testing"), now: start + 2) == .wait)
        #expect(watch.sendsAt == nil)
        #expect(watch.update(VoiceFrame(words: "Just testing"), now: start + 2.5) == .wait)
        #expect(watch.sendsAt == start + 5.5)
        #expect(watch.update(VoiceFrame(words: "Just testing"), now: start + 4) == .wait)
        #expect(watch.update(VoiceFrame(words: "Just testing"), now: start + 5) == .wait)
        #expect(watch.update(VoiceFrame(words: "Just testing"), now: start + 5.5) == .send)
    }

    @Test func newWordsCallTheCountdownOff() {
        let start = Date()
        var watch = VoiceWatch()
        _ = watch.update(VoiceFrame(words: "fix it"), now: start)
        _ = watch.update(VoiceFrame(words: "fix it"), now: start + 1)
        #expect(watch.sendsAt != nil)
        _ = watch.update(VoiceFrame(words: "fix it and also"), now: start + 2)
        #expect(watch.sendsAt == nil)
    }

    @Test func maybeSpeechNearTheEndPutsTheSendOff() {
        let start = Date()
        var watch = VoiceWatch()
        _ = watch.update(VoiceFrame(words: "fix it", level: 2), now: start)
        _ = watch.update(VoiceFrame(words: "fix it", level: 2), now: start + 1)
        #expect(watch.sendsAt == start + 4)
        // You start again just before it sends: the bar empties before any word lands.
        #expect(watch.update(VoiceFrame(words: "fix it", level: 5), now: start + 3.9) == .wait)
        #expect(watch.sendsAt == nil)
        #expect(watch.progress(now: start + 3.9) == 0)
        #expect(watch.update(VoiceFrame(words: "fix it", level: 2), now: start + 4.5) == .wait)
        // Its words arrive in time, and nothing sends.
        _ = watch.update(VoiceFrame(words: "fix it and also", level: 3), now: start + 5)
        #expect(watch.sendsAt == nil)
    }

    @Test func roomNoiseDoesntPutTheSendOff() {
        let start = Date()
        var watch = VoiceWatch()
        _ = watch.update(VoiceFrame(words: "fix it", level: 3), now: start)
        _ = watch.update(VoiceFrame(words: "fix it", level: 2), now: start + 1)
        #expect(watch.update(VoiceFrame(words: "fix it", level: 3), now: start + 3) == .wait)
        #expect(watch.update(VoiceFrame(words: "fix it", level: 2), now: start + 4) == .send)
    }

    @Test func aNoiseWithNoWordsStillSendsAfterListening() {
        let start = Date()
        var watch = VoiceWatch()
        _ = watch.update(VoiceFrame(words: "fix it", level: 1), now: start)
        _ = watch.update(VoiceFrame(words: "fix it", level: 1), now: start + 1)
        _ = watch.update(VoiceFrame(words: "fix it", level: 6), now: start + 3.5)
        // The pause starts over: a second of quiet, then the countdown.
        #expect(watch.update(VoiceFrame(words: "fix it", level: 1), now: start + 4.5) == .wait)
        #expect(watch.sendsAt == start + 7.5)
        #expect(watch.update(VoiceFrame(words: "fix it", level: 1), now: start + 7) == .wait)
        #expect(watch.update(VoiceFrame(words: "fix it", level: 1), now: start + 7.5) == .send)
    }

    @Test func silenceFromTheStartNeverSends() {
        let start = Date()
        var watch = VoiceWatch()
        for second in 0..<20 {
            #expect(watch.update(VoiceFrame(words: ""), now: start + Double(second)) == .wait)
        }
        #expect(watch.sendsAt == nil)
    }

    @Test func typingHoldsTheSend() {
        let start = Date()
        var watch = VoiceWatch()
        _ = watch.update(VoiceFrame(words: "fix it"), now: start)
        _ = watch.update(VoiceFrame(words: "fix it"), now: start + 1)
        #expect(watch.sendsAt != nil)
        watch.typed(now: start + 2)
        #expect(watch.sendsAt == nil)
        #expect(watch.update(VoiceFrame(words: "fix it"), now: start + 2.5) == .wait)
    }

    @Test func newWordsComeInOneByOneAndFixesStayInPlace() {
        let start = Date()
        var words = VoiceWords()
        words.heard("fix the head", now: start)
        let gaps = words.words.map { $0.shows.timeIntervalSince(start) }
        #expect(zip(gaps, [0, 0.07, 0.14]).allSatisfy { abs($0 - $1) < 0.001 })
        words.heard("fix the header so", now: start + 0.3)
        #expect(words.text == "fix the header so")
        #expect(words.words[2].fixed == start + 0.3)
        #expect(words.words[3].shows == start + 0.3)
        #expect(words.words.map(\.id) == [0, 1, 2, 3])
        words.heard("fix the", now: start + 0.6)
        #expect(words.text == "fix the")
    }

    @Test func theSendBarFillsOverTheCountdownAndEmptiesOnWords() {
        let start = Date()
        var watch = VoiceWatch()
        _ = watch.update(VoiceFrame(words: "fix it"), now: start)
        #expect(watch.progress(now: start + 0.5) == 0)
        _ = watch.update(VoiceFrame(words: "fix it"), now: start + 1)
        #expect(watch.progress(now: start + 2.5) == 0.5)
        #expect(watch.progress(now: start + 9) == 1)
        _ = watch.update(VoiceFrame(words: "fix it now"), now: start + 2.6)
        #expect(watch.progress(now: start + 2.7) == 0)
    }

    @Test func levelsRunFromQuietToLoud() {
        #expect(VoiceLevel.of(0) == 1)
        #expect(VoiceLevel.of(0.001) == 1)
        #expect(VoiceLevel.of(0.5) == 8)
        #expect((2...7).contains(VoiceLevel.of(0.02)))
    }
}
#endif
