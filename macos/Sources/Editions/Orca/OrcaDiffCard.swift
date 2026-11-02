#if os(macOS)
import AppKit
import SwiftUI

/// A diff card's state: the folder's changes, the owner's notes on their
/// lines, and how the last send went.
@MainActor
final class OrcaDiffReview: ObservableObject {
    enum Load: Equatable {
        case loading
        case loaded(OrcaDiff)
        case failed(String)
    }

    struct Spot: Equatable {
        var path: String
        var line: Int
    }

    let folder: String
    @Published private(set) var load: Load = .loading {
        didSet { changed() }
    }
    @Published private(set) var notes: OrcaReviewNotes {
        didSet { changed() }
    }
    /// The line a note is being written on.
    @Published var writing: Spot?
    @Published var draft = ""
    @Published private(set) var status: String? {
        didSet { changed() }
    }
    /// Told after its notes, changes or status change.
    var changed: () -> Void = {}

    init(folder: String, notes: [OrcaReviewNote] = []) {
        self.folder = folder
        self.notes = OrcaReviewNotes(notes)
    }

    var title: String {
        let name = URL(fileURLWithPath: folder).lastPathComponent
        guard case .loaded(let diff) = load else { return "Changes in \(name)" }
        return diff.base.map { "Changes in \(name) since \($0)" } ?? "Uncommitted changes in \(name)"
    }

    func refresh() async {
        load = .loading
        let folder = folder
        let read = await Task.detached(priority: .userInitiated) { OrcaDiff.read(folder) }.value
        switch read {
        case .success(let diff): load = .loaded(diff)
        case .failure(let error): load = .failed(error.message)
        }
    }

    func write(at spot: Spot) {
        if writing != spot { draft = "" }
        writing = spot
    }

    func saveDraft() {
        guard let spot = writing else { return }
        notes.add(path: spot.path, line: spot.line, text: draft)
        writing = nil
        draft = ""
    }

    func remove(_ note: OrcaReviewNote) {
        notes.remove(note.id)
    }

    /// Holds the notes for a send: their message, or nil when there's
    /// nothing to send or a send is on its way.
    func beginSend() -> String? {
        let message = notes.beginSend()
        if message != nil { status = "Sending…" }
        return message
    }

    func endSend(delivered: Bool, _ status: String) {
        notes.endSend(delivered: delivered)
        self.status = status
    }

    /// What the owner reads after typing into an agent came to `outcome`.
    static func status(_ outcome: OrcaTypingOutcome, to agent: String) -> String {
        switch outcome {
        case .sent: "Sent to \(agent)."
        case .refused: "Not sent: \(agent) is working or has text in its box. Your notes are kept."
        case .typedNotSubmitted: "Typed into \(agent), but its box changed before Return. Your notes are kept."
        case .requeued: "Typed into \(agent), but it didn't start. Your notes are kept."
        }
    }
}

/// The diff card's contents: each changed file's lines, the notes under
/// them, and a field on the line being noted.
struct OrcaDiffContent: View {
    @ObservedObject var review: OrcaDiffReview

    var body: some View {
        VStack(spacing: 0) {
            if let status = review.status {
                Text(status)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.04))
            }
            switch review.load {
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                Text(message).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let diff) where diff.files.isEmpty:
                Text("No changes.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let diff):
                lines(diff)
            }
        }
    }

    /// Where each line number's notes show: its first row in `file`, so a
    /// removed line and the line now in its place share them.
    static func firstRows(_ file: OrcaDiff.File) -> [Int: Int] {
        var firsts: [Int: Int] = [:]
        for (index, line) in file.lines.enumerated() {
            if let at = line.at, firsts[at] == nil { firsts[at] = index }
        }
        return firsts
    }

    private func lines(_ diff: OrcaDiff) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(diff.files) { file in
                    OrcaDiffFileHeader(file: file)
                    let firsts = Self.firstRows(file)
                    ForEach(Array(file.lines.enumerated()), id: \.offset) { index, line in
                        OrcaDiffLineRow(
                            line: line, path: file.path, holdsNotes: line.at.map { firsts[$0] == index } ?? false,
                            review: review)
                    }
                    if file.isBinary {
                        Text("Binary file").font(.system(size: 11)).foregroundStyle(.secondary).padding(8)
                    } else if file.isCut {
                        Text("More lines not shown").font(.system(size: 11)).foregroundStyle(.secondary).padding(8)
                    }
                }
            }
            .textSelection(.enabled)
        }
    }
}

private struct OrcaDiffFileHeader: View {
    let file: OrcaDiff.File

