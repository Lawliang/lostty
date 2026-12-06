#if os(macOS)
import AppKit
import LosttyRemote
import SwiftUI

/// The question over a new window or canvas card from a repo: what's it
/// for? Its keys are the question's while it shows (1, 2, 3, Return for a
/// new worktree, Esc to go back or continue), so typing never reaches the
/// terminal under it; ⌘ shortcuts still work. 3 lists the other folders
/// beside this one, and can make a new one: picking a repo asks the same
/// about it, and any other folder starts the terminal there. A terminal
/// outside any repo (a zone with no folder) starts on that list. Last, it
/// asks which agent starts in the terminal: 1 Claude, 2 Codex, 3 Gemini,
/// or Esc for just a shell. A terminal with no project to ask about asks
/// only that.
@MainActor
final class NewWindowPrompt: ObservableObject, Identifiable {
    enum Stage: Equatable { case choosing, projects, naming, creating, working, agent }

    /// The repo the choices are about: the terminal's, or a project picked;
    /// nil until one is picked when the terminal isn't in a repo.
    @Published private(set) var repo: NewWindowRepo?
    /// The terminal's repo.
    private let start: NewWindowRepo?
    /// The folder whose folders 3 lists, and a new one is made in.
    private let projectsFolder: String
    var projectsFolderName: String { (projectsFolder as NSString).abbreviatingWithTildeInPath }
    /// The projects 3 lists, and the search typed over them.
    private(set) var projects: [NewWindowProject] = []
    @Published var query = "" { didSet { selected = 0 } }
    /// Into `shown`; one past its end is the new folder's row.
    @Published private(set) var selected = 0
    /// A new folder's name, as typed.
    @Published var folderName = ""
    /// Whether a new folder gets a git repo and a private GitHub repo too.
    @Published var wantsGitHub = false
    /// The new folder, made, while its GitHub repo isn't.
    @Published private(set) var madeFolder: NewWindowProject?
    /// Gives a folder its repos: why it couldn't, or nil.
    private let makeRepo: @Sendable (String) -> NewProjectRepo.Failure?
    /// "window" or "card".
    let noun: String
    @Published private(set) var stage: Stage = .choosing
    /// The folder picked, nil to keep the terminal's, while the agent is asked.
    private var chosenFolder: String?
    /// A canvas card in a project's zone asks nothing: it makes a worktree
    /// at once, and with no project yet, once one is picked.
    let worktreeAtOnce: Bool
    @Published private(set) var error: String?
    /// Ends the question: the folder to start the terminal over in, or nil
    /// to keep it, and the agent to start there, or nil for a shell.
    private let finish: (String?, TerminalAgent?) -> Void
    private weak var window: NSWindow?
    /// Whether the question takes the window's keys now: a card's only
    /// while it's the focused card.
    private let takesKeys: () -> Bool
    nonisolated(unsafe) private var monitor: Any?

