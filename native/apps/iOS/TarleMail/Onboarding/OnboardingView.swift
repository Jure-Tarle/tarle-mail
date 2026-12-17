import SwiftUI
import TMDesign
import TMFeatures

/// The full-screen sign-in flow (plans/02 I2.1): server, e-mail and password, second factor, or an app password.
/// The steps and their states come from `AccountsModel`; this view only shows them.
struct OnboardingView: View {
    let model: AccountsModel
    /// A cancel button shows when the flow was opened from the settings.
    let canCancel: Bool
    let onFinished: () -> Void

    @State private var server = ""
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var appPassword = ""
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case server, email, password, code, appPassword
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    stepContent
                    problemView
                }
                .frame(maxWidth: 480, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(TMColor.background)
            .toolbar {
                if canCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            model.cancelOnboarding()
                            onFinished()
                        }
                        .accessibilityIdentifier("onboarding-cancel")
                    }
                }
            }
        }
        .onChange(of: model.step) { _, step in
            password = ""
            code = ""
            if case .finished = step {
                onFinished()
                model.cancelOnboarding()
            }
        }
        .accessibilityIdentifier("onboarding")
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "envelope.fill")
                .font(.largeTitle)
                .foregroundStyle(TMColor.accent)
                .accessibilityHidden(true)
            Text(title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(TMTypography.body)
                .foregroundStyle(TMColor.secondaryLabel)
        }
    }

    private var title: LocalizedStringKey {
        switch model.step {
        case .server, .finished: "Welcome to Tarle Mail"
        case .credentials: "Sign in"
        case .code: "Second factor"
        case .appPassword: "App password"
        }
    }

    private var subtitle: LocalizedStringKey {
        switch model.step {
        case .server, .finished: "Enter the address of your Tarle Mail server."
        case .credentials(let server): "Sign in to \(server.host() ?? server.absoluteString)."
        case .code: "Enter the code from your authenticator app, or a recovery code."
        case .appPassword:
            "An app password gives this app access to your mail only. Drive, contacts and settings need a normal sign-in."
        }
    }

    // MARK: Steps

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
        VStack(alignment: .leading, spacing: 16) {
            TextField("Server address", text: $server, prompt: Text("mail.example.com"))
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focus, equals: .server)
                .onSubmit(submitServer)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("onboarding-server")
            primaryButton("Continue", id: "onboarding-continue", enabled: !server.isEmpty, action: submitServer)
        }
        .onAppear { focus = .server }
    }

    private var credentialsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("E-mail address", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focus, equals: .email)
                .onSubmit { focus = .password }
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("onboarding-email")
            SecureField("Password", text: $password)
                .textContentType(.password)
                .submitLabel(.go)
                .focused($focus, equals: .password)
                .onSubmit(submitCredentials)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("onboarding-password")
            primaryButton("Sign in", id: "onboarding-signin", enabled: !email.isEmpty && !password.isEmpty, action: submitCredentials)
            Button("Use an app password instead") { model.chooseAppPassword() }
                .accessibilityIdentifier("onboarding-use-app-password")
            Button("Change server") { model.beginAddAccount() }
                .font(TMTypography.secondary)
        }
        .onAppear { focus = .email }
    }

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Without a username field on this step, AutoFill takes the code field for the username and fills the
            // e-mail address in; with it, Passwords offers the verification code it keeps for this account.
            AccountUsernameField(email: email, identifier: "onboarding-account")
                .textFieldStyle(.roundedBorder)
            TextField("Code", text: $code)
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focus, equals: .code)
                .onSubmit(submitCode)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("onboarding-code")
            primaryButton("Verify", id: "onboarding-verify", enabled: !code.isEmpty, action: submitCode)
            Button("Start over") { model.beginAddAccount() }
                .font(TMTypography.secondary)
        }
        .onAppear { focus = .code }
    }

    private func appPasswordStep(server: URL) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Link(destination: server) {
                Label("Create an app password in the web app", systemImage: "safari")
            }
            .accessibilityIdentifier("onboarding-app-password-link")
            SecureField("App password", text: $appPassword)
                .textContentType(.password)
                .submitLabel(.go)
                .focused($focus, equals: .appPassword)
                .onSubmit(submitAppPassword)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("onboarding-app-password")
            primaryButton("Sign in", id: "onboarding-app-password-signin", enabled: !appPassword.isEmpty, action: submitAppPassword)
            Button("Back") { model.beginAddAccount() }
                .font(TMTypography.secondary)
        }
        .onAppear { focus = .appPassword }
    }

    private func primaryButton(
        _ title: LocalizedStringKey, id: String, enabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                if model.isBusy {
                    ProgressView()
                        .accessibilityHidden(true)
                }
                if let remaining = model.retryCountdown {
                    Text("Try again in \(remaining) s")
                } else {
                    Text(title)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!enabled || !model.canSubmit)
        .accessibilityIdentifier(id)
    }

    // MARK: Problems

    @ViewBuilder
    private var problemView: some View {
        if let problem = model.problem {
            VStack(alignment: .leading, spacing: 8) {
                Label(problem.message, systemImage: "exclamationmark.triangle.fill")
                    .font(TMTypography.banner)
                    .foregroundStyle(TMColor.danger)
                    .accessibilityIdentifier("onboarding-error")
                if problem.suggestsAppPassword {
                    Text(
                        "If your account signs in with a passkey, it has no password. Create an app password in the web app and use it here."
                    )
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityIdentifier("onboarding-app-password-hint")
                    if case .credentials = model.step {
                        Button("Use an app password instead") { model.chooseAppPassword() }
                    }
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    // MARK: Actions

    private func submitServer() {
        guard !server.isEmpty else { return }
        Task { await model.submitServer(server) }
    }

    private func submitCredentials() {
        guard !email.isEmpty, !password.isEmpty else { return }
        Task { await model.submitCredentials(email: email.trimmingCharacters(in: .whitespaces), password: password) }
    }

    private func submitCode() {
        guard !code.isEmpty else { return }
        Task { await model.submitCode(code) }
    }

    private func submitAppPassword() {
        guard !appPassword.isEmpty else { return }
        Task { await model.submitAppPassword(appPassword) }
    }
}

private extension OnboardingProblem {
    /// Every invalid-credentials error carries the app password hint: an account with passkeys only answers 401
    /// to a password sign-in, so the error alone cannot tell the two cases apart (plans/02 I2.1).
    var suggestsAppPassword: Bool {
        switch self {
        case .invalidCredentials, .passkeyOnly: true
        default: false
        }
    }

    var message: String {
        switch self {
        case .invalidServerAddress: String(localized: "This is not a valid server address.")
        case .insecureServer: String(localized: "This server does not use a secure connection (https), so the app will not sign in to it.")
        case .notTarleMail: String(localized: "This address does not answer like a Tarle Mail server.")
        case .unreachable: String(localized: "The server could not be reached. Check the address and your connection.")
        case .invalidCredentials: String(localized: "The e-mail address or password is not correct.")
        case .codeMismatch: String(localized: "The code is not correct. Try the next code or a recovery code.")
        case .challengeExpired: String(localized: "The sign-in took too long. Enter your password again.")
        case .accountDisabled: String(localized: "This account is disabled.")
        case .passkeyOnly: String(localized: "This account needs a passkey, so it cannot sign in with a password.")
        case .missingJmapScope: String(localized: "This app password has no mail access.")
        case .rateLimited(let seconds): String(localized: "Too many attempts. Try again in \(seconds) seconds.")
        case .invalidRequest: String(localized: "The server did not accept the request.")
        case .server(let status): String(localized: "The server has a problem (error \(status)). Try again later.")
        case .unexpectedResponse(let status): String(localized: "The server answered unexpectedly (\(status)).")
        case .malformedResponse: String(localized: "The server's answer could not be read.")
        case .profileUnavailable(let failure): String(localized: "Signed in, but the account data could not be loaded. \(failure.userMessage)")
        case .serverWithoutAppInterface: String(localized: "This server does not offer the app interface yet. Update Tarle Mail on the server, then sign in again.")
        case .unsupportedKey: String(localized: "This kind of key cannot be used with the app.")
        }
    }
}
