#if os(macOS)
import AppKit
import Foundation

/// Hooks that fired while Lostty was down (quit, crashed, between
/// processes) still reached tmux: `+claude-state` keeps each pane's last
/// state in its `@lostty_hook` pane option. At launch this puts the newer
/// ones into `ClaudeRuntime`, once per pane, as its sessions come back.
/// "Newer" means after the last Lostty was last alive (its heartbeat
/// file) and after the restart it came from.
@MainActor
final class OrcaHookSeed {
    static let shared = OrcaHookSeed()

    /// What a hook leaves in `@lostty_hook`:
    /// `{"state":"idle","wait":"permission","from":"claude","at":1793613895}`.
    struct Record: Equatable, Decodable {
        var state: String
        var wait: String?
        var at: TimeInterval

        var claudeState: ClaudeState? { ClaudeState(rawValue: state) }
        var paneWait: PaneWait? { wait.flatMap(PaneWait.init(rawValue:)) }
        var date: Date { Date(timeIntervalSince1970: at) }
    }

    static let listFormat = "#{@lostty_surface}\t#{@lostty_hook}"
    /// Sessions come back within this of launch; later changes are live.
    static let window: TimeInterval = 120
    static let heartbeat: TimeInterval = 60

    private var seeded: Set<UUID> = []
    private var cutoff = Date.distantFuture
    private var launched = Date()
    private var watcher: NSObjectProtocol?
    private var beat: Timer?

    static var aliveURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lostty/editions/orca/alive")
    }

    /// Once, at launch, after a restart's carry is restored.
    func start(runtime: ClaudeRuntime = .shared) {
        guard watcher == nil else { return }
        launched = Date()
        cutoff = Self.cutoff(lastAlive: Self.modified(Self.aliveURL), restoredAt: runtime.restoredAt)
        Self.touch(Self.aliveURL)
        beat = Timer.scheduledTimer(withTimeInterval: Self.heartbeat, repeats: true) { _ in Self.touch(Self.aliveURL) }
        watcher = NotificationCenter.default.addObserver(forName: .losttySessionsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.read(runtime) }
        }
        read(runtime)
    }

    /// The last Lostty quit (or stopped beating) cleanly: no tmux record is
    /// older than what it saw.
    func stop() {
        Self.touch(Self.aliveURL)
    }

    private func read(_ runtime: ClaudeRuntime) {
        guard Date().timeIntervalSince(launched) < Self.window else { return }
        Task.detached(priority: .utility) {
            guard let listing = TmuxClient().run(["list-panes", "-a", "-F", Self.listFormat]) else { return }
            let records = Self.parse(listing)
            await MainActor.run { self.apply(records, to: runtime) }
        }
    }

    private func apply(_ records: [UUID: Record], to runtime: ClaudeRuntime) {
        let delegate = NSApp.delegate as? AppDelegate
        // Another Lostty's panes, or ones not reopened yet, wait their turn.
        for (id, record) in records where !seeded.contains(id) && delegate?.findSurface(forUUID: id) != nil {
            seeded.insert(id)
            guard record.date > cutoff, let state = record.claudeState else { continue }
            runtime.seed(id, state: state, wait: record.paneWait, at: record.date)
        }
    }

    /// Records newer than this were never seen: the later of the last
    /// heartbeat and the restart's hand-on. With neither (a first launch),
    /// none are.
    nonisolated static func cutoff(lastAlive: Date?, restoredAt: Date?) -> Date {
        switch (lastAlive, restoredAt) {
        case let (alive?, restored?): max(alive, restored)
        case let (alive?, nil): alive
        case let (nil, restored?): restored
        case (nil, nil): .distantFuture
        }
    }

    /// `list-panes -F listFormat` output → each pane's newest record.
    nonisolated static func parse(_ listing: String) -> [UUID: Record] {
        var result: [UUID: Record] = [:]
        for line in listing.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard f.count == 2, let id = UUID(uuidString: String(f[0])),
                  let record = try? JSONDecoder().decode(Record.self, from: Data(f[1].utf8)) else { continue }
            if let old = result[id], old.at >= record.at { continue }
            result[id] = record
        }
        return result
    }

    nonisolated private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    nonisolated private static func touch(_ url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = fm.createFile(atPath: url.path, contents: nil)
    }
}
#endif
