import Observation
import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// One value of the server that a settings screen shows and changes: it loads, keeps the answer of every save, and
/// remembers why the last save failed. The screens of the settings share it so each one has the same states.
@MainActor
@Observable
final class Loadable<Value> {
    enum State: Equatable {
        case loading
        case loaded
        case failed(LoadFailure)
    }

    private(set) var state: State = .loading
    var value: Value?
    private(set) var saveFailure: LoadFailure?
    private(set) var isSaving = false
    @ObservationIgnored private let loader: @MainActor () async throws -> Value

    init(_ loader: @escaping @MainActor () async throws -> Value) {
        self.loader = loader
    }

    func load() async {
        if value == nil { state = .loading }
        do {
            value = try await loader()
            state = .loaded
        } catch {
            if value == nil { state = .failed(LoadFailure(error)) } else { saveFailure = LoadFailure(error) }
        }
    }

    /// Runs `work` and keeps what it returns as the new value. Returns whether it worked.
    @discardableResult
    func save(_ work: @MainActor () async throws -> Value) async -> Bool {
        isSaving = true
        saveFailure = nil
        defer { isSaving = false }
        do {
            value = try await work()
            return true
        } catch {
            saveFailure = LoadFailure(error)
            return false
        }
    }

    func dismissSaveFailure() {
        saveFailure = nil
    }
}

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

/// What the per-mailbox screens need of a mailbox of the profile.
struct MailboxInfo: Hashable {
    let id: String
    let address: String
    let name: String
    let canManage: Bool

    init(_ mailbox: MeProfileMailbox) {
        id = mailbox.id
        address = mailbox.address
        name = mailbox.displayName ?? mailbox.address
        canManage = mailbox.permission.canManage
    }
}

typealias MeProfileMailbox = MeProfile.Mailbox
