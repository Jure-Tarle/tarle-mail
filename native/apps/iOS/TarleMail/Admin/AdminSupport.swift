import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI
import UIKit

// MARK: Texts

extension AdminFailure {
    /// The sentence the sheets and alerts show. The texts of the shared models are English keys of the String Catalog;
    /// the server's own texts are shown as they come.
    var message: String {
        switch self {
        case .relocked: String(localized: "The administration was locked. Unlock it again.")
        case .offline: String(localized: "There is no connection to the server.")
        case .unauthorized: String(localized: "Tarle Mail no longer accepts this sign-in. Sign in again.")
        case .forbidden: String(localized: "Your account is not allowed to do this.")
        case .notFound: String(localized: "This item does not exist any more.")
        case .conflict(let text): text ?? String(localized: "The server has something that conflicts with this.")
        case .rejected(let text): text
        case .invalid(let key): String(localized: String.LocalizationValue(key))
        case .confirmationMismatch: String(localized: "The name you typed does not match.")
        case .mxConflict: String(localized: "Other mail services' MX records exist for this domain.")
        case .session(let error): error.message
        case .failed(let text): text
        }
    }

    /// Nothing to show: the unlock sheet takes over.
    var isRelock: Bool { self == .relocked }
}

extension AdminSessionError {
    var message: String {
        switch self {
        case .totpRequired: String(localized: "This account has no authenticator code yet. Set it up in the web app first.")
        case .passkeyOnly: String(localized: "This account has no password. Use the web administration.")
        case .deviceKeyRequired: String(localized: "The administration needs a sign-in with a device key, not an app password.")
        case .adminRequired: String(localized: "Only administrators can unlock the administration.")
        case .noAdminScopes: String(localized: "Your administrator role has no user, domain or system rights.")
        case .codeMismatch: String(localized: "The code is wrong. Try again.")
        case .verificationRequired: String(localized: "Enter the code of your authenticator app.")
        case .passwordIncorrect: String(localized: "The password is wrong.")
        case .rateLimited: String(localized: "Too many attempts. Wait a moment.")
        case .invalidRequest: String(localized: "The server did not accept the request.")
        case .api(let error): AdminFailure(error).message
        }
    }
}

extension AdminActionAvailability.Reason {
    var text: LocalizedStringKey {
        switch self {
        case .needsPrimaryAdmin: "Only the primary administrator can do this."
        case .adminAccount: "Delegated administrators cannot change admin accounts."
        case .ownAccount: "You cannot do this to your own account."
        case .primaryAdminAccount: "The primary administrator cannot be deleted."
        case .deletedAccount: "The account is deleted. Restore it first."
        case .passkeyOnly: "This account has no password. Send a recovery link instead."
        case .notEditable: "You cannot change this account."
        }
    }
}

extension WebOnlyAction {
    var title: LocalizedStringKey {
        switch self {
        case .providerCredentials: "Provider Credentials (Web)"
        case .brandingEdit: "Change Branding (Web)"
        case .backupRestore: "Restore a Backup (Web)"
        case .backupDownload: "Download a Backup (Web)"
        case .primaryTransfer: "Transfer Primary Admin (Web)"
        case .adminAPIKeys: "Admin API Keys (Web)"
        case .administration: "Open the Web Administration"
        }
    }

    var identifier: String { "admin.web.\(rawValue)" }
}

// MARK: Loading states

/// The states of an admin list or detail (loading, failed, loaded) with the views the other areas use for them.
struct AdminStateView<Content: View>: View {
    let state: AdminLoadState
    let retry: @MainActor () -> Void
    @ViewBuilder var content: Content
    @Environment(AppRouter.self) private var router

