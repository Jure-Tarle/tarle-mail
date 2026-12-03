import SwiftUI
import TMDesign
import TMFeatures

/// Sign-in in steps (plans/01 M2.1): server, e-mail and password, code, or an app password. The steps and the errors
/// come from `AccountsModel`; this view only shows them. Return runs the default button of the step. Passwords and
/// codes live in this view only until the step ends.
struct OnboardingView: View {
    let model: AccountsModel
    var onDone: () -> Void
    var onCancel: (() -> Void)?

    @State private var email = ""
    @State private var server = ""
    @State private var password = ""
    @State private var code = ""
    @State private var appPassword = ""
    @FocusState private var focused: Field?

    private enum Field: Hashable {
        case email, server, password, code, appPassword
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            stepContent
            if let problem = model.problem {
                ProblemView(problem: problem, countdown: model.retryCountdown)
                if problem == .invalidCredentials, case .credentials = model.step {
                    passkeyHint
                }
            }
            buttons
        }
        .padding(28)
        .frame(width: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(model.isBusy)
        .onChange(of: model.step) { _, step in
            password = ""
            code = ""
            appPassword = ""
            if case .finished = step { onDone() }
            focused = Self.initialFocus(for: step)
        }
        .onAppear { focused = Self.initialFocus(for: model.step) }
        .onDisappear {
            password = ""
            code = ""
            appPassword = ""
        }
        .accessibilityIdentifier("onboarding")
    }