    init(
        repo: NewWindowRepo?, projectsIn folder: String? = nil, worktreeAtOnce: Bool = false, window: NSWindow,
        noun: String = "window", takesKeys: @escaping () -> Bool = { true },
        makeRepo: @escaping @Sendable (String) -> NewProjectRepo.Failure? = { NewProjectRepo.make(in: $0) },
        finish: @escaping (String?, TerminalAgent?) -> Void
    ) {
        self.makeRepo = makeRepo
        self.worktreeAtOnce = worktreeAtOnce
        self.repo = repo
        self.start = repo
        projectsFolder = repo.map { ($0.root as NSString).deletingLastPathComponent } ?? folder ?? NSHomeDirectory()
        self.noun = noun
        self.window = window
        self.takesKeys = takesKeys
        self.finish = finish
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.take(event) ? nil : event
        }
        if repo == nil && folder == nil {
            stage = .agent
        } else if repo == nil {
            pickProject()
        } else if worktreeAtOnce {
            newWorktree()
        }
    }

    /// The agents the last question offers, its keys 1, 2, 3 in this order.
    static var agents: [TerminalAgent] { TerminalAgent.allCases }

    /// Starts `agent` in the terminal, or nil for just a shell.
    func pickAgent(_ agent: TerminalAgent?) {
        guard stage == .agent else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        finish(chosenFolder, agent)
    }

    /// Whether the question took a key pressed in its window.
    func take(_ event: NSEvent) -> Bool {
        guard event.window === window, takesKeys() else { return false }
        return key(event)
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// Whether the choices are about a project picked with 3.
    var picked: Bool { repo?.checkout != start?.checkout }

    /// On in the picked repo's main folder, or where the terminal is.
    func continueHere() { done(picked ? repo?.checkout : nil) }

    func pickProject() {
        error = nil
        projects = NewWindowProject.list(in: projectsFolder, leaving: start?.root)
        query = ""
        stage = .projects
    }

    /// The projects whose names hold what's typed.
    var shown: [NewWindowProject] {
        let typed = query.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? projects : projects.filter { $0.name.localizedCaseInsensitiveContains(typed) }
    }

    /// A repo asks what the terminal is for there; anything else starts it there.
    func choose(_ project: NewWindowProject) {
        guard let picked = NewWindowRepo.read(pwd: project.path) else { return done(project.path) }
        repo = picked
        stage = .choosing
        if worktreeAtOnce { newWorktree() }
    }

    func chooseSelected() {
        let list = shown
        if list.indices.contains(selected) { choose(list[selected]) } else { nameFolder() }
    }

    /// Asks a new folder's name, starting from what was searched for.
    func nameFolder() {
        error = nil
        folderName = query.trimmingCharacters(in: .whitespaces)
        stage = .naming
    }

    /// Makes the named folder, with its repos if asked for, and starts the
    /// terminal there. An error stays on the card; once the folder is made,
    /// this tries its repos again.
    func makeFolder() {
        guard stage == .naming else { return }
        error = nil
        let folder: NewWindowProject
        if let madeFolder {
            folder = madeFolder
        } else {
            switch NewWindowProject.make(folderName, in: projectsFolder) {
            case .success(let made): folder = made
            case .failure(let failure): return error = failure.message
            }
        }
        guard wantsGitHub else { return done(folder.path) }
        madeFolder = folder
        stage = .creating
        Task { [makeRepo] in
            // Off the main thread: GitHub takes a moment.
            let failure = await Task.detached { makeRepo(folder.path) }.value
            guard let failure else { return done(folder.path) }
            error = failure.message
            stage = .naming
        }
    }

    /// Starts in the new folder, its GitHub repo not made.
    func openMadeFolder() {
        if stage == .naming, let madeFolder { done(madeFolder.path) }
    }

    /// Back from a name to the list, and from the list to the choices; with
    /// no repo to choose about, the terminal stays where it is.
    func back() {
        error = nil
        if stage == .naming {
            // A folder whose GitHub repo failed is there to pick.
            projects = NewWindowProject.list(in: projectsFolder, leaving: start?.root)
            madeFolder = nil
            stage = .projects
        } else if repo == nil {
            done(nil)
        } else {
            stage = .choosing
        }
    }

    /// Makes a worktree on a placeholder branch (`wt-3`), then starts the
    /// terminal there; the branch takes the feature's name when its agent
    /// runs `+ticket working`. An error stays on the card.
    func newWorktree() {
        guard stage == .choosing, let repo else { return }
        error = nil
        stage = .working
        Task {
            // Off the main thread: checking out a big repo takes a moment.
            let made = await Task.detached { NewWindowRepo.addPlaceholderWorktree(repo) }.value
            switch made {
            case .success(let path):
                done(path)
            case .failure(let failure):
                error = failure.message
                stage = .choosing
            }
        }
    }

    /// The folder is settled: next, which agent.
    private func done(_ folder: String?) {
        error = nil
        chosenFolder = folder
        stage = .agent
    }

    /// Whether the card took `event`.
    private func key(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) { return false }
        let escape = event.keyCode == 53
        switch stage {
        case .projects:
            // The search field types and Return picks; arrows move, Esc goes back.
            switch event.keyCode {
            case 125: selected = min(selected + 1, shown.count)
            case 126: selected = max(selected - 1, 0)
            case 53: back()
            default: return false
            }
            return true
        case .naming:
            if escape { back() }
            return escape
        case .choosing:
            switch event.charactersIgnoringModifiers {
            case "1": continueHere()
            case "2", "\r": newWorktree()
            case "3": pickProject()
            default: if escape { continueHere() }
            }
            return true
        case .agent:
            let agents = Self.agents
            if escape {
                pickAgent(nil)
            } else if event.charactersIgnoringModifiers == "\r" {
                pickAgent(agents.first)
            } else if let number = event.charactersIgnoringModifiers.flatMap(Int.init), agents.indices.contains(number - 1) {
                pickAgent(agents[number - 1])
            }
            return true
        case .creating, .working:
            return true
        }
    }
}

