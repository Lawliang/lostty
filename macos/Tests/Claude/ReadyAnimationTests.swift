#if os(macOS)
import Testing
@testable import Lostty

struct ReadyAnimationTests {
    let n = ReadyAnimation.text.count

    @Test func darkOverlayFadesInFirst() {
        let start = ReadyAnimation.frame(at: 0, reduceMotion: false)
        #expect(start.overlay == 0)
        #expect(start.prompt == 0)
        #expect(start.typed == 0)
        let faded = ReadyAnimation.frame(at: ReadyAnimation.overlayFade, reduceMotion: false)
        #expect(faded.overlay == 1)
        #expect(faded.prompt == 0)
    }

    @Test func thenTheTextFadesInAsItTypesQuickly() {
        let mid = ReadyAnimation.typingStart + ReadyAnimation.perCharacter * 5.5
        let frame = ReadyAnimation.frame(at: mid, reduceMotion: false)
        #expect(frame.typed == 6)
        #expect(frame.typing)
        #expect(frame.prompt > 0)
        // The whole line types in well under a second.
        #expect(ReadyAnimation.perCharacter * Double(n) < 0.8)
    }

    @Test func endsWithTheFullText() {
        let end = ReadyAnimation.typingStart + ReadyAnimation.perCharacter * Double(n) + ReadyAnimation.promptFade
        let frame = ReadyAnimation.frame(at: end, reduceMotion: false)
        #expect(frame == ReadyAnimation.Frame(overlay: 1, prompt: 1, typed: n, typing: false))
    }

    @Test func settledFrameIsTheFinishedLine() {
        let frame = ReadyAnimation.settledFrame
        #expect(frame == ReadyAnimation.Frame(overlay: 1, prompt: 1, typed: n, typing: false))
    }

    @Test func reduceMotionShowsEverythingAtOnce() {
        let frame = ReadyAnimation.frame(at: 0, reduceMotion: true)
        #expect(frame == ReadyAnimation.Frame(overlay: 1, prompt: 1, typed: n, typing: false))
    }

    @Test func theLineIsMuchSmallerThanTheTerminalsText() {
        #expect(ClaudeReadyOverlay.fontSize(cellHeight: 24) == 12)
    }
}
#endif
