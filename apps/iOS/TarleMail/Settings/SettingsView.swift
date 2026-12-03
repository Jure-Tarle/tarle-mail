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
                if let session = environment.activeSession { mailSettingsSections(session) }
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

    // MARK: Mail settings (plans/02 I6.7)

    /// The sections of the active account. A screen that needs a scope the key lacks is not linked at all: an app
    /// password has no `settings` and no `mail:extras`, so it keeps the local screens and the web links only.
    @ViewBuilder
    private func mailSettingsSections(_ session: AccountSession) -> some View {
        let features = session.features
        Section {
            NavigationLink("General") { GeneralSettingsView(session: session) }
                .accessibilityIdentifier("settings-general")
            NavigationLink("Reading") { ReadingSettingsView(session: session) }
                .accessibilityIdentifier("settings-reading")
            NavigationLink("Compose") { ComposeSettingsView(session: session) }
                .accessibilityIdentifier("settings-compose")
            NavigationLink("Swipe Actions") { SwipeSettingsView(session: session) }
                .accessibilityIdentifier("settings-swipes")
        } header: {
            Text("Mail")
        }
        if features.settings {
            Section {
                NavigationLink("Signatures") {
                    MailboxChooser(session: session, title: "Signatures", footer: "Each mailbox has its own signature.") {
                        SignatureSettingsScreen(session: session, mailbox: $0)
                    }
                }
                .accessibilityIdentifier("settings-signatures")
                NavigationLink("Auto-Reply") {
                    MailboxChooser(session: session, title: "Auto-Reply", footer: "Each mailbox answers on its own.") {
                        AutoReplySettingsScreen(session: session, mailbox: $0)
                    }
                }
                .accessibilityIdentifier("settings-autoreply")
                NavigationLink("Rules") {
                    MailboxChooser(session: session, title: "Rules", footer: "Rules sort the mail of one mailbox when it arrives.") {
                        RoutingRulesScreen(session: session, mailbox: $0)
                    }
                }
                .accessibilityIdentifier("settings-rules")
                if features.agent {
                    NavigationLink("Assistant") {
                        MailboxChooser(session: session, title: "Assistant", footer: "Each mailbox has its own assistant settings.") {
                            AssistantSettingsScreen(session: session, mailbox: $0)
                        }
                    }
                    .accessibilityIdentifier("settings-assistant")
                }
            } header: {
                Text("Mailboxes")
            }
            Section {
                NavigationLink("Forwarding") { ForwardingSettingsView(session: session) }
                    .accessibilityIdentifier("settings-forwarding")
                NavigationLink("Spam") { SpamSettingsView(session: session) }
                    .accessibilityIdentifier("settings-spam")
                NavigationLink("Trash") { TrashSettingsView(session: session) }
                    .accessibilityIdentifier("settings-trash")
                NavigationLink("Devices") { DevicesSettingsView(session: session) }
                    .accessibilityIdentifier("settings-devices")
            } header: {
                Text("Account")
            }
        }
        Section {
            NavigationLink("Security") { SecuritySettingsView(session: session) }
                .accessibilityIdentifier("settings-security")
        }
        deviceSection(session)
    }

    /// What belongs to this device and works without any scope: notifications, the offline cache and the outbox.
    @ViewBuilder
    private func deviceSection(_ session: AccountSession) -> some View {
        Section {
            NavigationLink("Notifications") { NotificationSettingsView(session: session) }
                .accessibilityIdentifier("settings-notifications")
            NavigationLink("Storage") { StorageSettingsView(session: session) }
                .accessibilityIdentifier("settings-storage")
            NavigationLink("Outbox") { OutboxSettingsView(session: session) }
                .accessibilityIdentifier("settings-outbox")
        } header: {
            Text("This Device")
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTesting") {
            Section {
                Button("Go Offline (Test)") {
                    UITestNetwork.setDown(true)
                    Task { await session.refresh() }
                }
                .accessibilityIdentifier("ui-go-offline")
                Button("Go Online (Test)") {
                    UITestNetwork.setDown(false)
                    Task { await session.refresh() }
                }
                .accessibilityIdentifier("ui-go-online")
            }
        }
        #endif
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
