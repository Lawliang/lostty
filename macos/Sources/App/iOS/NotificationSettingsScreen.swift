#if os(iOS)
import LosttyRemote
import SwiftUI

/// Settings → Notifications: a switch per kind, for the inbox under 🔔
/// (and the banner while the app is open), and once this phone has push
/// on, a second switch per kind for a push banner.
struct NotificationSettingsScreen: View {
    @EnvironmentObject private var store: MobileStore
    @ObservedObject private var router = PushRouter.shared

    var body: some View {
        Form {
            ForEach(LosttyNote.Kind.allCases, id: \.self) { kind in
                Section {
                    Toggle(kind.settingsTitle, isOn: Binding(
                        get: { store.noteSettings[kind] != .off },
                        set: { store.setDelivery($0 ? .wave : .off, for: kind) }))
                        .tint(LosttyTheme.accent)
                    // Orca edition: push is offered once this phone has it on.
                    if router.state == .on, store.noteSettings[kind] != .off {
                        Toggle("Push to iPhone", isOn: Binding(
                            get: { store.noteSettings[kind] == .push },
                            set: { store.setDelivery($0 ? .push : .wave, for: kind) }))
                            .tint(LosttyTheme.accent)
                    }
                } footer: {
                    Text(kind.settingsDetail)
                }
                .listRowBackground(LosttyTheme.surface)
            }
            Section {
                PushStatusCard()
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        .losttyScreen()
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
