import Foundation
import LosttyRemote

/// Orca: each agent's own plan limits, for the bottom bar's usage ring.
/// Claude's come with its status line (ClaudeUsageRuntime). Codex's hook
/// sends Codex's at each turn's end (LOSTTY_AGENT_USAGE, `+claude-state`).
/// Gemini's `agy usage` takes seconds online, too slow for a hook: Lostty
/// asks it here, at most every two minutes while a Gemini tab's bar shows.
/// A new agent adds a key and one of these two ways in.
@MainActor
final class OrcaAgentUsage: ObservableObject {
    struct Reading: Equatable, Codable {
        var fiveHour: ClaudeUsageReport.Limit?
        var sevenDay: ClaudeUsageReport.Limit?
    }

    static let shared = OrcaAgentUsage()
    static let userVarName = "LOSTTY_AGENT_USAGE"
    private static let defaultsKey = "LosttyAgentUsage"

    /// By `key(_:model:)`.
    @Published private(set) var readings: [String: Reading]
    private var asked: Date?
    private var asking = false
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // The last run's, so the ring has numbers before the agent reports.
        readings = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: Reading].self, from: $0) } ?? [:]
    }

    /// The limits `agent` running `model` works under; nil for Claude,
    /// whose come from its status line.
    func reading(for agent: TerminalAgent, model: String?) -> Reading? {
        agent == .claude ? nil : readings[Self.key(agent, model: model)]
    }

    /// Gemini bills its own models and Claude and GPT's apart.
    nonisolated static func key(_ agent: TerminalAgent, model: String?) -> String {
        guard agent == .agy else { return "\(agent)" }
        return isOtherGroup(model ?? "") ? "agy.other" : "agy.gemini"
    }

    nonisolated private static func isOtherGroup(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.contains("claude") || name.contains("gpt")
    }

    // MARK: Pushed by an agent's hook

    func userVarChanged(name: String, value: String) {
        guard name == Self.userVarName, let (agent, reading) = Self.decode(value) else { return }
        store([agent: reading])
    }

    /// `{"v":1,"agent":"codex","five":{"pct":…,"reset":…},"week":{…}}`.
    nonisolated static func decode(_ value: String) -> (String, Reading)? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? [String: Any],
              (object["v"] as? Int) == 1, let agent = object["agent"] as? String,
              agent.range(of: "^[a-z0-9.]{1,32}$", options: .regularExpression) != nil else { return nil }
        func limit(_ value: Any?) -> ClaudeUsageReport.Limit? {
            guard let window = value as? [String: Any], let pct = (window["pct"] as? NSNumber)?.doubleValue,
                  pct.isFinite else { return nil }
            let reset = (window["reset"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return .init(percent: min(100, max(0, pct)), resetsAt: reset)
        }
        let reading = Reading(fiveHour: limit(object["five"]), sevenDay: limit(object["week"]))
        guard reading.fiveHour != nil || reading.sevenDay != nil else { return nil }
        return (agent, reading)
    }

    // MARK: Asked of Gemini

    private static let askEvery: TimeInterval = 120

    /// While a Gemini tab's bar shows (its `.task`): asks `agy usage` now
    /// if the last answer is old, then every two minutes. Bars share one
    /// ask, however many there are.
    func watchGemini() async {
        while !Task.isCancelled {
            if !asking, asked.map({ Date().timeIntervalSince($0) >= Self.askEvery }) ?? true {
                asking = true
                asked = Date()
                let read = await Task.detached { Self.askGemini() }.value
                asking = false
                store(read)
            }
            try? await Task.sleep(for: .seconds(Self.askEvery))
        }
    }

    private func store(_ read: [String: Reading]) {
        let next = readings.merging(read) { $1 }
        guard next != readings else { return }
        readings = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    /// `agy usage --json`, cut off after 10 s.
    nonisolated static func askGemini() -> [String: Reading] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["agy", "usage", "--json"]
        var environment = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:\(home)/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [:] }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: deadline)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return process.terminationStatus == 0 ? parseGemini(data) : [:]
    }

    /// `command.data.groups[]`, each with `buckets[]` of a `window` ("5h"
    /// or "weekly"), a `remaining_fraction` and a `reset_time`.
    nonisolated static func parseGemini(_ data: Data) -> [String: Reading] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = object["command"] as? [String: Any],
              let body = command["data"] as? [String: Any],
              let groups = body["groups"] as? [[String: Any]] else { return [:] }
        var result: [String: Reading] = [:]
        for group in groups {
            let key = isOtherGroup(group["name"] as? String ?? "") ? "agy.other" : "agy.gemini"
            guard result[key] == nil else { continue }
            var reading = Reading()
            for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                guard let left = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue, left.isFinite else { continue }
                let limit = ClaudeUsageReport.Limit(
                    percent: min(100, max(0, (1 - left) * 100)),
                    resetsAt: (bucket["reset_time"] as? String).flatMap(date)
                )
                switch bucket["window"] as? String {
                case "5h": reading.fiveHour = limit
                case "weekly": reading.sevenDay = limit
                default: break
                }
            }
            if reading != Reading() { result[key] = reading }
        }
        return result
    }

    nonisolated private static func date(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}
