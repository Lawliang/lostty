#if os(iOS)
import LosttyRemote
import SwiftUI
import UIKit
import UserNotifications

/// Orca edition on the phone: what starts at launch, and push.
@MainActor
enum OrcaPhone {
    static func start() {
        ConnectionLogStore.shared.start()
        UNUserNotificationCenter.current().delegate = PushRouter.shared
        Task { await PushRouter.shared.renewIfAllowed() }
    }

    /// The live list's connection closed without the app closing it.
    static func watchDropped() {
        ConnectionLogStore.shared.record(ConnectionEvent(
            date: Date(), kind: .dropped, host: "", detail: "The live list lost its connection and will reconnect."))
    }
}

/// Push on the phone: asks iOS for a token, leaves it on the Mac, opens
/// the terminal a tapped push names, and takes away a banner whose note
/// was read elsewhere. iOS gives a token only to a build signed with an
/// App ID that has push (`PushSetup.Missing.pushAppID`).
@MainActor
final class PushRouter: NSObject, ObservableObject {
    static let shared = PushRouter()

    enum State: Equatable {
        case off
        case denied
        case asking
        case on
        /// iOS refused a token; usually the build has no push entitlement.
        case failed(String)
    }

    @Published private(set) var state: State = .off
    /// A tapped push's terminal, until the list opens it.
    @Published var pendingSession: String?
    /// What the Mac says push still needs, once read.
    @Published private(set) var macStatus: PushStatus?
    /// The app's store, for reaching the Mac; the list sets it.
    weak var store: MobileStore? {
        didSet { if store != nil, oldValue == nil { Task { await sendToken() } } }
    }
    private var token: String?
    private var sentToken: String?

    func turnOn() async {
        state = .asking
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else {
            state = .denied
            return
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// iOS can change the token between launches: ask again when push was
    /// allowed before.
    func renewIfAllowed() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .authorized { UIApplication.shared.registerForRemoteNotifications() }
    }

    func registered(_ deviceToken: Data) {
        token = deviceToken.map { String(format: "%02x", $0) }.joined()
        state = .on
        Task { await sendToken() }
    }

    func failedToRegister(_ error: Error) {
        state = .failed(error.localizedDescription)
    }

    private func sendToken() async {
        guard let token, token != sentToken, let store, !store.settings.remoteHosts.isEmpty else { return }
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        let phone = APNs.PhoneToken(phoneID: store.phoneID, name: DeviceModel.current, token: token, sandbox: sandbox)
        if (try? await store.withConnection { try await $0.savePushToken(phone) }) != nil { sentToken = token }
    }

    func readMacStatus(store: MobileStore) async {
        guard !store.settings.remoteHosts.isEmpty else { return }
        macStatus = try? await store.withConnection { try await $0.pushStatus() }
    }

    /// A silent push from the Mac: that note was read somewhere else.
    func received(_ userInfo: [AnyHashable: Any]) async {
        guard let id = PushPayload.dismissed(in: userInfo) else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }
}

extension PushRouter: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let session = PushPayload.sessionID(in: response.notification.request.content.userInfo)
        await MainActor.run { pendingSession = session }
    }

    /// In the app, the list says it already: no banner.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.list]
    }
}

/// The app delegate iOS's push callbacks need.
final class OrcaAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { PushRouter.shared.registered(deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        MainActor.assumeIsolated { PushRouter.shared.failedToRegister(error) }
    }

    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        await PushRouter.shared.received(userInfo)
        return .noData
    }
}

/// On the list: opens the terminal a tapped push names, once the list
/// has it.
struct OpenFromPush: ViewModifier {
    let open: (RemoteSession) -> Void
    @EnvironmentObject private var store: MobileStore
    @ObservedObject private var router = PushRouter.shared
    private var sessions: [RemoteSession] { store.sessions }

    func body(content: Content) -> some View {
        content
            .onAppear { router.store = store }
            .onChange(of: router.pendingSession) { openPending() }
            .onChange(of: sessions.map(\.id)) { openPending() }
    }

    private func openPending() {
        guard let id = router.pendingSession, let session = sessions.first(where: { $0.id == id }) else { return }
        router.pendingSession = nil
        open(session)
    }
}

/// Settings → Notifications: push on this phone, and what it still needs.
struct PushStatusCard: View {
    @EnvironmentObject private var store: MobileStore
    @ObservedObject private var router = PushRouter.shared

    var body: some View {
        LosttyCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Push to iPhone").font(LosttyFont.bodyEmphasis).foregroundStyle(LosttyTheme.textPrimary)
                Text(summary).font(LosttyFont.detail).foregroundStyle(LosttyTheme.textSecondary)
                if let missing = router.macStatus?.missing, !missing.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your Mac still needs:").font(LosttyFont.detail).foregroundStyle(LosttyTheme.textSecondary)
                        ForEach(missing, id: \.self) { item in
                            Label(item, systemImage: "circle")
                                .font(LosttyFont.detail)
                                .foregroundStyle(LosttyTheme.textPrimary)
                        }
                    }
                }
                if router.state == .off || router.state == .denied {
                    Button("Turn On Push") { Task { await router.turnOn() } }
                        .buttonStyle(.lostty(.secondary))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await router.readMacStatus(store: store) }
    }

    private var summary: String {
        switch router.state {
        case .off: "Banners when a terminal needs you or finishes, while the app is closed. Set up on your Mac first: Phone Access → Set Up Push."
        case .denied: "iOS Settings → Lostty → Notifications is off."
        case .asking: "Asking iOS…"
        case .on: "On. Your Mac pushes once it has its Apple key."
        case .failed(let why): "This build can't get pushes yet: \(why)"
        }
    }
}
#endif
