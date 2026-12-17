import Foundation
import Observation
import TMAuth
import TMModel

/// What went wrong in the onboarding, one case per branch of the sign-in contract (plans/01 M2.1).
public enum OnboardingProblem: Equatable, Sendable {
    case invalidServerAddress
    /// http (debug builds exempt loopback hosts); keys are never sent in clear text.
    case insecureServer
    /// Reachable, but it does not answer like Tarle Mail.
    case notTarleMail
    case unreachable(URLError.Code)
    case invalidCredentials
    case codeMismatch
    /// The challenge expired; the password step starts again.
    case challengeExpired
    case accountDisabled
    /// The account needs a passkey, so the device login cannot work: the app password step explains the way out.
    case passkeyOnly
    case missingJmapScope
    /// Wait this many seconds, then try again. ``AccountsModel/retryCountdown`` counts down.
    case rateLimited(retrySeconds: Int)
    case invalidRequest
    case server(status: Int)
    case unexpectedResponse(status: Int)
    case malformedResponse
    /// The key works for sign-in but `GET /api/v1/me` failed or the key kind is not supported; nothing was stored.
    case profileUnavailable(LoadFailure)
    /// `GET /api/v1/me` answered 404: the server runs a Tarle Mail without the app routes (`/api/v1`).
    case serverWithoutAppInterface
    case unsupportedKey

    /// Waiting time used when a 429 carries no `Retry-After`.
    static let defaultRetrySeconds = 60

    public init(_ error: AuthError) {
        switch error {
        case .invalidServerAddress: self = .invalidServerAddress
        case .insecureServer: self = .insecureServer
        case .invalidCredentials: self = .invalidCredentials
        case .codeMismatch: self = .codeMismatch
        case .challengeExpired: self = .challengeExpired
        case .accountDisabled: self = .accountDisabled
        case .passkeyOnly: self = .passkeyOnly
        case .missingJmapScope: self = .missingJmapScope
        case .rateLimited(let retryAfter):
            let seconds = retryAfter.map { Int(($0 / .seconds(1)).rounded(.up)) } ?? Self.defaultRetrySeconds
            self = .rateLimited(retrySeconds: min(max(seconds, 1), 3600))
        case .invalidRequest, .responseTooLarge: self = .invalidRequest
        case .server(let status): self = .server(status: status)
        case .unexpectedResponse(let status): self = .unexpectedResponse(status: status)
        case .malformedResponse: self = .malformedResponse
        case .transport(let code): self = .unreachable(code)
        }
    }
}

public enum OnboardingStep: Equatable, Sendable {
    /// Step 1: the server address.
    case server
    /// Step 2: e-mail, password and device name.
    case credentials(server: URL)
    /// Step 3: the second factor (TOTP or recovery code).
    case code(server: URL)
    /// The way for accounts that only have passkeys, or for users who prefer an app password.
    case appPassword(server: URL)
    case finished(AccountID)
}

/// The signed-in accounts as the account settings and the onboarding window show them, and the onboarding state
/// machine: discovery, device login, MFA, passkey-only fallback and app password (plans/03 section 7, S4).
@MainActor
@Observable
public final class AccountsModel {
    public struct Row: Identifiable, Equatable {
        public var id: AccountID
        public var email: String
        public var displayName: String?
        public var server: URL
        public var keyKind: KeyKind
        public var scopes: [String]
        public var features: AccountFeatures
        public var needsSignIn: Bool
    }

    public let environment: AppEnvironment
    public private(set) var step: OnboardingStep = .server
    public private(set) var problem: OnboardingProblem?
    public private(set) var isBusy = false
    /// The account needs a passkey: the app password step is shown as the explained alternative.
    public private(set) var isPasskeyOnly = false
    /// Seconds left of a rate limit; nil when nothing is waiting. Submitting is refused while it is set.
    public private(set) var retryCountdown: Int?
    /// Set after ``remove(_:)``: what the user has to do on the server. It stays after the last account is gone, so
    /// the onboarding that follows can show it, and clears when a new onboarding begins or is cancelled.
    public private(set) var lastSignOut: SignOutOutcome?
    public private(set) var removeFailure: LoadFailure?

    public var canSubmit: Bool { !isBusy && retryCountdown == nil }

    public var accounts: [Row] {
        environment.sessions.map { session in
            Row(
                id: session.id, email: session.account.email, displayName: session.account.displayName,
                server: session.account.serverURL, keyKind: session.account.keyKind,
                scopes: session.account.scopes.sorted(), features: session.features, needsSignIn: session.needsSignIn)
        }
    }

    /// The name the server lists the device under; read when a sign-in is submitted, so the user may change it.
    public var deviceName: String
    private let sleep: @Sendable (Duration) async throws -> Void
    private var challengeToken: String?
    private var countdownTask: Task<Void, Never>?

    public init(
        environment: AppEnvironment, deviceName: String,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.environment = environment
        self.deviceName = deviceName
        self.sleep = sleep
    }

    // MARK: Onboarding

    public func beginAddAccount() {
        reset()
    }

    public func cancelOnboarding() {
        reset()
    }

    /// Candidate server addresses for an e-mail address, most likely first (`mail.<domain>`, then `<domain>`).
    public func serverSuggestions(forEmail email: String) -> [URL] {
        ServerDiscovery.suggestions(forEmail: email)
    }

