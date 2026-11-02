#if os(macOS)
import SwiftUI

/// Lines a race entry added and removed since the race's base, its
/// uncommitted edits and new files included: "+42 −7" on its card.
struct RaceDiff: Equatable {
    var added = 0
    var removed = 0

    /// How often a card's count is looked at again.
    static let refresh: Duration = .seconds(15)
    /// New files bigger than this aren't read to count their lines.
    static let largestNewFile = 2_000_000

    var label: String { "+\(added) −\(removed)" }

    /// `worktree` against commit `base`; nil when git can't say (the
    /// worktree's gone). Blocking, but quick: call it off the main thread.
    static func count(in worktree: String, from base: String) -> RaceDiff? {
        guard let tracked = Git.run(["diff", "--numstat", "--no-renames", base], in: worktree, timeout: 10),
              let untracked = Git.run(["ls-files", "--others", "--exclude-standard", "-z"], in: worktree) else { return nil }
        var diff = RaceDiff()
        for line in tracked.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2)
            // Binary files show "-": no lines to count.
            guard fields.count == 3, let added = Int(fields[0]), let removed = Int(fields[1]) else { continue }
            diff.added += added
            diff.removed += removed
        }
        for file in untracked.split(separator: "\0") {
            diff.added += lines(in: (worktree as NSString).appendingPathComponent(String(file)))
        }
        return diff
    }

    /// A new text file's lines, as git would count them once added; 0 for
    /// a binary or very large one.
    private static func lines(in path: String) -> Int {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.size] as? Int ?? .max) <= largestNewFile,
              let data = FileManager.default.contents(atPath: path), !data.isEmpty,
              !data.prefix(8000).contains(0) else { return 0 }
        let newlines = data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
        return data.last == 0x0A ? newlines : newlines + 1
    }
}

/// A race entry's "+42 −7" in its card's title bar, looked at again every
/// `RaceDiff.refresh` while the card is open.
struct RaceDiffChip: View {
    @ObservedObject var card: CardController
    @ObservedObject private var races = RaceStore.shared
    @State private var diff: RaceDiff?

    var body: some View {
        if let found = races.runner(in: card.surfaceTree.map(\.id)) {
            let race = found.race, runner = found.runner
            Group {
                if let diff {
                    HStack(spacing: 4) {
                        Text("+\(diff.added)").foregroundStyle(.green)
                        Text("−\(diff.removed)").foregroundStyle(.red)
                    }
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(diff.label)
                    .help(race.kept == nil
                          ? "\(runner.branch) against the race's start, unsaved work included. Right-click the title bar to keep this one."
                          : "\(runner.branch) against the race's start, unsaved work included.")
                }
            }
            .task(id: runner.worktree) {
                while !Task.isCancelled {
                    let worktree = runner.worktree, base = race.base
                    diff = await Task.detached(priority: .utility) { RaceDiff.count(in: worktree, from: base) }.value
                    try? await Task.sleep(for: RaceDiff.refresh)
                }
            }
        }
    }
}
#endif
