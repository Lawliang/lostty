#if os(iOS)
import LosttyRemote
import SwiftUI

/// Orca edition: under a waiting row, a reply sent into its terminal
/// without opening it (`QuickReply`), or Yes and No for a permission
/// prompt once the screen shows Claude Code's menu.
struct QuickReplyBar: View {
    let session: RemoteSession
    @EnvironmentObject private var store: MobileStore
    @State private var text = ""
    @State private var sending = false
    @State private var problem: String?
    /// The permission menu on screen, once read; nil before or without one.
    @State private var menu: PermissionMenu?
    @State private var menuRead = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch QuickReply.refusal(for: session) {
            case .asksPermission: permission
            case .asksQuestion: hint(QuickReply.Refusal.asksQuestion.message)
            case nil: field
            case .some: EmptyView()
            }
            if let problem {
                Text(problem)
                    .font(LosttyFont.detail)
                    .foregroundStyle(LosttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, LosttyTheme.margin)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
    }

    private var field: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(SavedPromptsStore.load().prompts, id: \.self) { prompt in
                    Button(prompt) { text = prompt }
                }
            } label: {
                Image(systemName: "text.bubble")
                    .foregroundStyle(LosttyTheme.textSecondary)
                    .frame(width: 32, height: 36)
            }
            .accessibilityLabel("Saved Prompts")
            TextField("Reply to Claude", text: $text, axis: .vertical)
                .lineLimit(1...4)
                .font(LosttyFont.body)
                .focused($focused)
                .submitLabel(.send)
                .onSubmit(send)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(LosttyTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Button(action: send) {
                if sending {
                    ProgressView().frame(width: 30, height: 30)
                } else {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(QuickReply.clean(text) == nil ? LosttyTheme.textSecondary : LosttyTheme.accent)
                }
            }
            .buttonStyle(.plain)
            .disabled(sending || QuickReply.clean(text) == nil)
            .accessibilityLabel("Send Reply")
        }
    }

    @ViewBuilder private var permission: some View {
        Group {
            if let menu {
                HStack(spacing: 8) {
                    Text(menu.question ?? "Allow?")
                        .font(LosttyFont.detail)
                        .foregroundStyle(LosttyTheme.textSecondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("No") { answer(.no) }.buttonStyle(.lostty(.secondary)).fixedSize()
                    Button("Yes") { answer(.yes) }.buttonStyle(.lostty(.primary)).fixedSize()
                }
                .disabled(sending)
            } else if menuRead {
                hint("Open the terminal to answer.")
            }
        }
        // Read again whenever the Mac says it asks something new.
        .task(id: session.action) {
            menuRead = false
            menu = await store.permissionMenu(in: session)
            menuRead = true
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(LosttyFont.detail).foregroundStyle(LosttyTheme.textSecondary)
    }

    private func send() {
        guard let reply = QuickReply.clean(text), !sending else { return }
        sending = true
        problem = nil
        Task {
            if let failed = await store.quickReply(reply, to: session) {
                problem = failed
            } else {
                text = ""
                focused = false
            }
            sending = false
        }
    }

    private func answer(_ answer: PermissionMenu.Answer) {
        sending = true
        problem = nil
        Task {
            problem = await store.answer(answer, in: session)
            if problem == nil { menu = nil }
            sending = false
        }
    }
}

extension MobileStore {
    /// Sends `text` into `session` now, on its own connection; a message
    /// when it wasn't sent. Nothing is kept to send later.
    func quickReply(_ text: String, to session: RemoteSession) async -> String? {
        #if DEBUG
        if isGallery { return nil }
        #endif
        do {
            return try await withConnection { try await $0.quickReply(text, to: session) }?.message
        } catch {
            return "Not sent: \(describeForReply(error))"
        }
    }

    func permissionMenu(in session: RemoteSession) async -> PermissionMenu? {
        #if DEBUG
        if isGallery { return PermissionMenu(question: "Do you want to proceed?") }
        #endif
        return try? await withConnection { try await $0.permissionMenu(in: session) }
    }

    /// A message when the answer wasn't given.
    func answer(_ answer: PermissionMenu.Answer, in session: RemoteSession) async -> String? {
        #if DEBUG
        if isGallery { return nil }
        #endif
        do {
            let given = try await withConnection { try await $0.answer(answer, in: session) }
            return given ? nil : "The prompt had already gone. Nothing was sent."
        } catch {
            return "Not sent: \(describeForReply(error))"
        }
    }

    private func describeForReply(_ error: Error) -> String {
        (error as? RemoteError)?.message ?? error.localizedDescription
    }
}
#endif
