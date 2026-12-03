import Foundation

/// Prompts kept on the phone for the terminal's key row and the quick
/// reply: tapped instead of typed on a phone keyboard. One line each, no
/// repeats, at most `limit`.
public struct SavedPrompts: Codable, Equatable, Sendable {
    public static let starters = ["continue", "run the tests", "/compact"]
    public static let limit = 12
    public static let maxLength = 200

    public private(set) var prompts: [String]

    public init(_ prompts: [String] = Self.starters) {
        self.prompts = []
        for prompt in prompts { add(prompt) }
    }

    /// A prompt as kept: one line (control characters become spaces),
    /// trimmed, at most `maxLength` characters; nil when nothing is left.
    public static func clean(_ text: String) -> String? {
        let scalars = text.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }
        let line = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(maxLength))
    }

    /// False when it's empty, already kept, or the list is full.
    @discardableResult
    public mutating func add(_ text: String) -> Bool {
        guard let prompt = Self.clean(text), !prompts.contains(prompt), prompts.count < Self.limit else { return false }
        prompts.append(prompt)
        return true
    }

    public mutating func remove(atOffsets offsets: IndexSet) {
        for i in offsets.sorted(by: >) where prompts.indices.contains(i) { prompts.remove(at: i) }
    }

    public mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let moving = offsets.sorted().filter { prompts.indices.contains($0) }.map { prompts[$0] }
        let before = offsets.filter { $0 < destination }.count
        remove(atOffsets: offsets)
        prompts.insert(contentsOf: moving, at: min(max(0, destination - before), prompts.count))
    }

    /// Kept data; the starters when there is none, or it doesn't read.
    public static func load(_ data: Data?) -> SavedPrompts {
        guard let data, let list = try? JSONDecoder().decode([String].self, from: data) else { return SavedPrompts() }
        return SavedPrompts(list)
    }

    public func data() -> Data { (try? JSONEncoder().encode(prompts)) ?? Data() }
}
