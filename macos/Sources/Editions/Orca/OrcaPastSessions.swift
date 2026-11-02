#if os(macOS)
import AppKit

/// A Claude conversation once had in a folder, as its transcript tells it.
struct OrcaPastSession: Equatable {
    var id: String
    var firstPrompt: String
    var modified: Date
}

/// Orca's past sessions, for a zone: the Claude conversations had in its
/// folder, newest first, each named by its first prompt. Resume opens one
/// as a card in the zone.
enum OrcaPastSessions {
    /// How many the menu lists.
    static let limit = 15
    /// How much of a transcript's start is read for its first prompt.
    static let headBytes = 64 * 1024

    /// Claude Code's folder name for a project: every character but a
    /// letter or digit becomes `-`.
    static func projectFolder(_ path: String) -> String {
        String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// The conversations had in `folder`, newest first, under each of
    /// Claude's projects folders in `roots`. One without a prompt is left out.
    static func list(in folder: String, roots: [String], limit: Int = limit) -> [OrcaPastSession] {
        let name = projectFolder((folder as NSString).standardizingPath)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let files = roots.flatMap { root in
            (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: root).appendingPathComponent(name), includingPropertiesForKeys: Array(keys))) ?? []
        }
        let dated = files.compactMap { url -> (URL, Date)? in
            // Its id is typed into a shell: only Claude's own UUID names.
            guard url.pathExtension == "jsonl", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        var sessions: [OrcaPastSession] = []
        for (url, modified) in dated.prefix(limit * 2) {
            guard sessions.count < limit, let prompt = firstPrompt(head(url)) else { continue }
            sessions.append(OrcaPastSession(id: url.deletingPathExtension().lastPathComponent, firstPrompt: prompt, modified: modified))
        }
        return sessions
    }

    /// The first prompt typed in a transcript's opening `data`.
    static func firstPrompt(_ data: Data) -> String? {
        ConversationReader.parse(data, agent: .claude).entries.first { $0.speaker == .you }?.text
    }

    /// "Fix the login bug · 2 hours ago", one line, cut short.
    static func title(_ session: OrcaPastSession, now: Date = Date()) -> String {
        let line = session.firstPrompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let cut = line.count > 60 ? line.prefix(59).trimmingCharacters(in: .whitespaces) + "…" : line
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "\(cut) · \(formatter.localizedString(for: session.modified, relativeTo: now))"
    }

    /// Claude's projects folders, as TranscriptLocation knows them.
    static var roots: [String] {
        TranscriptLocation.roots(home: NSHomeDirectory(), environment: ProcessInfo.processInfo.environment)
            .filter { $0.1 == .claude }.map(\.0)
    }

    private static func head(_ url: URL) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: headBytes)) ?? Data()
    }
}

extension CanvasController {
    /// "Past Sessions" in a zone's menu: its folder's Claude conversations;
    /// one chosen resumes in a new card in the zone.
    func orcaAddPastSessions(to menu: NSMenu, zone id: UUID) {
        guard let folder = model.startFolder(ofZone: id) else { return }
        let sessions = OrcaPastSessions.list(in: folder, roots: OrcaPastSessions.roots)
        let submenu = NSMenu()
        for session in sessions {
            submenu.addItem(OrcaMenuAction.item(OrcaPastSessions.title(session)) { [weak self] in
                self?.orcaResume(session, in: folder, zone: id)
            })
        }
        if sessions.isEmpty {
            submenu.addItem(withTitle: "No Claude sessions in this folder yet", action: nil, keyEquivalent: "").isEnabled = false
        }
        let item = NSMenuItem(title: "Past Sessions", action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(.separator())
        menu.addItem(item)
    }

    private func orcaResume(_ session: OrcaPastSession, in folder: String, zone id: UUID) {
        let members = model.members(of: id)
        let beside = cards.first { members.contains($0.id) }
        let center = model.zone(id).map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        guard let command = ResumeFlags.shared.resumeCommand(PaneConversation(agent: HookAgent.claude.rawValue, id: session.id)),
              let made = OrcaLaunch.open(command, in: folder, beside: beside,
            at: beside == nil ? center : nil, canvas: self) else { return }
        if let card = cards.first(where: { $0.surfaceTree.contains { $0.id == made } }) { zoom(to: card) }
    }
}
#endif
