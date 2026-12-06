#if os(macOS)
import AppKit
import SwiftUI

/// A project the new-window question's 3 offers: a folder beside the
/// terminal's repo, or the home folder.
struct NewWindowProject: Equatable {
    let name: String
    let path: String

    var isHome: Bool { path == NSHomeDirectory() }

    /// The folders in the folder holding `root` (`~/projectrepos` for
    /// `~/projectrepos/lostty`), `root` left out, the one used last first;
    /// then the home folder.
    static func list(near root: String) -> [NewWindowProject] {
        list(in: (root as NSString).deletingLastPathComponent, leaving: root)
    }

    /// Where a terminal outside any repo looks for projects: the folder
    /// holding the first of `folders` (the canvas's zones') that exists,
    /// else `~/projectrepos`, else home.
    static func folder(near folders: [String]) -> String {
        let files = FileManager.default
        if let first = folders.first(where: { files.fileExists(atPath: $0) }) {
            return (first as NSString).deletingLastPathComponent
        }
        let repos = (NSHomeDirectory() as NSString).appendingPathComponent("projectrepos")
        return files.fileExists(atPath: repos) ? repos : NSHomeDirectory()
    }

    /// The folders in `parent` (a new project's may not be a repo yet),
    /// `root` left out, the one used last first; then the home folder.
    static func list(in parent: String, leaving root: String?) -> [NewWindowProject] {
        let folders = ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .map { (parent as NSString).appendingPathComponent($0) }
            .filter { $0 != root && isFolder($0) }
            .map { (path: $0, used: lastUsed($0)) }
            .sorted { $0.used > $1.used }
            .map { NewWindowProject(name: ($0.path as NSString).lastPathComponent, path: $0.path) }
        return folders + [NewWindowProject(name: "Home folder", path: NSHomeDirectory())]
    }

    struct Failure: Error, Equatable { let message: String }

    /// Makes the folder `name` in `parent`.
    static func make(_ name: String, in parent: String) -> Result<NewWindowProject, Failure> {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return .failure(Failure(message: "Type a name.")) }
        // A hidden folder would never be listed, and "..", "a/b" go elsewhere.
        if name.hasPrefix(".") || name.contains("/") {
            return .failure(Failure(message: "A name can't start with a dot or have a slash."))
        }
        let path = (parent as NSString).appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: path) {
            return .failure(Failure(message: "There's already a \u{201C}\(name)\u{201D} here."))
        }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        } catch {
            return .failure(Failure(message: error.localizedDescription))
        }
        return .success(NewWindowProject(name: name, path: path))
    }

    private static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// When git last touched a repo's index (a status, checkout or commit);
    /// when another folder last changed.
    private static func lastUsed(_ folder: String) -> Date {
        let files = FileManager.default
        for path in [folder + "/.git/index", folder + "/.git", folder] {
            if let date = (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date { return date }
        }
        return .distantPast
    }
}

/// 3's list: a search field over the folders, the selected one lit, and
/// a new folder's row under them. The list shrinks on a short card, so the
/// field and that row always show.
struct NewWindowProjectList: View {
    @ObservedObject var prompt: NewWindowPrompt
    @FocusState private var fieldFocused: Bool

    private static let rowHeight: CGFloat = 43
    private static let rowSpacing: CGFloat = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Which project?").font(.system(size: 15, weight: .semibold))
                Text("Type to search, ↑↓ to move, Return to pick, Esc to go back.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            NewWindowField(symbol: "magnifyingglass", placeholder: "Search folders", text: $prompt.query)
                .focused($fieldFocused)
                .onSubmit { prompt.chooseSelected() }
                .onAppear { DispatchQueue.main.async { fieldFocused = true } }
            let shown = prompt.shown
            if shown.isEmpty {
                Text("No folder matches.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: Self.rowSpacing) {
                            ForEach(Array(shown.enumerated()), id: \.element.path) { index, project in
                                row(project.isHome ? "house" : "folder", project.name,
                                    (project.path as NSString).abbreviatingWithTildeInPath,
                                    lit: index == prompt.selected) { prompt.choose(project) }
                                    .id(project.path)
                            }
                        }
                    }
                    .frame(maxHeight: min(300, CGFloat(shown.count) * (Self.rowHeight + Self.rowSpacing)))
                    .onChange(of: prompt.selected) { _, selected in
                        if shown.indices.contains(selected) { proxy.scrollTo(shown[selected].path) }
                    }
                }
            }
            Divider()
            row("folder.badge.plus", "New folder…", "In \(prompt.projectsFolderName)",
                lit: prompt.selected == shown.count, prompt.nameFolder)
        }
    }

    private func row(
        _ symbol: String, _ title: String, _ detail: String, lit: Bool, _ action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(lit ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A new folder's name, typed, and whether it gets a GitHub repo; Return
/// makes it and starts the terminal there.
struct NewWindowFolderName: View {
    @ObservedObject var prompt: NewWindowPrompt
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New folder").font(.system(size: 15, weight: .semibold))
                Text("In \(prompt.projectsFolderName)."
                    + (prompt.madeFolder == nil ? " Return to make it, Esc to go back." : ""))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            NewWindowField(symbol: "folder.badge.plus", placeholder: "Folder name", text: $prompt.folderName)
                .focused($fieldFocused)
                .onSubmit { prompt.makeFolder() }
                .onAppear { DispatchQueue.main.async { fieldFocused = true } }
                .disabled(prompt.madeFolder != nil)
            Toggle(isOn: $prompt.wantsGitHub) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Create a private GitHub repo").font(.system(size: 13))
                    Text("Sets up git in the folder too.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(prompt.madeFolder != nil)
            if let error = prompt.error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(red: 0.95, green: 0.33, blue: 0.30))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Making the GitHub repo…").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if prompt.madeFolder == nil {
                    Button("Back") { prompt.back() }
                    Button("Create") { prompt.makeFolder() }
                } else if !busy {
                    Button("Open Without It") { prompt.openMadeFolder() }
                    Button("Try Again") { prompt.makeFolder() }
                }
            }
        }
    }

    private var busy: Bool { prompt.stage == .creating }
}

/// The question's text field, its symbol inside it.
private struct NewWindowField: View {
    let symbol: String
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            TextField(placeholder, text: $text).textFieldStyle(.plain)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
    }
}
#endif
