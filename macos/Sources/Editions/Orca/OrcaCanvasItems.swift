#if os(macOS)
import Foundation

/// A card the Orca edition adds to the canvas. Core never sees it: it lives
/// in the edition's `canvas.json`.
struct OrcaCanvasItem: Codable, Equatable, Identifiable {
    enum Kind: Codable, Equatable {
        /// What changed in `folder`'s repo, with the owner's notes not yet
        /// delivered.
        case diff(folder: String, notes: [OrcaReviewNote])
        /// An agent's HTML pages: the one shown (`file`), every tab in
        /// order (`tabs`; nil for a card saved before tabs), and the pane
        /// whose `lostty +visual` pages it holds.
        case visual(file: String, tabs: [String]? = nil, pane: String? = nil)
    }

    var id = UUID()
    var frame: CGRect
    var kind: Kind
}

/// The edition's cards as saved, back to front. Each open card says what
/// it is now (`track`); the file follows a moment after a change.
@MainActor
final class OrcaCanvasItems {
    static let shared = OrcaCanvasItems(file: OrcaHarness.dataFolder.appendingPathComponent("canvas.json"))

    let file: URL
    private var open: [UUID: () -> OrcaCanvasItem?] = [:]
    private var order: [UUID] = []
    private var saveWork: DispatchWorkItem?

    init(file: URL) {
        self.file = file
    }

    /// The cards saved last.
    func saved() -> [OrcaCanvasItem] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([OrcaCanvasItem].self, from: $0) } ?? []
    }

    /// Card `id` is open; `item` reads it as it is now.
    func track(_ id: UUID, _ item: @escaping () -> OrcaCanvasItem?) {
        if open[id] == nil { order.append(id) }
        open[id] = item
        saveSoon()
    }

    func untrack(_ id: UUID) {
        open[id] = nil
        order.removeAll { $0 == id }
        saveSoon()
    }

    func saveSoon() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func save() {
        saveWork?.cancel()
        saveWork = nil
        write(order.compactMap { open[$0]?() })
    }

    func write(_ items: [OrcaCanvasItem]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(items) { try? data.write(to: file, options: .atomic) }
    }
}
#endif
