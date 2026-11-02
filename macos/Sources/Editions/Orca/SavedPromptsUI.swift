#if os(iOS)
import LosttyRemote
import SwiftUI
import UIKit

/// Orca edition: the saved prompts, kept on this phone.
enum SavedPromptsStore {
    static let key = "LosttyOrcaSavedPrompts"

    static func load(_ defaults: UserDefaults = .standard) -> SavedPrompts {
        SavedPrompts.load(defaults.data(forKey: key))
    }

    static func save(_ prompts: SavedPrompts, _ defaults: UserDefaults = .standard) {
        defaults.set(prompts.data(), forKey: key)
    }

    /// The key row's prompts button: a menu of the prompts, read as it
    /// opens; picking one types it (no Enter, so it can't answer a prompt
    /// on screen by accident).
    static func keyRowButton(type: @escaping (String) -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.accessibilityLabel = "Saved Prompts"
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(title: "Saved Prompts", children: [
            UIDeferredMenuElement.uncached { completion in
                let prompts = load().prompts
                completion(prompts.isEmpty
                    ? [UIAction(title: "Add some in Settings", attributes: .disabled) { _ in }]
                    : prompts.map { prompt in UIAction(title: prompt) { _ in type(prompt) } })
            },
        ])
        button.configurationUpdateHandler = { button in
            var config = UIButton.Configuration.filled()
            config.cornerStyle = .fixed
            config.background.cornerRadius = 8
            config.contentInsets = .zero
            config.image = UIImage(systemName: "text.bubble")
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            config.baseForegroundColor = LosttyUIColor.textPrimary
            config.baseBackgroundColor = button.isHighlighted
                ? LosttyUIColor.textPrimary.withAlphaComponent(0.22) : LosttyUIColor.surface
            button.configuration = config
        }
        return button
    }
}

/// Settings → Saved Prompts: add, delete and reorder them.
struct SavedPromptsScreen: View {
    @State private var saved = SavedPromptsStore.load()
    @State private var draft = ""

    var body: some View {
        List {
            Section {
                ForEach(saved.prompts, id: \.self) { prompt in
                    Text(prompt).font(LosttyFont.mono(.body, size: 15)).foregroundStyle(LosttyTheme.textPrimary)
                }
                .onDelete { offsets in
                    saved.remove(atOffsets: offsets)
                    SavedPromptsStore.save(saved)
                }
                .onMove { offsets, to in
                    saved.move(fromOffsets: offsets, toOffset: to)
                    SavedPromptsStore.save(saved)
                }
            } footer: {
                Text("Tap the speech bubble on the terminal's key row to type one, or pick one in a reply.")
            }
            Section {
                HStack {
                    TextField("New prompt", text: $draft)
                        .submitLabel(.done)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(SavedPrompts.clean(draft) == nil || saved.prompts.count >= SavedPrompts.limit)
                }
            } footer: {
                if saved.prompts.count >= SavedPrompts.limit {
                    Text("Up to \(SavedPrompts.limit). Delete one to add another.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .losttyScreen()
        .navigationTitle("Saved Prompts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }

    private func add() {
        if saved.add(draft) {
            draft = ""
            SavedPromptsStore.save(saved)
        }
    }
}

/// The edition's rows in Settings.
struct OrcaSettingsRows: View {
    var body: some View {
        OrcaLinkRow(title: "Saved Prompts") { SavedPromptsScreen() }
        OrcaLinkRow(title: "Connection Log") { ConnectionLogScreen() }
    }
}

struct OrcaLinkRow<Destination: View>: View {
    let title: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            LosttyCard(padding: 0) {
                HStack {
                    Text(title).font(LosttyFont.body).foregroundStyle(LosttyTheme.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(LosttyTheme.textSecondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
        .buttonStyle(.plain)
    }
}
#endif
