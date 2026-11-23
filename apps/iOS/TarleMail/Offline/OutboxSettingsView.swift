import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMStore

/// What the outbox holds, for the Settings sheet (plans/02 I7.1): changes and messages that wait for a connection, one that
/// is on its way, and those the server refused, with Retry and Discard for the refused ones.
struct OutboxRow: Identifiable, Equatable {
    enum Status: Equatable {
        case waiting, sending, failed(String?)
    }

    let id: UUID
    let title: String
    let status: Status

    /// `subject` is the subject of the message the change is about, when the cache still knows it.
    static func make(_ entry: OutboxEntry, subject: String?) -> OutboxRow {
        let name = subject.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "(No subject)")
        let title: String
        switch entry.item.payload {
        case .setKeywords(_, let add, let remove):
            if add.contains(.seen) {
                title = String(localized: "Mark as read: \(name)")
            } else if remove.contains(.seen) {
                title = String(localized: "Mark as unread: \(name)")
            } else if add.contains(.flagged) || remove.contains(.flagged) {
                title = String(localized: "Flag: \(name)")
            } else {
                title = String(localized: "Update: \(name)")
            }
        case .move:
            title = String(localized: "Move: \(name)")
        case .delete:
            title = String(localized: "Delete: \(name)")
        case .saveDraft(let draft):
            title = String(localized: "Save draft: \(draft.subject.isEmpty ? String(localized: "(No subject)") : draft.subject)")
        case .send(let draft, _):
            title = String(localized: "Send: \(draft.subject.isEmpty ? String(localized: "(No subject)") : draft.subject)")
        }
        let status: Status =
            switch entry.item.state {
            case .pending: .waiting
            case .inFlight: .sending
            case .failed: .failed(entry.lastError)
            }
        return OutboxRow(id: entry.id, title: title, status: status)
    }
}

struct OutboxSettingsView: View {
    let session: AccountSession
    @State private var rows: [OutboxRow] = []
    @State private var isLoaded = false

    var body: some View {
        Form {
            if rows.isEmpty {
                Section {
                    Text(isLoaded ? "Nothing is waiting." : "Loading…")
                        .foregroundStyle(TMColor.secondaryLabel)
                        .accessibilityIdentifier("outbox-empty")
                } footer: {
                    Text("Changes you make without a connection wait here until they reach the server.")
                }
            } else {
                Section {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: row.title)
                                .lineLimit(2)
                            statusLine(row.status)
                            if case .failed = row.status {
                                HStack {
                                    Button("Retry") { Task { await retry(row) } }
                                        .accessibilityIdentifier("outbox-row-retry-\(row.id)")
                                    Button("Discard", role: .destructive) { Task { await discard(row) } }
                                        .accessibilityIdentifier("outbox-row-discard-\(row.id)")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("outbox-row-\(row.id)")
                    }
                } footer: {
                    Text("Waiting items are sent when the connection is back.")
                }
            }
        }
        .navigationTitle("Outbox")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await reload()
            for await _ in session.changes(of: [.outbox]) { await reload() }
        }
    }

    @ViewBuilder
    private func statusLine(_ status: OutboxRow.Status) -> some View {
        switch status {
        case .waiting:
            Label("Waiting", systemImage: "clock")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
        case .sending:
            Label("Sending…", systemImage: "arrow.up.circle")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
        case .failed(let reason):
            Label(reason.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Could not be sent."), systemImage: "exclamationmark.triangle.fill")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.danger)
        }
    }

    private func reload() async {
        let store = session.services.store
        guard let entries = try? await store.outbox(states: nil) else { return }
        var result: [OutboxRow] = []
        for entry in entries {
            var subject: String?
            switch entry.item.payload {
            case .setKeywords(let emailId, _, _), .move(let emailId, _, _), .delete(let emailId):
                subject = (try? await store.email(id: emailId))?.subject
            case .saveDraft, .send:
                break
            }
            result.append(OutboxRow.make(entry, subject: subject))
        }
        rows = result
        isLoaded = true
    }

    private func retry(_ row: OutboxRow) async {
        try? await session.services.outbox.retry(id: row.id)
    }

    private func discard(_ row: OutboxRow) async {
        try? await session.services.outbox.discard(id: row.id)
        session.notifyChanged()
    }
}
