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
        // You start again just before it sends: the bar jumps before any word lands.
        #expect(watch.update(VoiceFrame(words: "fix it", level: 5), now: start + 3.9) == .wait)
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
        #expect(watch.update(VoiceFrame(words: "fix it", level: 1), now: start + 5) == .wait)
        #expect(watch.update(VoiceFrame(words: "fix it", level: 1), now: start + 5.5) == .send)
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

    @Test func wordsBothPassesAgreeOnSettle() {
        var text = VoiceText()
        text.heard("fix the")
        #expect(text.settled.isEmpty && text.changing == "fix the")
        text.heard("fix the header so")
        #expect(text.settled == "fix the" && text.changing == "header so")
        text.heard("fix the head is so the tabs")
        #expect(text.settled == "fix the" && text.changing == "head is so the tabs")
        #expect(text.all == "fix the head is so the tabs")
    }

    @Test func levelsRunFromQuietToLoud() {
        #expect(VoiceLevel.of(0) == 1)
        #expect(VoiceLevel.of(0.001) == 1)
        #expect(VoiceLevel.of(0.5) == 8)
        #expect((2...7).contains(VoiceLevel.of(0.02)))
    }
}
#endif
