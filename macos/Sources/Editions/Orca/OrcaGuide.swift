#if os(macOS)
import AppKit
import SwiftUI

/// "What This Edition Adds…" in the menu bar's Edition menu: the edition's
/// README.md, bundled with the app, in a window of its own.
@MainActor
enum OrcaGuide {
    static let title = "What This Edition Adds…"
    private static var window: NSWindow?

    /// The item, at the end of `menu`, in any edition but Core.
    static func addItem(to menu: NSMenu, edition: LosttyEdition = .current) {
        guard !edition.isCore else { return }
        menu.addItem(.separator())
        menu.addItem(OrcaMenuAction.item(title) { show() })
    }

    static var readme: String? {
        Bundle.main.url(forResource: "README", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    static func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let blocks = OrcaGuideBlock.blocks(of: readme ?? "# Lostty Beta\n\nThis build has no guide.")
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 680),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Lostty Beta · \(LosttyEdition.current.title)"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: OrcaGuideView(blocks: blocks))
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// A piece of the guide: a heading, a paragraph or a bullet, its text
/// still holding inline markdown (bold, code, links).
enum OrcaGuideBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullet(String)

    /// Lines joined into paragraphs at blank lines; `#` lines are headings
    /// and `- ` lines bullets, an indented line carrying on the one above.
    static func blocks(of markdown: String) -> [OrcaGuideBlock] {
        var blocks: [OrcaGuideBlock] = []
        var open: OrcaGuideBlock?
        func close() {
            if let open { blocks.append(open) }
            open = nil
        }
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                close()
            } else if let hashes = line.firstIndex(where: { $0 != "#" }), hashes != line.startIndex,
                      line[hashes] == " " {
                close()
                blocks.append(.heading(level: line.distance(from: line.startIndex, to: hashes),
                                       text: line[hashes...].trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                close()
                open = .bullet(String(line.dropFirst(2)))
            } else {
                switch open {
                case .paragraph(let text): open = .paragraph(text + " " + line)
                case .bullet(let text): open = .bullet(text + " " + line)
                default: open = .paragraph(line)
                }
            }
        }
        close()
        return blocks
    }

    /// `text` with its inline markdown applied.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

private struct OrcaGuideView: View {
    let blocks: [OrcaGuideBlock]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .heading(let level, let text):
                        Text(OrcaGuideBlock.inline(text))
                            .font(level == 1 ? .title.bold() : level == 2 ? .title3.bold() : .headline)
                            .padding(.top, level == 1 ? 0 : 8)
                    case .paragraph(let text):
                        Text(OrcaGuideBlock.inline(text))
                    case .bullet(let text):
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•")
                            Text(OrcaGuideBlock.inline(text))
                        }
                    }
                }
            }
            .font(.system(size: 13))
            .lineSpacing(2)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(28)
        }
    }
}
#endif
