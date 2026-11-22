import SwiftUI
import TMAuth
import TMDesign
import TMFeatures
import TMModel
import TMNetworking

/// The accounts tab (plans/01 M2.2): name, server, kind of key, scopes, and sign out.
struct AccountsSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: AccountID?
    @State private var isAdding = false
    @State private var confirmsSignOut = false
    @State private var outcomeNotice: SignOutNotice?

    private var accounts: AccountsModel { app.accounts }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                List(accounts.accounts, selection: $selection) { row in
                    VStack(alignment: .leading) {
                        Text(verbatim: row.displayName ?? row.email)
                        Text(verbatim: row.email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(row.id)
                    .accessibilityIdentifier("settings.account.\(row.id.rawValue)")
                }
                .frame(width: 190)
                .overlay {
                    if accounts.accounts.isEmpty {
                        Text("No accounts")
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Add Account…", systemImage: "plus") { isAdding = true }
                    .accessibilityIdentifier("settings.addAccount")
            }
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { selection = selection ?? accounts.accounts.first?.id }
        .onChange(of: accounts.accounts.map(\.id)) { _, ids in
            if selection == nil || !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
        .sheet(isPresented: $isAdding) {
            OnboardingView(
                model: app.accounts,
                onDone: {
                    isAdding = false
                    app.accounts.beginAddAccount()
                },
                onCancel: {
                    isAdding = false
                    app.accounts.cancelOnboarding()
                })
        }
        .alert(
            outcomeNotice?.title ?? "",
            isPresented: Binding(get: { outcomeNotice != nil }, set: { if !$0 { outcomeNotice = nil } }),
            presenting: outcomeNotice
        ) { _ in
            Button("OK") {}
        } message: { notice in
            Text(notice.message)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let row = accounts.accounts.first(where: { $0.id == selection }) {
            VStack(alignment: .leading, spacing: 14) {
                if row.needsSignIn {
                    HStack {
                        Label("The server no longer accepts this sign-in.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(TMColor.warning)
                        Spacer()
                        Button("Sign In Again") { isAdding = true }
                            .accessibilityIdentifier("settings.signInAgain")
                    }
                    .padding(10)
                    .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 8))
                }
                Form {
                    LabeledContent("Name") { Text(verbatim: row.displayName ?? row.email) }
                    LabeledContent("E-mail") { Text(verbatim: row.email) }
                    LabeledContent("Server") { Text(verbatim: row.server.host() ?? row.server.absoluteString) }
                    LabeledContent("Key") { Text(keyKindText(row.keyKind)) }
                    LabeledContent("Permissions") {
                        Text(verbatim: row.scopes.joined(separator: ", "))
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("settings.scopes")
                    }
                }
                .formStyle(.grouped)
                if row.features.isMailOnly {
                    Label("Only mail is available with an app password.", systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.mailOnlyNote")
                }
                if let failure = accounts.removeFailure {
                    Label(failure.message, systemImage: "xmark.octagon")
                        .foregroundStyle(TMColor.danger)
                }
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button("Sign Out…", role: .destructive) { confirmsSignOut = true }
                        .accessibilityIdentifier("settings.signOut")
                }
            }
            .confirmationDialog(
                "Sign out of \(row.email)?", isPresented: $confirmsSignOut, titleVisibility: .visible
            ) {
                Button("Sign Out", role: .destructive) { signOut(row.id) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(row.keyKind == .device
                    ? "The key of this Mac is revoked on the server, and the mail saved on this Mac is deleted."
                    : "The app password is removed from this Mac and the mail saved here is deleted. Revoke the app password in the settings of Tarle Mail on the web.")
            }
        } else {
            EmptyStateView(
                title: "No account selected", systemImage: "person.crop.circle",
                message: "Add an account to read your mail.")
        }
    }

    private func keyKindText(_ kind: KeyKind) -> LocalizedStringKey {
        switch kind {
        case .device: "Device key"
        case .legacy: "App password"
        }
    }

    private func signOut(_ id: AccountID) {
        Task {
            guard let outcome = await accounts.remove(id) else { return }
            outcomeNotice = SignOutNotice(outcome)
        }
    }
}

/// What the user still has to know after signing out.
private struct SignOutNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String

    init?(_ outcome: SignOutOutcome) {
        switch outcome {
        case .revokeAppPasswordInWeb:
            title = String(localized: "Revoke the app password")
            message = String(localized: "The app password is removed from this Mac. To end its access, revoke it in the settings of Tarle Mail on the web.")
        case .serverRevokeFailed:
            title = String(localized: "The key could not be revoked")
            message = String(localized: "This Mac is signed out, but the server did not confirm that the key was revoked. Revoke this device in the settings of Tarle Mail on the web.")
        case .revokedOnServer, .keyAlreadyInvalid, .noCredential:
            return nil
        }
    }
}