    var body: some View {
        HStack(spacing: 8) {
            Text(file.path).font(.system(size: 12, weight: .semibold, design: .monospaced))
            Spacer()
            Text("+\(file.added)").foregroundStyle(.green)
            Text("−\(file.removed)").foregroundStyle(.red)
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.07))
        .padding(.top, 8)
    }
}

/// One line: its numbers, its text, a + to note it on hover, its notes,
/// and the note field while it's being noted.
private struct OrcaDiffLineRow: View {
    let line: OrcaDiff.Line
    let path: String
    /// Notes on its number, and the note field, show under it.
    let holdsNotes: Bool
    @ObservedObject var review: OrcaDiffReview
    @State private var hovering = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                number(line.old)
                number(line.new)
                Text(sign).frame(width: 14)
                Text(line.text.isEmpty ? " " : line.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let at = line.at, hovering {
                    Button { review.write(at: .init(path: path, line: at)) } label: {
                        Image(systemName: "plus.bubble")
                    }
                    .buttonStyle(.plain)
                    .help("Add a note on this line")
                    .padding(.trailing, 8)
                }
            }
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(line.kind == .hunk ? Color.secondary : Color.primary)
            .padding(.vertical, 1)
            .background(background)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            if let at = line.at, holdsNotes {
                ForEach(review.notes.notes.filter { $0.path == path && $0.line == at }) { note in
                    OrcaDiffNoteView(note: note, sending: review.notes.sending.contains(note.id)) { review.remove(note) }
                }
                if review.writing == .init(path: path, line: at) { field }
            }
        }
    }

    private var field: some View {
        HStack(alignment: .top, spacing: 8) {
            TextField("Note for the agent", text: $review.draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...6)
                .focused($fieldFocused)
                .onSubmit { review.saveDraft() }
                .onExitCommand { review.writing = nil }
                .onAppear { fieldFocused = true }
            // No default or cancel button: those take Return and Escape
            // from every pane on the canvas.
            Button("Add") { review.saveDraft() }
                .disabled(review.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel") { review.writing = nil }
        }
        .controlSize(.small)
        .padding(8)
        .background(Color.accentColor.opacity(0.08))
    }

    private var sign: String {
        switch line.kind {
        case .added: "+"
        case .removed: "−"
        case .context, .hunk: " "
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: Color.green.opacity(0.12)
        case .removed: Color.red.opacity(0.12)
        case .hunk: Color.primary.opacity(0.04)
        case .context: hovering ? Color.primary.opacity(0.04) : .clear
        }
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .foregroundStyle(.tertiary)
            .frame(width: 44, alignment: .trailing)
            .padding(.trailing, 6)
    }
}

private struct OrcaDiffNoteView: View {
    let note: OrcaReviewNote
    let sending: Bool
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.bubble").foregroundStyle(Color.accentColor)
            Text(note.text).frame(maxWidth: .infinity, alignment: .leading)
            if !sending {
                Button(action: remove) { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Delete this note")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 64)
        .padding(.vertical, 3)
        .opacity(sending ? 0.6 : 1)
    }
}

/// The title bar's "3 notes" chip. Dragged onto a terminal card, its agent
/// gets the notes; onto the canvas between cards, a new Claude does. Its
/// drag carries only a type no view takes, so a pane never pastes it.
final class OrcaNotesChip: NSView, NSDraggingSource {
    static let dragType = NSPasteboard.PasteboardType("com.lawliang.lostty.orca-notes")

    private let label = OrcaCardLabel(labelWithString: "")
    private var pressed: NSEvent?
    /// Let go at a point on screen.
    var dropped: (NSPoint) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.textColor = .white
        addSubview(label)
        toolTip = "Drag onto a terminal card to send these notes to its agent, or onto empty canvas to start a new Claude with them"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(count: Int, sending: Bool) {
        isHidden = count == 0
        label.stringValue = sending ? "Sending…" : "\(count) \(count == 1 ? "note" : "notes") · drag to send"
        layer?.backgroundColor = (sending ? NSColor.secondaryLabelColor : NSColor.controlAccentColor).cgColor
        superview?.needsLayout = true
    }

    override var fittingSize: NSSize {
        let text = label.fittingSize
        return NSSize(width: text.width + 20, height: 20)
    }

    override func layout() {
        super.layout()
        let text = label.fittingSize
        label.frame = NSRect(x: 10, y: (bounds.height - text.height) / 2, width: text.width, height: text.height)
    }

    override func updateLayer() {}

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        pressed = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        self.pressed = nil
        let item = NSPasteboardItem()
        item.setString("", forType: Self.dragType)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        dragging.setDraggingFrame(bounds, contents: snapshot())
        let session = beginDraggingSession(with: [dragging], event: pressed, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    override func mouseUp(with event: NSEvent) {
        pressed = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .generic : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dropped(screenPoint)
    }

    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }
}
#endif