    var body: some View {
        switch state {
        case .idle, .loading:
            LoadingStateView()
        case .loaded:
            content
        case .failed(let failure):
            switch failure {
            case .relocked:
                LoadingStateView()
            case .forbidden:
                PermissionDeniedView(reason: "Your account has no access to this part of the administration.")
            case .offline:
                EmptyStateView(
                    title: "You are offline", systemImage: "wifi.slash", message: "The administration needs a connection.",
                    action: StateAction("Try Again", handler: retry))
            case .unauthorized:
                EmptyStateView(
                    title: "Sign in again", systemImage: "key",
                    message: "Tarle Mail no longer accepts this sign-in.",
                    action: StateAction("Sign In…") { router.isAddingAccount = true })
            default:
                ErrorStateView(message: failure.message, retry: retry)
            }
        }
    }
}

extension View {
    /// The alert for a failed admin action. A lost token is no alert: the unlock sheet comes back.
    func adminProblemAlert(_ problem: AdminFailure?, suppressed: Bool = false, clear: @escaping () -> Void) -> some View {
        alert(
            "The action failed",
            isPresented: Binding(
                get: { problem != nil && problem?.isRelock == false && !suppressed },
                set: { if !$0 { clear() } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: problem?.message ?? "")
        }
    }
}

/// The failure shown inside a sheet or form, next to the fields.
struct AdminProblemLabel: View {
    let problem: AdminFailure?
    var identifier = "admin.problem"

    var body: some View {
        if let problem, !problem.isRelock {
            Label(problem.message, systemImage: "exclamationmark.triangle")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.danger)
                .accessibilityIdentifier(identifier)
        }
    }
}

/// A line of explanation under a field or button.
struct AdminFootnote: View {
    let text: Text
    var identifier: String?

    init(_ key: LocalizedStringKey, identifier: String? = nil) {
        text = Text(key)
        self.identifier = identifier
    }

    var body: some View {
        text
            .font(TMTypography.secondary)
            .foregroundStyle(TMColor.secondaryLabel)
            .accessibilityIdentifier(identifier ?? "admin.footnote")
    }
}

// MARK: Buttons

/// An action of the administration. When it is not available it stays visible, disabled, with the reason beneath.
struct AdminActionButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let availability: AdminActionAvailability
    let identifier: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(role: role, action: action) {
                Label(title, systemImage: symbol)
            }
            .disabled(!availability.isAvailable)
            .accessibilityIdentifier(identifier)
            if case .disabled(let reason) = availability {
                Text(reason.text)
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityIdentifier("\(identifier).reason")
            }
        }
    }
}

/// An action the apps do not offer natively: a link that opens the page of the web administration in Safari.
struct WebOnlyButton: View {
    let action: WebOnlyAction
    let workspace: AdminWorkspace

    var body: some View {
        Link(destination: workspace.webURL(action)) {
            Label(action.title, systemImage: "arrow.up.right.square")
        }
        .accessibilityIdentifier(action.identifier)
    }
}

/// Copies text to the pasteboard. A secret or a password is marked local-only and expires, so it does not land in
/// the clipboard of other devices.
struct CopyButton: View {
    let text: String
    var title: LocalizedStringKey = "Copy"
    var identifier = "admin.copy"
    var isSecret = false
    @State private var copied = false

    var body: some View {
        Button {
            if isSecret {
                UIPasteboard.general.setItems(
                    [[UIPasteboard.typeAutomatic: text]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            } else {
                UIPasteboard.general.string = text
            }
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .accessibilityIdentifier(identifier)
    }
}

// MARK: Confirmations

/// Asks to type the name of the object before something is deleted for good (plans/01 M9: every destructive action
/// names its object). The button stays disabled until the text matches exactly.
struct TypeToConfirmSheet<Extra: View>: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let expected: String
    let actionTitle: LocalizedStringKey
    let identifier: String
    let problem: AdminFailure?
    let isWorking: Bool
    let onCancel: () -> Void
    let onConfirm: (String) -> Void
    @ViewBuilder var extra: Extra
    @State private var typed = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(message)
                }
                extra
                Section {
                    TextField("Name", text: $typed, prompt: Text(verbatim: expected))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.done)
                        .onSubmit(confirm)
                        .accessibilityIdentifier("\(identifier).name")
                } footer: {
                    Text("Type “\(expected)” to confirm.")
                }
                if problem != nil {
                    Section { AdminProblemLabel(problem: problem, identifier: "\(identifier).problem") }
                }
                Section {
                    Button(actionTitle, role: .destructive, action: confirm)
                        .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines) != expected || isWorking)
                        .accessibilityIdentifier("\(identifier).confirm")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: onCancel)
                        .accessibilityIdentifier("\(identifier).cancel")
                }
            }
        }
        .presentationDetents([.large])
    }

    private func confirm() {
        guard typed.trimmingCharacters(in: .whitespacesAndNewlines) == expected, !isWorking else { return }
        onConfirm(typed)
    }
}