/// The new window's question, over everything in it.
struct NewWindowPromptOverlay: View {
    @ObservedObject var sidebar: ExtensionSidebarModel

    var body: some View {
        if let prompt = sidebar.newWindowPrompt {
            ZStack {
                Color.black.opacity(0.35)
                NewWindowPromptCard(prompt: prompt, chrome: sidebar.chromeColor ?? .windowBackgroundColor)
            }
            .transition(.opacity)
        }
    }
}

private struct NewWindowPromptCard: View {
    @ObservedObject var prompt: NewWindowPrompt
    let chrome: NSColor

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let repo = prompt.repo, prompt.stage == .working, prompt.worktreeAtOnce {
                making(repo)
            } else if prompt.stage == .agent {
                agentChoice
            } else if prompt.stage == .naming || prompt.stage == .creating {
                NewWindowFolderName(prompt: prompt)
            } else if let repo = prompt.repo, prompt.stage != .projects {
                choosing(repo)
            } else {
                NewWindowProjectList(prompt: prompt)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: chrome)))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
        .environment(\.colorScheme, chrome.isLightColor ? .light : .dark)
        .padding(16)
    }

    /// Which agent starts in the terminal: one big symbol each.
    private var agentChoice: some View {
        VStack(alignment: .leading, spacing: 14) {
            header("Start which agent?", "Return for Claude, Esc for just a shell.")
            HStack(spacing: 10) {
                ForEach(Array(NewWindowPrompt.agents.enumerated()), id: \.element) { index, agent in
                    NewWindowAgentButton(agent: agent, key: "\(index + 1)") { prompt.pickAgent(agent) }
                }
            }
        }
    }

    /// A project zone's card while its worktree is made.
    private func making(_ repo: NewWindowRepo) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            header("New worktree in \(repo.name)", "From its main branch, as just fetched.")
        }
    }

    private func choosing(_ repo: NewWindowRepo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header("What's this \(prompt.noun) for?",
                   "In \(repo.name)\(repo.branch.map { " on \($0)" } ?? ""). \(prompt.noun.capitalized)s in one folder "
                    + "share its branch: switching it in one switches it in all of them.")
            VStack(spacing: 4) {
                row("1", "arrow.turn.down.right", repo.branch.map { "Continue on \($0)" } ?? "Continue here",
                    prompt.picked ? "The project's main folder." : "The same folder as your other \(prompt.noun)s.",
                    prompt.continueHere)
                row("2 ↩", "arrow.triangle.branch", "Same project but new branch/worktree",
                    "Its own folder and branch, named once the work has a name.", prompt.newWorktree)
                row("3", "folder.badge.plus", "Another project", "Pick or make a folder, or your home folder.",
                    prompt.pickProject)
            }
            .disabled(prompt.stage == .working)
            if prompt.stage == .working {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Making the worktree…").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if let error = prompt.error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(red: 0.95, green: 0.33, blue: 0.30))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func header(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(
        _ key: String, _ symbol: String, _ title: String, _ detail: String, _ action: @escaping () -> Void
    ) -> some View {
        NewWindowPromptRow(key: key, symbol: symbol, title: title, detail: detail, action: action)
    }
}

/// One agent: its symbol, name and number key; lit on hover.
private struct NewWindowAgentButton: View {
    let agent: TerminalAgent
    let key: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                NewWindowAgentMark(agent: agent).frame(width: 34, height: 34)
                Text(agent.name).font(.system(size: 13, weight: .medium))
                Text(key)
                    .font(ClaudeUsageFont.font(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.1 : 0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("Start \(agent.name)")
    }
}

/// An agent's symbol in its own color: Claude's orange asterisk, Codex's
/// code brackets, Gemini's blue sparkle.
struct NewWindowAgentMark: View {
    let agent: TerminalAgent

    var body: some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .foregroundStyle(color)
    }

    private var symbol: String {
        switch agent.rawValue {
        case "claude": "asterisk"
        case "codex": "chevron.left.forwardslash.chevron.right"
        default: "sparkle"
        }
    }

    private var color: Color {
        switch agent.rawValue {
        case "claude": Color(red: 0.85, green: 0.47, blue: 0.34)
        case "codex": .primary
        default: Color(red: 0.32, green: 0.55, blue: 0.98)
        }
    }
}

/// One choice: lit on hover, its number key at the right.
private struct NewWindowPromptRow: View {
    let key: String
    let symbol: String
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 22)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(key)
                    .font(ClaudeUsageFont.font(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, key.count > 1 ? 5 : 0)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
#endif
