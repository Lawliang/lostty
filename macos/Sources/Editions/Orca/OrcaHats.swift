#if os(macOS)
import Foundation

/// Orca: a peasant card's hat. Each new peasant draws one from a bag of
/// all three, shuffled, so every hat is used before any repeats. A pane
/// keeps its hat (`hats.json`).
enum OrcaHat: String, Codable, CaseIterable {
    case straw, cap, flat
}

@MainActor
final class OrcaHats {
    static let shared = OrcaHats(url: OrcaData.folder.appendingPathComponent("hats.json"))

    private struct Saved: Codable {
        var hats: [String: OrcaHat] = [:]
        var bag: [OrcaHat] = []
    }

    private let url: URL
    private var saved: Saved
    private let shuffle: ([OrcaHat]) -> [OrcaHat]

    init(url: URL, shuffle: @escaping ([OrcaHat]) -> [OrcaHat] = { $0.shuffled() }) {
        self.url = url
        self.shuffle = shuffle
        saved = (try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: url))) ?? Saved()
    }

    /// Pane `pane`'s hat, drawn from the bag the first time it's asked.
    func hat(for pane: String) -> OrcaHat {
        if let hat = saved.hats[pane] { return hat }
        if saved.bag.isEmpty { saved.bag = shuffle(OrcaHat.allCases) }
        let hat = saved.bag.removeFirst()
        saved.hats[pane] = hat
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: url, options: .atomic)
        return hat
    }
}
#endif
