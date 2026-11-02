#if os(macOS)
import Foundation

/// Where the Orca edition keeps its own files, apart from Core's saved
/// ones: `~/Library/Application Support/Lostty/editions/orca/`.
enum OrcaData {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lostty/editions/orca", isDirectory: true)
    }
}
#endif
