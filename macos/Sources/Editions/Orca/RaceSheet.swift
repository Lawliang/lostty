#if os(macOS)
import AppKit
import LosttyRemote
import SwiftUI

extension CanvasController {
    /// The + menu's Race…: a sheet over the canvas for a prompt, a repo,
    /// the agents racing and how freely they act. Start makes the
    /// worktrees, then opens the race (`openRace`).
    func showRaceSheet() {
        guard let window else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        var plan = RacePlan()
        plan.folder = raceFolder
        let host = NSHostingController(rootView: RaceSheet(
            plan: plan,
            dismiss: { [weak window, weak sheet] in
                guard let sheet else { return }
                window?.endSheet(sheet)
            },
            start: { [weak self] plan in
                let made = await Task.detached(priority: .userInitiated) { RaceLaunch.makeWorktrees(plan) }.value
                switch made {
                case .success(let race):
                    self?.openRace(race, permission: plan.permission)
                    return nil
                case .failure(let failure):
                    return failure.message
                }
            }))
        host.sizingOptions = [.preferredContentSize]
        sheet.contentViewController = host
        window.beginSheet(sheet)
    }
}

/// The Race sheet. Two agents to start, Claude and Codex, each with its
/// own default model; up to five.
struct RaceSheet: View {
    @State var plan: RacePlan
    let dismiss: () -> Void
    /// Starts the race: nil when it did, else why not.
    let start: @MainActor (RacePlan) async -> String?

    @State private var models: [TerminalAgent: [AgentModel]] = [:]
    @State private var starting = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Race").font(.headline)
            Text("Every agent gets the same prompt, on its own branch from the latest main, side by side in a new zone. "
                + "Keep the best with Keep This One on its card.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            section("Prompt") {
                TextEditor(text: $plan.prompt)
                    .font(.body)
                    .frame(minHeight: 90)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
            }
            section("Repo") {
                HStack {
                    TextField("Folder", text: $plan.folder)
                    Button("Choose…", action: chooseFolder)
                }
            }
            section("Agents") {
                ForEach($plan.rows) { $row in rowView($row) }
                if plan.rows.count < RacePlan.sizes.upperBound {
                    Button {
                        plan.rows.append(.init(agent: plan.rows.last?.agent ?? .claude))
                    } label: {
                        Label("Add Agent", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                }
            }
            section("Permission") {
                Picker("Permission", selection: $plan.permission) {
                    Text("Your Settings").tag(AgentPermission?.none)
                    ForEach(AgentPermission.allCases, id: \.self) { Text($0.name).tag(AgentPermission?.some($0)) }
                }
                .labelsHidden()
                .fixedSize()
                Text("Agents left alone usually get further with Auto or Full Access.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let message = failure ?? plan.problem?.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(failure == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if starting {
                    ProgressView().controlSize(.small)
                    Text("Making \(plan.rows.count) worktrees…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: dismiss)
                    .keyboardShortcut(.cancelAction)
                Button("Start Race") {
                    starting = true
                    failure = nil
                    Task {
                        failure = await start(plan)
                        starting = false
                        if failure == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan.problem != nil || starting)
            }
        }
        .padding(20)
        .frame(width: 520)
        .disabled(starting)
        .task { await loadModels() }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
    }

    private func rowView(_ row: Binding<RacePlan.Row>) -> some View {
        HStack {
            Picker("Agent", selection: row.agent) {
                ForEach(TerminalAgent.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .onChange(of: row.wrappedValue.agent) { row.wrappedValue.model = "" }
            Picker("Model", selection: row.model) {
                Text("Default Model").tag("")
                ForEach(models[row.wrappedValue.agent] ?? [], id: \.id) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            Button {
                plan.rows.removeAll { $0.id == row.wrappedValue.id }
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .disabled(plan.rows.count <= RacePlan.sizes.lowerBound)
            .help("Remove")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if !plan.folder.isEmpty { panel.directoryURL = URL(fileURLWithPath: (plan.folder as NSString).expandingTildeInPath) }
        if panel.runModal() == .OK, let url = panel.url { plan.folder = url.path }
    }

    /// Each agent's models as its own picker lists them, or Claude's
    /// aliases when there's no list.
    private func loadModels() async {
        for agent in TerminalAgent.allCases {
            models[agent] = await Task.detached(priority: .userInitiated) {
                let listed = ProcessRunner.run("/bin/sh", ["-c", TmuxRemote.agentModelsCommand(agent)], timeout: 5)
                    .map { TmuxRemote.parseAgentModels($0.stdout, for: agent).models } ?? []
                return listed.isEmpty ? agent.fallbackModels : listed
            }.value
        }
    }
}
#endif
