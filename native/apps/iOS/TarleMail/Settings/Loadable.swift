import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// Loading, error, offline and no-permission states around the content of a settings screen.
struct LoadablePane<Value, Content: View>: View {
    let model: Loadable<Value>
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                LoadingStateView()
            case .failed(let failure):
                LoadFailureView(failure: failure) { Task { await model.load() } }
            case .loaded:
                if let value = model.value { content(value) }
            }
        }
        .task { await model.load() }
        .alert(
            "Could not save",
            isPresented: Binding(get: { model.saveFailure != nil }, set: { if !$0 { model.dismissSaveFailure() } })
        ) {
            Button("OK") { model.dismissSaveFailure() }
        } message: {
            Text(verbatim: model.saveFailure?.userMessage ?? "")
        }
    }
}

/// The Tarle Mail mailboxes of the account as the profile lists them, for the per-mailbox settings.
struct MailboxChooser<Destination: View>: View {
    let session: AccountSession
    let title: LocalizedStringKey
    let footer: LocalizedStringKey?
    @ViewBuilder let destination: (MailboxInfo) -> Destination

    var body: some View {
        Group {
            if let profile = session.profile {
                List {
                    Section {
                        ForEach(profile.mailboxes) { mailbox in
                            NavigationLink {
                                destination(MailboxInfo(mailbox))
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(verbatim: mailbox.displayName ?? mailbox.address)
                                    Text(verbatim: mailbox.address)
                                        .font(TMTypography.secondary)
                                        .foregroundStyle(TMColor.secondaryLabel)
                                }
                            }
                            .accessibilityIdentifier("settings-mailbox-\(mailbox.id)")
                        }
                    } footer: {
                        if let footer { Text(footer) }
                    }
                }
            } else if let failure = session.profileFailure {
                LoadFailureView(failure: failure) { Task { await session.refreshProfile() } }
            } else {
                LoadingStateView()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { if session.profile == nil { await session.refreshProfile() } }
    }
}
