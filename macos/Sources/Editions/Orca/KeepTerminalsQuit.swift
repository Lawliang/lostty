#if os(macOS)
import AppKit
import LosttyRemote

/// Orca: Quit and Keep Terminals. Lostty quits, but its terminals' tmux
/// sessions (shells, agents mid-turn) keep running, and the next launch
/// puts every window and card back on them, as Restart to Update does
/// without starting a new Lostty and without its two-minute limit. Plain
/// Quit still ends them, unless "Keep Terminals When Quitting" is on.
/// If the sessions are gone by the next launch (the Mac restarted),
/// "Continue your last session?" applies as after any quit.
@MainActor
enum KeepTerminalsQuit {
    /// This quit keeps the terminals.
    private(set) static var isKeeping = false

    nonisolated static var url: URL {
        OrcaData.folder.appendingPathComponent("kept-\(Bundle.main.bundleIdentifier ?? "com.lawliang.lostty").json")
    }

    /// The menu item: quit, keeping the terminals.
    static func quit() {
        isKeeping = true
        NSApp.terminate(nil)
    }

    /// Lostty is about to quit (`deliberate`: you asked, not a shutdown):
    /// true when this quit keeps the terminals, its windows saved for the
    /// next launch. False to quit as usual, also when saving failed.
    static func begin(deliberate: Bool) -> Bool {
        guard isKeeping || (deliberate && OrcaSettings.load().keepTerminalsOnQuit) else { return false }
        var handoff = LosttyRestart.handoff(windows: WindowSnapshot.capture())
        // Quitting ends Stay Awake (the Mac may sleep), kept terminals or not.
        handoff.stayAwakeOn = false
        do {
            try handoff.save(to: url)
            isKeeping = true
        } catch {
            isKeeping = false
        }
        return isKeeping
    }

    /// Whether the last Lostty quit keeping its terminals and they still
    /// run: window restoration stands down for the saved windows.
    nonisolated static let restoresFromSnapshot: Bool = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              let handoff = RestartHandoff.peek(at: url), handoff.windows != nil else { return false }
        return isLive(handoff, sessions: TmuxClient().remoteSessions(), isAlive: ProcessLiveness.isAlive)
    }()

    /// The kept quit's Lostty has exited and left sessions running.
    nonisolated static func isLive(_ handoff: RestartHandoff, sessions: [RemoteSession], isAlive: (Int32) -> Bool) -> Bool {
        !isAlive(handoff.pid) && sessions.contains { $0.owner == handoff.pid }
    }

    /// At launch: the kept terminals back where they were. Never in the
    /// test host. True when it did.
    @discardableResult
    static func resumeIfKept() -> Bool {
        LosttyRestart.resumeIfRestarted(from: url) { handoff in
            isLive(handoff, sessions: TmuxClient().remoteSessions(), isAlive: ProcessLiveness.isAlive)
        }
    }

    /// Below Quit in the app menu: "Quit and Keep Terminals", and the
    /// setting that makes Quit do the same.
    static func installMenuItems() {
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let quit = menu.items.firstIndex(where: { $0.action == #selector(NSApplication.terminate(_:)) }),
              !menu.items.contains(where: { $0.action == #selector(KeepTerminalsMenuTarget.quitKeeping) }) else { return }
        let target = KeepTerminalsMenuTarget.shared
        let keep = NSMenuItem(title: "Quit and Keep Terminals", action: #selector(KeepTerminalsMenuTarget.quitKeeping), keyEquivalent: "")
        keep.target = target
        let setting = NSMenuItem(
            title: "Keep Terminals When Quitting", action: #selector(KeepTerminalsMenuTarget.toggleSetting(_:)), keyEquivalent: "")
        setting.target = target
        menu.insertItem(keep, at: quit + 1)
        menu.insertItem(setting, at: quit + 2)
    }
}

/// The menu items' target.
@MainActor
final class KeepTerminalsMenuTarget: NSObject, NSMenuItemValidation {
    static let shared = KeepTerminalsMenuTarget()

    @objc func quitKeeping() {
        KeepTerminalsQuit.quit()
    }

    @objc func toggleSetting(_ sender: NSMenuItem) {
        var settings = OrcaSettings.load()
        settings.keepTerminalsOnQuit.toggle()
        settings.save()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleSetting(_:)) { item.state = OrcaSettings.load().keepTerminalsOnQuit ? .on : .off }
        return true
    }
}

/// The Orca edition's own settings, in `settings.json`.
struct OrcaSettings: Codable, Equatable {
    /// Quit (⌘Q) keeps the terminals, as Quit and Keep Terminals does.
    var keepTerminalsOnQuit = false

    static var url: URL { OrcaData.folder.appendingPathComponent("settings.json") }

    static func load(from url: URL = url) -> OrcaSettings {
        (try? JSONDecoder().decode(OrcaSettings.self, from: Data(contentsOf: url))) ?? OrcaSettings()
    }

    func save(to url: URL = Self.url) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
#endif
