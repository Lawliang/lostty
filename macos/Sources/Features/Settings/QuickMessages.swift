#if os(macOS)
import AppKit
import Foundation

/// Reads and rewrites the F1–F9 quick messages in a Ghostty config file
/// (`keybind = f1=text:yes, continue\r`), leaving every other line as it
/// was. A key's message is typed into the focused terminal, then Return.
enum QuickMessagesConfig {
    static let keys = (1...9).map { "f\($0)" }
    static let header = "# Quick messages, F1 to F9 (Lostty Settings)"

    /// Each key's message, or none when the key sends no text.
    static func read(_ text: String) -> [String: String] {
        var messages: [String: String] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let bind = binding(line), keys.contains(bind.key) else { continue }
            messages[bind.key] = bind.message
        }
        return messages
    }

    /// Each key's first line is replaced in place and its other lines
    /// dropped; a new one goes under `header`, and an empty message
    /// removes the key's line.
    static func write(_ messages: [String: String], into text: String) -> String {
        let lines0 = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var lines = lines0.last == "" ? Array(lines0.dropLast()) : lines0
        func line(_ key: String) -> String? {
            messages[key].flatMap { $0.isEmpty ? nil : "keybind = \(key)=text:\(escape($0))\\r" }
        }
        var placed: Set<String> = []
        lines = lines.compactMap { text in
            guard let key = binding(Substring(text))?.key, keys.contains(key) else { return text }
            guard placed.insert(key).inserted else { return nil }
            return line(key)
        }
        let missing = keys.filter { !placed.contains($0) }.compactMap(line)
        if !missing.isEmpty {
            if let at = lines.firstIndex(of: header) {
                lines.insert(contentsOf: missing, at: at + 1)
            } else {
                if let last = lines.last, !last.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("") }
                lines.append(header)
                lines += missing
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A `keybind = <key>=<action>` line's key, and its message when the
    /// action types text. Nil for other lines.
    private static func binding(_ line: Substring) -> (key: String, message: String?)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "="),
              trimmed[..<eq].trimmingCharacters(in: .whitespaces) == "keybind" else { return nil }
        let bind = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        guard let split = bind.firstIndex(of: "=") else { return nil }
        let key = bind[..<split].lowercased()
        let action = bind[bind.index(after: split)...]
        guard action.hasPrefix("text:") else { return (key, nil) }
        var message = unescape(String(action.dropFirst("text:".count)))
        if message.hasSuffix("\r") { message.removeLast() }
        return (key, message)
    }

    /// Zig string-literal escapes, as Ghostty's `text:` reads them.
    static func escape(_ message: String) -> String {
        message.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
    }

    static func unescape(_ text: String) -> String {
        var out = ""
        var chars = text.makeIterator()
        while let char = chars.next() {
            guard char == "\\", let next = chars.next() else { out.append(char); continue }
            switch next {
            case "n": out.append("\n")
            case "r": out.append("\r")
            case "t": out.append("\t")
            default: out.append(next)
            }
        }
        return out
    }
}

/// Lostty Settings → Quick messages: writes the F1–F9 lines into the
/// config file (the one ⌘, opens) and reloads it.
@MainActor
final class QuickMessagesPreferences: ObservableObject {
    static let shared = QuickMessagesPreferences()

    @Published private(set) var messages: [String: String] = [:]
    @Published private(set) var error: String?

    private let configURL: () -> URL?
    private let reloadConfig: @MainActor () -> Void
    private var pendingWrite: DispatchWorkItem?

    /// Typing lands as one write and one reload.
    private static let debounce: TimeInterval = 0.6

    init(
        configURL: @escaping () -> URL? = TerminalFontPreferences.configFileURL,
        reloadConfig: @escaping @MainActor () -> Void = { (NSApp.delegate as? AppDelegate)?.ghostty.reloadConfig() }
    ) {
        self.configURL = configURL
        self.reloadConfig = reloadConfig
    }

    /// Re-reads the config file, which may have been edited by hand.
    func refresh() {
        guard pendingWrite == nil, let url = configURL() else { return }
        messages = QuickMessagesConfig.read((try? String(contentsOf: url, encoding: .utf8)) ?? "")
    }

    func set(_ key: String, _ message: String) {
        guard messages[key, default: ""] != message else { return }
        messages[key] = message.isEmpty ? nil : message
        pendingWrite?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.write() }
        }
        pendingWrite = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounce, execute: work)
    }

    private func write() {
        pendingWrite = nil
        guard let url = configURL() else { return }
        do {
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let updated = QuickMessagesConfig.write(messages, into: text)
            guard updated != text else { return }
            // Not atomic: an atomic write would replace a symlinked config.
            try updated.write(to: url, atomically: false, encoding: .utf8)
            error = nil
            reloadConfig()
        } catch {
            self.error = "Couldn't save \(url.path): \(error.localizedDescription)"
        }
    }
}
#endif