    // MARK: Steps

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "envelope.badge.shield.half.filled")
                .font(.largeTitle)
                .foregroundStyle(TMColor.accent)
                .accessibilityHidden(true)
            Text(title)
                .font(TMTypography.screenTitle)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .foregroundStyle(TMColor.secondaryLabel)
        }
    }

    private var title: LocalizedStringKey {
        switch model.step {
        case .server, .finished: "Welcome to Tarle Mail"
        case .credentials: "Sign In"
        case .code: "Second Factor"
        case .appPassword: "App Password"
        }
    }

    private var subtitle: LocalizedStringKey {
        switch model.step {
        case .server, .finished: "Connect this Mac to your Tarle Mail server."
        case .credentials(let server): "Server: \(server.host() ?? server.absoluteString)"
        case .code: "Enter the 6-digit code of your authenticator app, or a recovery code."
        case .appPassword: "With an app password, only mail is available."
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch model.step {
        case .server, .finished:
            serverStep
        case .credentials:
            credentialsStep
        case .code:
            codeStep
        case .appPassword(let server):
            appPasswordStep(server: server)
        }
    }

    private var serverStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("E-mail address (optional)", text: $email, prompt: Text("you@example.com"))
                .textContentType(.emailAddress)
                .focused($focused, equals: .email)
                .accessibilityIdentifier("onboarding.email.suggest")
            TextField("Server", text: $server, prompt: Text("mail.example.com"))
                .focused($focused, equals: .server)
                .onSubmit { Task { await model.submitServer(server) } }
                .accessibilityIdentifier("onboarding.server")
            let suggestions = model.serverSuggestions(forEmail: email)
            if !suggestions.isEmpty {
                HStack(spacing: 8) {
                    Text("Suggestions:")
                        .foregroundStyle(TMColor.secondaryLabel)
                    ForEach(suggestions, id: \.self) { url in
                        Button(url.host() ?? url.absoluteString) { server = url.host() ?? url.absoluteString }
                            .buttonStyle(.link)
                    }
                }
                .font(TMTypography.secondary)
            }
        }
    }

    private var credentialsStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("E-mail address", text: $email)
                .textContentType(.username)
                .focused($focused, equals: .email)
                .accessibilityIdentifier("onboarding.email")
            SecureField("Password", text: $password)
                .textContentType(.password)
                .focused($focused, equals: .password)
                .onSubmit(submitCredentials)
                .accessibilityIdentifier("onboarding.password")
            Text("This Mac signs in as “\(Host.current().localizedName ?? "Mac")”. You can sign it out later in the settings.")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
        }
    }

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Without a username field on this step, AutoFill takes the code field for the username and fills the
            // e-mail address in; with it, Passwords offers the verification code it keeps for this account.
            TextField("Account", text: .constant(email))
                .textContentType(.username)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityIdentifier("onboarding.account")
            TextField("Code", text: $code)
                .textContentType(.oneTimeCode)
                .focused($focused, equals: .code)
                .onSubmit(submitCode)
                .accessibilityIdentifier("onboarding.code")
        }
    }

    private func appPasswordStep(server: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.isPasskeyOnly {
                Label("This account signs in with a passkey. A passkey cannot be used in this app, so create an app password.", systemImage: "person.badge.key")
                    .accessibilityIdentifier("onboarding.passkeyExplanation")
            }
            Text("Create an app password in the settings of Tarle Mail on the web, then enter it here.")
                .foregroundStyle(TMColor.secondaryLabel)
            Link("Create an app password in Tarle Mail", destination: server.appending(path: "settings/app-passwords"))
                .accessibilityIdentifier("onboarding.appPasswordLink")
            SecureField("App password", text: $appPassword)
                .focused($focused, equals: .appPassword)
                .onSubmit(submitAppPassword)
                .accessibilityIdentifier("onboarding.appPassword")
        }
    }

    /// Passkey-only accounts are answered with the same 401 as a wrong password, so every refusal names this way out.
    private var passkeyHint: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Does your account only use passkeys? Then sign in with an app password.")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
            Button("Use App Password") { model.chooseAppPassword() }
                .buttonStyle(.link)
                .accessibilityIdentifier("onboarding.useAppPassword")
        }
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack {
            if model.isBusy {
                ProgressView().controlSize(.small)
            }
            Spacer()
            if let onCancel {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("onboarding.cancel")
            }
            switch model.step {
            case .server, .finished:
                primary("Continue", enabled: !server.trimmed.isEmpty) { Task { await model.submitServer(server) } }
            case .credentials:
                Button("Back") { model.beginAddAccount() }
                    .accessibilityIdentifier("onboarding.back")
                Button("Use App Password") { model.chooseAppPassword() }
                    .accessibilityIdentifier("onboarding.useAppPasswordButton")
                primary("Sign In", enabled: !email.trimmed.isEmpty && !password.isEmpty, action: submitCredentials)
            case .code:
                Button("Back") { model.beginAddAccount() }
                    .accessibilityIdentifier("onboarding.back")
                primary("Verify", enabled: !code.trimmed.isEmpty, action: submitCode)
            case .appPassword:
                Button("Back") { model.beginAddAccount() }
                    .accessibilityIdentifier("onboarding.back")
                primary("Sign In", enabled: !appPassword.trimmed.isEmpty, action: submitAppPassword)
            }
        }
    }

    private func primary(_ title: LocalizedStringKey, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .disabled(!enabled || !model.canSubmit)
            .accessibilityIdentifier("onboarding.primary")
    }

    private func submitCredentials() {
        guard !email.trimmed.isEmpty, !password.isEmpty else { return }
        Task { await model.submitCredentials(email: email.trimmed, password: password) }
    }

    private func submitCode() {
        guard !code.trimmed.isEmpty else { return }
        Task { await model.submitCode(code) }
    }

    private func submitAppPassword() {
        guard !appPassword.trimmed.isEmpty else { return }
        Task { await model.submitAppPassword(appPassword) }
    }

    private static func initialFocus(for step: OnboardingStep) -> Field? {
        switch step {
        case .server, .finished: .server
        case .credentials: .email
        case .code: .code
        case .appPassword: .appPassword
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The message for each `OnboardingProblem` (plans/01 M2.1: one visible state per branch of the sign-in contract).
private struct ProblemView: View {
    let problem: OnboardingProblem
    let countdown: Int?

    var body: some View {
        Label {
            Text(verbatim: text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(TMColor.warning)
        }
        .font(TMTypography.banner)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding.problem")
    }

    private var text: String {
        switch problem {
        case .invalidServerAddress:
            String(localized: "This is not a valid server address. Enter something like mail.example.com.")
        case .insecureServer:
            String(localized: "This server uses http. Keys are only sent over https, so this address is refused.")
        case .notTarleMail:
            String(localized: "This server does not answer like Tarle Mail. Check the address.")
        case .unreachable:
            String(localized: "The server cannot be reached. Check the address and your connection.")
        case .invalidCredentials:
            String(localized: "The e-mail address or the password is wrong.")
        case .codeMismatch:
            String(localized: "The code does not match. Try the next code of your authenticator app, or a recovery code.")
        case .challengeExpired:
            String(localized: "The sign-in took too long. Enter your password again.")
        case .accountDisabled:
            String(localized: "This account is disabled. Ask the administrator of your server.")
        case .passkeyOnly:
            String(localized: "This account signs in with a passkey, which this app cannot use. Create an app password instead.")
        case .missingJmapScope:
            String(localized: "This app password cannot read mail. Create one with mail access.")
        case .rateLimited:
            if let countdown {
                String(localized: "Too many attempts. Try again in \(countdown) seconds.")
            } else {
                String(localized: "Too many attempts. You can try again now.")
            }
        case .invalidRequest:
            String(localized: "The server did not accept the request.")
        case .server(let status):
            String(localized: "The server has a problem (error \(status)). Try again later.")
        case .unexpectedResponse(let status):
            String(localized: "The server answered in an unexpected way (error \(status)).")
        case .malformedResponse:
            String(localized: "The server's answer could not be read.")
        case .profileUnavailable(let failure):
            String(localized: "Signed in, but the account could not be loaded: \(failure.message)")
        case .serverWithoutAppInterface:
            String(localized: "This server does not offer the app interface yet. Update Tarle Mail on the server, then sign in again.")
        case .unsupportedKey:
            String(localized: "This kind of key cannot be used in this app.")
        }
    }
}
