import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// Loading, error, offline and no-permission states around the content of a settings pane, and the alert for a save
/// the server refused. Every server-backed pane of the Settings window uses it, so each one has the same states.
struct LoadablePane<Value, Content: View>: View {
    let model: Loadable<Value>
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                LoadingStateView()
            case .failed(let failure):
                FailureStateView(failure: failure) { Task { await model.load() } }
            case .loaded:
                if let value = model.value { content(value) }
            }
        }
        .task { await model.load() }
        .alert(
            "The change could not be saved",
            isPresented: Binding(get: { model.saveFailure != nil }, set: { if !$0 { model.dismissSaveFailure() } })
        ) {
            Button("OK", role: .cancel) { model.dismissSaveFailure() }
        } message: {
            Text(verbatim: model.saveFailure?.message ?? "")
        }
    }
}

/// A failed load as a state of its own: offline, 401, 403 and the rest each read differently.
struct FailureStateView: View {
    let failure: LoadFailure
    var retry: (@MainActor () -> Void)?

    var body: some View {
        switch failure {
        case .offline:
            EmptyStateView(
                title: "You are offline", systemImage: "wifi.slash", message: "This is shown when the connection is back.",
                action: retry.map { StateAction("Try Again", handler: $0) })
        case .unauthorized:
            EmptyStateView(
                title: "Sign in again", systemImage: "key", message: "Tarle Mail no longer accepts this sign-in. Sign in again under Accounts.")
        case .forbidden:
            PermissionDeniedView(reason: "Your account has no access to this.")
        case .notFound, .failed:
            ErrorStateView(message: failure.message, retry: retry)
        }
    }
}

/// The mailboxes of the profile with a picker, for the settings of one mailbox. Changing them needs full access to the
/// mailbox: others see the values and a note, and the server's 404 is never the first thing they meet.
struct MailboxPane<Content: View>: View {
    let session: AccountSession
    @ViewBuilder let content: (MailboxInfo) -> Content
    @State private var selectedID: String?

    private var mailboxes: [MailboxInfo] {
        (session.profile?.mailboxes ?? []).sorted { ($0.isPrimary ? 0 : 1, $0.address) < ($1.isPrimary ? 0 : 1, $1.address) }.map(MailboxInfo.init)
    }

    var body: some View {
        Group {
            if session.profile != nil {
                let mailboxes = mailboxes
                if mailboxes.isEmpty {
                    EmptyStateView(title: "No mailboxes", systemImage: "tray", message: "This account has no mailbox yet.")
                } else {
                    let selected = mailboxes.first { $0.id == selectedID } ?? mailboxes[0]
                    VStack(spacing: 0) {
                        if mailboxes.count > 1 {
                            Picker("Mailbox", selection: Binding(get: { selected.id }, set: { selectedID = $0 })) {
                                ForEach(mailboxes, id: \.id) { mailbox in
                                    Text(verbatim: mailbox.name).tag(mailbox.id)
                                }
                            }
                            .padding([.horizontal, .top], 20)
                            .accessibilityIdentifier("settings.mailbox")
                        }
                        content(selected)
                            .id(selected.id)
                    }
                }
            } else if let failure = session.profileFailure {
                FailureStateView(failure: failure) { Task { await session.refreshProfile() } }
            } else {
                LoadingStateView()
            }
        }
        .task { if session.profile == nil { await session.refreshProfile() } }
    }
}

struct ReadOnlyNote: View {
    var body: some View {
        Label("You can read this, but only people with full access to the mailbox can change it.", systemImage: "lock")
            .font(.footnote)
            .foregroundStyle(TMColor.secondaryLabel)
            .accessibilityIdentifier("settings.readOnly")
    }
}

/// "Saved" for a moment after a change went through.
struct SavedBadge: View {
    let count: Int
    @State private var isVisible = false

    var body: some View {
        Label("Saved", systemImage: "checkmark.circle.fill")
            .font(.footnote)
            .foregroundStyle(.green)
            .opacity(isVisible ? 1 : 0)
            .onChange(of: count) { _, _ in
                isVisible = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    isVisible = false
                }
            }
            .accessibilityHidden(!isVisible)
            .accessibilityIdentifier("settings.saved")
    }
}