extension TypeToConfirmSheet where Extra == EmptyView {
    init(
        title: LocalizedStringKey, message: LocalizedStringKey, expected: String, actionTitle: LocalizedStringKey,
        identifier: String, problem: AdminFailure?, isWorking: Bool, onCancel: @escaping () -> Void,
        onConfirm: @escaping (String) -> Void
    ) {
        self.init(
            title: title, message: message, expected: expected, actionTitle: actionTitle, identifier: identifier, problem: problem,
            isWorking: isWorking, onCancel: onCancel, onConfirm: onConfirm, extra: { EmptyView() })
    }
}

/// A password field with a generator: the generated password is shown so the admin can pass it on.
struct GeneratedPasswordField: View {
    let title: LocalizedStringKey
    @Binding var password: String
    let identifier: String
    @State private var isRevealed = false

    var body: some View {
        Group {
            if isRevealed {
                TextField(title, text: $password)
                    .font(.body.monospaced())
            } else {
                SecureField(title, text: $password)
            }
        }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .accessibilityIdentifier(identifier)
        Button(isRevealed ? "Hide Password" : "Show Password", systemImage: isRevealed ? "eye.slash" : "eye") { isRevealed.toggle() }
            .accessibilityIdentifier("\(identifier).reveal")
        Button("Generate Password", systemImage: "wand.and.stars") {
            password = UsersAdminModel.generatePassword()
            isRevealed = true
        }
        .accessibilityIdentifier("\(identifier).generate")
        if !password.isEmpty {
            CopyButton(text: password, title: "Copy Password", identifier: "\(identifier).copy", isSecret: true)
        }
    }
}

// MARK: Small views

/// The traffic light of a domain: colour and a word, so it does not rely on colour alone.
struct DomainLightView: View {
    let light: DomainsAdminModel.Light

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(color)
        }
        .labelStyle(.titleAndIcon)
    }

    private var symbol: String {
        switch light {
        case .ok: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }

    private var color: Color {
        switch light {
        case .ok: .green
        case .warning: TMColor.warning
        case .problem: TMColor.danger
        case .unknown: TMColor.secondaryLabel
        }
    }

    private var text: LocalizedStringKey {
        switch light {
        case .ok: "DNS is fine"
        case .warning: "Needs attention"
        case .problem: "Problem"
        case .unknown: "Not checked"
        }
    }
}

extension Date {
    var adminDateTime: Text { Text(self, format: .dateTime.day().month(.abbreviated).year().hour().minute()) }
}

extension Double {
    /// Gigabytes as the limit fields show them: no trailing zeros.
    var gigabyteText: String { formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }
}

/// Parses a limit field: empty is "follow the default" (nil), a number is the limit, anything else is invalid.
enum LimitField {
    case empty
    case value(Double)
    case invalid

    init(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self = .empty
        } else if let value = Double(trimmed.replacingOccurrences(of: ",", with: ".")), value >= 0, value.isFinite {
            self = .value(value)
        } else {
            self = .invalid
        }
    }

    var isValid: Bool {
        if case .invalid = self { false } else { true }
    }
}

enum AdminCountdown {
    /// `H:MM:SS` for the toolbar.
    static func text(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
    }

    static func spoken(_ seconds: TimeInterval) -> String {
        Duration.seconds(Int(seconds)).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }
}
