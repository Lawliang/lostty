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
/// A visual card's pages, one tab each, in the order they came; the tab
/// strip shows once there are two. Each page keeps its own view (and its
/// scroll), and only the one shown is on screen. `lostty +visual` on a page
/// shows its tab and reloads it; clicking a tab only shows it.
@MainActor
final class OrcaVisualTabs: NSView {
    static let stripHeight: CGFloat = 28

    /// The terminal whose pages these are.
    let pane: UUID?
    private(set) var pages: [URL]
    private(set) var shown: URL
    /// The tabs or the page shown changed.
    var changed: () -> Void = {}
    private var views: [String: OrcaVisualView] = [:]
    private let strip = NSStackView()

    init(pages: [URL], shown: URL, pane: UUID?) {
        self.pages = pages
        self.shown = shown
        self.pane = pane
        super.init(frame: .zero)
        wantsLayer = true
        strip.orientation = .horizontal
        strip.spacing = 2
        strip.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        strip.wantsLayer = true
        strip.layer?.backgroundColor = NSColor(white: 1, alpha: 0.04).cgColor
        addSubview(strip)
        showTabs()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func has(_ page: URL) -> Bool { pages.contains { $0.path == page.path } }

    /// `lostty +visual` on `page`: its tab, added last when it's new, shown
    /// with the page read again.
    func show(_ page: URL) {
        let fresh = !has(page)
        if fresh { pages.append(page) }
        shown = pages.first { $0.path == page.path } ?? page
        if !fresh { views[shown.path]?.reload() }
        showTabs()
        changed()
    }

    func reloadShown() { views[shown.path]?.reload() }

    private func view(for page: URL) -> OrcaVisualView {
        if let view = views[page.path] { return view }
        let view = OrcaVisualView(page: page)
        views[page.path] = view
        addSubview(view, positioned: .below, relativeTo: strip)
        return view
    }

    private func showTabs() {
        let current = view(for: shown)
        for (path, view) in views { view.isHidden = path != shown.path }
        current.isHidden = false
        for button in strip.arrangedSubviews { strip.removeArrangedSubview(button); button.removeFromSuperview() }
        for (index, page) in pages.enumerated() { strip.addArrangedSubview(tab(page, index: index)) }
        strip.isHidden = pages.count < 2
        needsLayout = true
    }

    private func tab(_ page: URL, index: Int) -> NSButton {
        let selected = page.path == shown.path
        let button = NSButton(title: "", target: self, action: #selector(pick(_:)))
        button.tag = index
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.layer?.backgroundColor = selected ? NSColor(white: 1, alpha: 0.1).cgColor : nil
        button.attributedTitle = NSAttributedString(string: "  \(page.deletingPathExtension().lastPathComponent)  ", attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: selected ? .semibold : .regular),
            .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        button.toolTip = page.path
        let menu = NSMenu()
        let close = NSMenuItem(title: "Close Tab", action: #selector(closeTab(_:)), keyEquivalent: "")
        close.target = self
        close.tag = index
        menu.addItem(close)
        button.menu = menu
        button.heightAnchor.constraint(equalToConstant: Self.stripHeight - 6).isActive = true
        return button
    }

    @objc private func pick(_ sender: NSButton) {
        guard pages.indices.contains(sender.tag) else { return }
        shown = pages[sender.tag]
        showTabs()
        changed()
    }

    @objc private func closeTab(_ sender: NSMenuItem) {
        guard pages.count > 1, pages.indices.contains(sender.tag) else { return }
        let page = pages.remove(at: sender.tag)
        views.removeValue(forKey: page.path)?.removeFromSuperview()
        if page.path == shown.path { shown = pages[min(sender.tag, pages.count - 1)] }
        showTabs()
        changed()
    }

    override func layout() {
        super.layout()
        let top = strip.isHidden ? 0 : Self.stripHeight
        strip.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.stripHeight)
        for view in views.values { view.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top)) }
    }
}
#endif
