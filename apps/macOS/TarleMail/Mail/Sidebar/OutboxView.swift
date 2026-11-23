import Observation
import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMStore

/// The queue of changes the app still has to send to the server, for the sidebar footer (plans/01 M5.4).
@MainActor
@Observable
final class OutboxModel {
    let session: AccountSession
    private(set) var entries: [OutboxEntry] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    init(session: AccountSession) {
        self.session = session
    }

    var waiting: [OutboxEntry] { entries.filter { $0.item.state != .failed } }
    var failed: [OutboxEntry] { entries.filter { $0.item.state == .failed } }

    func start() async {
        let changes = session.changes(of: [.outbox])
        await reload()
        for await _ in changes {
            await reload()
        }
    }

    func reload() async {
        entries = (try? await session.services.store.outbox()) ?? entries
    }

    func retry(_ id: UUID) {
        Task {
            try? await session.services.outbox.retry(id: id)
            await reload()
        }
    }

    func discard(_ id: UUID) {
        Task {
            try? await session.services.outbox.discard(id: id)
            await reload()
        }
    }

    /// One line for an entry, by what it does.
    static func describe(_ entry: OutboxEntry) -> String {
        switch entry.item.payload {
        case .send(let draft, _):
            let subject = draft.subject.isEmpty ? String(localized: "(No subject)") : draft.subject
            return String(localized: "Sending “\(subject)”")
        case .saveDraft(let draft):
            let subject = draft.subject.isEmpty ? String(localized: "(No subject)") : draft.subject
            return String(localized: "Saving draft “\(subject)”")
        case .move: return String(localized: "Moving a message")
        case .delete: return String(localized: "Deleting a message")
        case .setKeywords: return String(localized: "Updating a message")
        }
    }
}

/// The outbox button of the sidebar footer: a count while something waits, a popover with retry and discard.
struct OutboxButton: View {
    let model: OutboxModel
    @State private var isShown = false

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: model.failed.isEmpty ? "tray.and.arrow.up" : "exclamationmark.triangle.fill")
                    .foregroundStyle(model.failed.isEmpty ? Color.secondary : TMColor.danger)
                if !model.entries.isEmpty {
                    Text("\(model.entries.count)")
                        .font(.caption.monospacedDigit())
                }
            }
        }
        .buttonStyle(.borderless)
        .help("Outbox")
        .accessibilityLabel(Text("Outbox, \(model.entries.count) waiting"))
        .accessibilityIdentifier("sidebar.outbox")
        .popover(isPresented: $isShown) { OutboxPopover(model: model) }
        .task(id: model.session.id) { await model.start() }
    }
}

private struct OutboxPopover: View {
    let model: OutboxModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Outbox").font(.headline)
            if model.entries.isEmpty {
                Text("Nothing is waiting. Everything is on the server.")
                    .font(.callout)
                    .foregroundStyle(TMColor.secondaryLabel)
            } else {
                Text("\(model.waiting.count) waiting, \(model.failed.count) failed")
                    .font(.callout)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityIdentifier("outbox.summary")
                ForEach(model.entries) { entry in
                    OutboxRow(entry: entry, model: model)
                }
            }
        }
        .padding(14)
        .frame(width: 340)
        .accessibilityIdentifier("outbox.popover")
    }
}

private struct OutboxRow: View {
    @Environment(AppModel.self) private var app
    let entry: OutboxEntry
    let model: OutboxModel

    private var isOffline: Bool {
        model.session.syncStatus == .offline || app.background?.liveUpdates.isReachable == false
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: OutboxModel.describe(entry))
                    .lineLimit(2)
                switch entry.item.state {
                case .pending:
                    (isOffline ? Text("Waiting for a connection") : Text("Waiting")).foregroundStyle(TMColor.secondaryLabel)
                case .inFlight: Text("Sending…").foregroundStyle(TMColor.secondaryLabel)
                case .failed:
                    Text(verbatim: entry.lastError ?? String(localized: "It failed."))
                        .foregroundStyle(TMColor.danger)
                }
            }
            .font(.callout)
            Spacer(minLength: 4)
            if entry.item.state == .failed {
                Button("Retry") { model.retry(entry.id) }
                Button("Discard", role: .destructive) { model.discard(entry.id) }
            }
        }
        .controlSize(.small)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("outbox.item")
    }
}
