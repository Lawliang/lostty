#if os(macOS)
import Foundation

/// Short `Lostty: …` lines waiting for a pane's Claude to be free, oldest
/// first, kept in the edition's data so a restart doesn't lose them. Lostty
/// types a pane's lines together when its Claude is idle and its input box
/// is empty (`CanvasController.deliverNews`), and they go once a turn starts.
@MainActor
final class OrcaNews {
    static let shared = OrcaNews(file: OrcaHarness.dataFolder.appendingPathComponent("news.json"))

    /// The most a pane keeps: past it, the oldest go.
    static let limit = 20

    let file: URL
    private(set) var lines: [UUID: [String]]

    init(file: URL) {
        self.file = file
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) } ?? [:]
        lines = saved.reduce(into: [:]) { lines, entry in
            if let pane = UUID(uuidString: entry.key), !entry.value.isEmpty { lines[pane] = entry.value }
        }
    }

    /// Queues `line` for `pane`, unless it's queued there already.
    func tell(_ pane: UUID, _ line: String) {
        var queued = lines[pane] ?? []
        guard !queued.contains(line) else { return }
        queued.append(line)
        lines[pane] = Array(queued.suffix(Self.limit))
        save()
    }

    /// `typed`, the lines at the front of `pane`'s queue, reached its Claude.
    func delivered(_ typed: [String], to pane: UUID) {
        guard let queued = lines[pane], queued.starts(with: typed) else { return }
        lines[pane] = queued.count == typed.count ? nil : Array(queued.dropFirst(typed.count))
        save()
    }

    /// Lines for panes not in `live` go: their terminals closed.
    func sweep(keeping live: Set<UUID>) {
        let kept = lines.filter { live.contains($0.key) }
        guard kept.count != lines.count else { return }
        lines = kept
        save()
    }

    private func save() {
        let saved = Dictionary(uniqueKeysWithValues: lines.map { ($0.key.uuidString, $0.value) })
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(saved) { try? data.write(to: file, options: .atomic) }
    }
}
#endif
