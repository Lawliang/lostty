import Foundation
import Testing
@testable import LosttyRemote

struct SavedPromptsTests {
    @Test func aNewPhoneStartsWithTheStarters() {
        #expect(SavedPrompts.load(nil).prompts == ["continue", "run the tests", "/compact"])
        #expect(SavedPrompts.load(Data("not json".utf8)).prompts == SavedPrompts.starters)
    }

    @Test func promptsSurviveASaveAndLoad() {
        var saved = SavedPrompts()
        saved.add("ship it")
        #expect(SavedPrompts.load(saved.data()) == saved)
        // An emptied list stays empty.
        let empty = SavedPrompts([])
        #expect(SavedPrompts.load(empty.data()).prompts.isEmpty)
    }

    @Test func aPromptIsOneTrimmedLineKeptOnce() {
        var saved = SavedPrompts([])
        let added = saved.add("  fix the\nlint  ")
        #expect(added)
        #expect(saved.prompts == ["fix the lint"])
        let again = saved.add("fix the lint")
        let blank = saved.add(" \n ")
        #expect(!again && !blank)
        #expect(saved.prompts == ["fix the lint"])
    }

    @Test func theListHasALimit() {
        var saved = SavedPrompts([])
        for i in 0..<SavedPrompts.limit { saved.add("p\(i)") }
        let more = saved.add("one more")
        #expect(!more)
        #expect(saved.prompts.count == SavedPrompts.limit)
    }

    @Test func removeAndReorderAsAListEditsThem() {
        var saved = SavedPrompts(["a", "b", "c", "d"])
        saved.move(fromOffsets: [0], toOffset: 3)
        #expect(saved.prompts == ["b", "c", "a", "d"])
        saved.move(fromOffsets: [3], toOffset: 0)
        #expect(saved.prompts == ["d", "b", "c", "a"])
        saved.remove(atOffsets: [1, 2])
        #expect(saved.prompts == ["d", "a"])
    }
}