    /// Step 1: checks that `address` is a Tarle Mail server (no credential is sent).
    public func submitServer(_ address: String) async {
        guard begin() else { return }
        defer { isBusy = false }
        do {
            switch try await ServerDiscovery(transport: environment.configuration.authTransport).discover(address) {
            case .tarleMailServer(let url): step = .credentials(server: url)
            case .notTarleMail: problem = .notTarleMail
            case .unreachable(let code): problem = .unreachable(code)
            }
        } catch let error as AuthError {
            show(error)
        } catch {
            problem = .unreachable(.unknown)
        }
    }

    /// Step 2: the password goes to the server once and is dropped; only the key is kept (in the credential store).
    public func submitCredentials(email: String, password: String) async {
        guard case .credentials(let server) = step, begin() else { return }
        defer { isBusy = false }
        do {
            let login = DeviceLogin(serverURL: server, transport: environment.configuration.authTransport)
            switch try await login.begin(email: email, password: password, deviceName: deviceName) {
            case .signedIn(let credential):
                await finish(credential)
            case .mfaRequired(let token):
                challengeToken = token
                step = .code(server: server)
            }
        } catch let error as AuthError {
            show(error, server: server)
        } catch {
            problem = .unreachable(.unknown)
        }
    }

    /// Step 3: the TOTP or recovery code.
    public func submitCode(_ code: String) async {
        guard case .code(let server) = step, let token = challengeToken, begin() else { return }
        defer { isBusy = false }
        do {
            let login = DeviceLogin(serverURL: server, transport: environment.configuration.authTransport)
            switch try await login.complete(
                challengeToken: token, code: code.trimmingCharacters(in: .whitespacesAndNewlines), deviceName: deviceName)
            {
            case .signedIn(let credential):
                challengeToken = nil
                await finish(credential)
            case .mfaRequired:
                problem = .malformedResponse
            }
        } catch let error as AuthError {
            show(error, server: server)
        } catch {
            problem = .unreachable(.unknown)
        }
    }

    /// Moves to the app password step on the user's request.
    public func chooseAppPassword() {
        guard case .credentials(let server) = step else { return }
        problem = nil
        step = .appPassword(server: server)
    }

    /// The app password is validated against `GET /jmap/session`; the account is then mail only.
    public func submitAppPassword(_ appPassword: String) async {
        guard case .appPassword(let server) = step, begin() else { return }
        defer { isBusy = false }
        do {
            let credential = try await AppPasswordLogin(
                serverURL: server, transport: environment.configuration.authTransport
            ).validate(appPassword: appPassword.trimmingCharacters(in: .whitespacesAndNewlines))
            await finish(credential)
        } catch let error as AuthError {
            show(error, server: server)
        } catch {
            problem = .unreachable(.unknown)
        }
    }

    // MARK: Accounts

    /// Signs the account out (see ``AppEnvironment/signOut(_:)``). ``lastSignOut`` tells the UI whether the user
    /// still has to revoke an app password in the web app.
    @discardableResult
    public func remove(_ id: AccountID) async -> SignOutOutcome? {
        removeFailure = nil
        do {
            let outcome = try await environment.signOut(id)
            lastSignOut = outcome
            return outcome
        } catch {
            removeFailure = LoadFailure(error)
            return nil
        }
    }

    // MARK: Helpers

    private func finish(_ credential: AccountCredential) async {
        do {
            let session = try await environment.signIn(with: credential)
            step = .finished(session.id)
        } catch SignInError.profile(let failure) {
            switch failure {
            case .unauthorized: problem = .invalidCredentials
            case .notFound: problem = .serverWithoutAppInterface
            default: problem = .profileUnavailable(failure)
            }
        } catch SignInError.unsupportedKey {
            problem = .unsupportedKey
        } catch {
            problem = .profileUnavailable(LoadFailure(error))
        }
    }

    /// Clears the last problem and refuses while busy or rate limited.
    private func begin() -> Bool {
        guard canSubmit else { return false }
        problem = nil
        isBusy = true
        return true
    }

    private func show(_ error: AuthError, server: URL? = nil) {
        let mapped = OnboardingProblem(error)
        switch mapped {
        case .passkeyOnly:
            // The app password path is the answer to this one.
            isPasskeyOnly = true
            if let server { step = .appPassword(server: server) }
            problem = .passkeyOnly
        case .challengeExpired, .codeMismatch:
            // The server allows one code per challenge, so a wrong code also starts over at the password.
            challengeToken = nil
            if let server { step = .credentials(server: server) }
            problem = mapped
        case .rateLimited(let seconds):
            problem = mapped
            startCountdown(seconds)
        default:
            problem = mapped
        }
    }

    private func startCountdown(_ seconds: Int) {
        countdownTask?.cancel()
        retryCountdown = seconds
        countdownTask = Task { [weak self, sleep] in
            while let remaining = self?.retryCountdown, remaining > 0 {
                do {
                    try await sleep(.seconds(1))
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.retryCountdown = remaining > 1 ? remaining - 1 : nil
            }
        }
    }

    private func reset() {
        countdownTask?.cancel()
        countdownTask = nil
        step = .server
        problem = nil
        isBusy = false
        isPasskeyOnly = false
        retryCountdown = nil
        challengeToken = nil
        lastSignOut = nil
    }
}
