#if os(macOS)
import Foundation
import Testing
@testable import Lostty

struct OrcaSkillsTests {
    @Test func readsTheCLIsReport() {
        let output = "claude\tlostty-close-check\tcurrent\ncodex\tlostty-open-terminal\tnot-lostty\nclaude: installed\n"
        #expect(OrcaSkills.parse(output) == [
            OrcaSkillState(agent: .claude, name: "lostty-close-check", kind: .current),
            OrcaSkillState(agent: .codex, name: "lostty-open-terminal", kind: .notLostty),
        ])
    }

    @Test func nothingToSayWhenLosttyOwnsAndUpdatesEverything() {
        let states = [OrcaSkillState(agent: .claude, name: "lostty-close-check", kind: .current),
                      OrcaSkillState(agent: .codex, name: "lostty-close-check", kind: .missing)]
        #expect(OrcaSkills.note(states) == nil)
    }

    @Test func saysWhichEditedSkillsItLeftAloneAndWhichFoldersArentItsOwn() throws {
        let note = try #require(OrcaSkills.note([
            OrcaSkillState(agent: .claude, name: "lostty-close-check", kind: .edited),
            OrcaSkillState(agent: .codex, name: "lostty-open-terminal", kind: .notLostty),
        ]))
        #expect(note.contains("You changed ~/.claude/skills/lostty-close-check, so Lostty leaves it as is"))
        #expect(note.contains("~/.codex/skills/lostty-open-terminal isn't Lostty's, so Lostty doesn't touch it."))
    }

    /// Orca's pattern: what the skill does, "Use when" with the owner's or
    /// Lostty's literal words in quotes, and the sibling for the rest,
    /// within the Agent Skills limit of 1024 characters.
    @Test func everyBundledSkillHasAShortRoutingDescription() throws {
        let skills = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().appendingPathComponent("../../../../skills").standardized
        let names = try FileManager.default.contentsOfDirectory(atPath: skills.path).filter { $0.hasPrefix("lostty-") }
        #expect(names.count >= 2)
        for name in names {
            let text = try String(contentsOf: skills.appendingPathComponent("\(name)/SKILL.md"), encoding: .utf8)
            let description = try #require(text.split(separator: "\n").first { $0.hasPrefix("description: ") })
                .dropFirst("description: ".count)
            #expect(description.count <= 1024, "\(name)")
            #expect(description.contains("Use when") || description.contains("Use only when"), "\(name)")
            #expect(description.contains("\""), "\(name) quotes the words that call it")
            #expect(names.contains { $0 != name && description.contains($0) }, "\(name) names its sibling")
            #expect(!description.contains(": "), "\(name): a colon and space breaks the YAML plain scalar")
            #expect(!description.contains("<"), "\(name): no placeholders")
        }
    }
}
#endif
