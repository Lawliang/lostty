#if os(macOS)
import AppKit
import WebKit

/// Orca's `::orca-visual`, for the canvas: an agent writes an HTML page and
/// runs `lostty +visual <file>`, which reaches Lostty as the LOSTTY_VISUAL
/// user var, and the page opens in a card beside the agent's. The page
/// runs its own scripts, but reaches no network, reads only its own folder,
/// can't open windows or navigate away, keeps nothing, and has no way to
/// talk to Lostty.
enum OrcaVisual {
    static let userVar = "LOSTTY_VISUAL"
    /// The biggest page Lostty opens.
    static let sizeLimit = 5 * 1024 * 1024
    static let newSize = CGSize(width: 760, height: 560)

    /// Blocks every load but `file:` ones (WebKit's content blocker).
    static let rules = """
        [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},\
        {"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}}]
        """

    /// The page at `path` when it's one Lostty opens: an absolute path to a
    /// regular `.html` or `.htm` file, not a link, no bigger than
    /// `sizeLimit`, and not straight in the home folder or `/`, whose read
    /// access would reach everything.
    static func page(_ path: String, home: String = NSHomeDirectory()) -> URL? {
        guard path.hasPrefix("/"), ["html", "htm"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()),
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? Int ?? .max) <= sizeLimit else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let folder = url.deletingLastPathComponent().path
        guard folder != "/", folder != URL(fileURLWithPath: home).standardizedFileURL.path else { return nil }
        return url
    }

    /// Whether the page may go to `url`: only to itself (a reload or an
    /// anchor on it).
    static func allows(_ url: URL?, page: URL) -> Bool {
        guard let url, url.isFileURL else { return false }
        return url.standardizedFileURL.path == page.standardizedFileURL.path
    }

    /// No storage that outlives the card, no script handlers, no windows.
    @MainActor
    static func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController = WKUserContentController()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        return configuration
    }
}

/// A visual card's page view: loads `page` once the network is blocked,
/// and refuses every navigation away from it.
@MainActor
final class OrcaVisualView: NSView, WKNavigationDelegate {
    let page: URL
    let web: WKWebView
    /// The network blocker is in: until then nothing loads.
    private(set) var isOffline = false

    init(page: URL) {
        self.page = page
        web = WKWebView(frame: .zero, configuration: OrcaVisual.configuration())
        super.init(frame: .zero)
        web.navigationDelegate = self
        web.autoresizingMask = [.width, .height]
        addSubview(web)
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "LosttyOrcaVisualOffline", encodedContentRuleList: OrcaVisual.rules
        ) { [weak self] list, _ in
            MainActor.assumeIsolated {
                // Without the blocker the page would reach the network: it isn't loaded.
                guard let self, let list else { return }
                self.web.configuration.userContentController.add(list)
                self.isOffline = true
                self.reload()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func reload() {
        guard isOffline else { return }
        web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(OrcaVisual.allows(navigationAction.request.url, page: page) ? .allow : .cancel)
    }
}
#endif
