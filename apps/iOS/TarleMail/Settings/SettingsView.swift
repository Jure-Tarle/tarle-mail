import SwiftUI
import TMAuth
import TMDesign
import TMFeatures
import TMModel

/// The settings sheet behind the account button: accounts with their scopes and key kind, sign-out, app lock.
struct SettingsView: View {
    let accountsModel: AccountsModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(AppLock.self) private var lock
    @Environment(\.dismiss) private var dismiss
    @State private var signingOut: AccountsModel.Row?
    @State private var outcomeMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                accountsSection
                Section {
                    Button {
                        dismiss()
                        router.isAddingAccount = true
                        accountsModel.beginAddAccount()
                    } label: {
                        Label("Add Account", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("add-account")
                }
                lockSection
                if let failure = accountsModel.removeFailure {
                    Section {
                        Label(failure.userMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(TMColor.danger)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settings-done")
                }
            }
            .confirmationDialog(
                "Sign out of this account?", isPresented: Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }),
                titleVisibility: .visible, presenting: signingOut
            ) { row in
                Button("Sign Out", role: .destructive) { signOut(row) }
                    .accessibilityIdentifier("confirm-sign-out")
            } message: { row in
                Text(
                    row.keyKind == .device
                        ? "This device's key is revoked on the server. Mail saved on this device is removed."
                        : "Mail saved on this device is removed. The app password stays valid until you delete it in the web app.")
            }
            .alert(
                "Signed Out", isPresented: Binding(get: { outcomeMessage != nil }, set: { if !$0 { outcomeMessage = nil } })
            ) {
                Button("OK") { outcomeMessage = nil }
            } message: {
                Text(verbatim: outcomeMessage ?? "")
            }
        }
        .accessibilityIdentifier("settings")
    }

    // MARK: Accounts

    private var accountsSection: some View {
        Section("Accounts") {
            ForEach(accountsModel.accounts) { row in
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        environment.activeAccountID = row.id
                        router.selection = nil
                        router.emailID = nil
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: row.displayName ?? row.email)
                                    .font(TMTypography.body.weight(.semibold))
                                Text(verbatim: row.email)
                                    .font(TMTypography.secondary)
                                    .foregroundStyle(TMColor.secondaryLabel)
                            }
                            Spacer()
                            if row.id == environment.activeSession?.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(TMColor.accent)
                                    .accessibilityLabel("Active account")
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    LabeledContent("Server", value: row.server.host() ?? row.server.absoluteString)
                    LabeledContent("Key") {
                        Text(row.keyKind == .device ? "Device key" : "App password")
                            .accessibilityIdentifier("key-kind-\(row.id.rawValue)")
                    }
                    LabeledContent("Access") {
                        Text(verbatim: row.scopes.joined(separator: ", "))
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityIdentifier("scopes-\(row.id.rawValue)")
                    if row.keyKind == .legacy {
                        Text("Mail only. Drive, contacts, administration and the Tarle Mail extras need a normal sign-in.")
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                    }
                    if row.needsSignIn {
                        Label("Sign in again", systemImage: "exclamationmark.triangle.fill")
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.warning)
                    }
                    Button("Sign Out", role: .destructive) { signingOut = row }
                        .accessibilityIdentifier("sign-out-\(row.id.rawValue)")
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func signOut(_ row: AccountsModel.Row) {
        Task {
            guard let outcome = await accountsModel.remove(row.id) else { return }
            switch outcome {
            case .revokedOnServer, .keyAlreadyInvalid, .noCredential:
                break
            case .serverRevokeFailed:
                outcomeMessage = String(
                    localized: "The server could not be reached, so this device's key is still valid there. Remove it under Settings, Devices in the web app.")
            case .revokeAppPasswordInWeb:
                outcomeMessage = String(
                    localized: "Delete the app password in the web app too, so it can no longer be used.")
            }
        }
    }

    // MARK: Lock

    private var lockSection: some View {
        Section {
            Toggle(
                "Lock with Face ID",
                isOn: Binding(get: { lock.isEnabled }, set: { value in Task { await lock.setEnabled(value) } })
            )
            .disabled(!lock.isAvailable)
            .accessibilityIdentifier("lock-toggle")
            if lock.isEnabled {
                @Bindable var lock = lock
                Picker("Lock", selection: $lock.timeout) {
                    ForEach(AppLock.Timeout.allCases) { timeout in
                        Text(timeout.title).tag(timeout)
                    }
                }
            }
        } header: {
            Text("Security")
        } footer: {
            Text(
                lock.isAvailable
                    ? "Tarle Mail asks for Face ID, Touch ID or your passcode when you open it, and hides its content in the app switcher."
                    : "Set a passcode on this device to use the app lock.")
        }
    }
}
