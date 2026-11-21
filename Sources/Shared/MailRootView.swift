import SwiftUI
import TarleMailKit

struct MailRootView: View {
    @EnvironmentObject private var store: MailStore
    @State private var showCompose = false
    @State private var searchText = ""

    var body: some View {
        Group {
            if store.isSignedIn { mailInterface }
            else { SignInView() }
        }
        .task { await store.restoreIfPossible() }
        .alert("Tarle Mail", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private var mailInterface: some View {
        NavigationSplitView {
            List(selection: $store.selectedMailboxID) {
                ForEach(store.folders.filter { $0.parentId == nil }) { parent in
                    Section(parent.name) {
                        ForEach(store.folders.filter { $0.parentId == parent.id }) { folder in
                            Label {
                                HStack {
                                    Text(folder.displayName)
                                    Spacer()
                                    if let unread = folder.unreadEmails, unread > 0 {
                                        Text("\(unread)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } icon: {
                                Image(systemName: symbol(for: folder.role))
                            }
                            .tag(folder.id)
                        }
                    }
                }
            }
            .navigationTitle("Postfächer")
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button("Abmelden", systemImage: "rectangle.portrait.and.arrow.right") {
                        store.signOut()
                    }
                }
            }
        } content: {
            List(store.messages, selection: $store.selectedMessageID) { message in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(message.sender)
                            .fontWeight(message.isUnread ? .bold : .regular)
                        Spacer(minLength: 8)
                        Text(dateLabel(message.receivedAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(message.subjectLine)
                        .fontWeight(message.isUnread ? .semibold : .regular)
                        .lineLimit(1)
                    Text(message.preview ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.vertical, 3)
                .tag(message.id)
                .accessibilityElement(children: .combine)
            }
            .overlay {
                if store.messages.isEmpty && !store.isBusy {
                    ContentUnavailableView("Keine Nachrichten", systemImage: "tray")
                }
            }
            .navigationTitle(store.folders.first(where: { $0.id == store.selectedMailboxID })?.displayName ?? "E-Mails")
            .searchable(text: $searchText, prompt: "Nachrichten suchen")
            .onSubmit(of: .search) { reload() }
            .refreshable { await refresh() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Neue Nachricht", systemImage: "square.and.pencil") { showCompose = true }
                        .keyboardShortcut("n", modifiers: .command)
                }
                ToolbarItem(placement: .automatic) {
                    Button("Aktualisieren", systemImage: "arrow.clockwise") { reload() }
                }
            }
        } detail: {
            if let message = store.detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(message.subjectLine).font(.title2.bold())
                        LabeledContent("Von", value: message.from?.map(\.email).joined(separator: ", ") ?? "")
                        LabeledContent("An", value: message.to?.map(\.email).joined(separator: ", ") ?? "")
                        Divider()
                        Text(message.plainText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(20)
                }
                .navigationTitle(message.subjectLine)
            } else {
                ContentUnavailableView("Nachricht auswählen", systemImage: "envelope.open")
            }
        }
        .onChange(of: store.selectedMailboxID) { _, id in
            if let id {
                searchText = ""
                Task { await store.loadMessages(in: id) }
            }
        }
        .onChange(of: store.selectedMessageID) { _, id in
            Task { await store.openMessage(id) }
        }
        .sheet(isPresented: $showCompose) {
            ComposeView().environmentObject(store)
        }
    }

    private func reload() { Task { await refresh() } }

    private func refresh() async {
        if let id = store.selectedMailboxID {
            await store.loadMessages(in: id, search: searchText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func symbol(for role: String?) -> String {
        switch role {
        case "inbox": return "tray"
        case "sent": return "paperplane"
        case "drafts": return "doc.text"
        case "archive": return "archivebox"
        case "junk": return "exclamationmark.shield"
        case "trash": return "trash"
        default: return "folder"
        }
    }

    private func dateLabel(_ raw: String?) -> String {
        guard let raw else { return "" }
        let date = ISO8601DateFormatter().date(from: raw)
        guard let date else { return String(raw.prefix(10)) }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
