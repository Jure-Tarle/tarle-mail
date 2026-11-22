import Foundation
import Testing
import TMModel
import TMNetworking
import TMAuth

/// Sign-in and account contract against the B11 fixtures of a local Tarle Mail server (plans/03 section 6).
/// The device login allows 10 attempts a minute, so the suite runs serially and keeps its sign-ins few.
@Suite(.serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractAuthTests {
    private let environment: ContractEnvironment
    private let server: URL
    private let login: DeviceLogin

    init() throws {
        environment = try ContractEnvironment.required()
        server = try environment.serverURL()
        login = DeviceLogin(serverURL: server)
    }

    private func signIn(as prefix: String, scopes: [String] = DeviceLogin.defaultScopes) async throws -> AccountCredential {
        let result = try await begin(prefix, scopes: scopes)
        guard case .signedIn(let credential) = result else {
            Issue.record("expected a key for \(prefix), got \(result)")
            throw CancellationError()
        }
        return credential
    }

    /// One retry after a 429, so a run that starts inside the rate-limit window of the previous one still finishes.
    private func retrying<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch AuthError.rateLimited(let retryAfter) {
            try await Task.sleep(for: retryAfter ?? .seconds(60))
            return try await call()
        }
    }

    private func begin(_ prefix: String, scopes: [String] = DeviceLogin.defaultScopes) async throws -> DeviceLoginResult {
        let email = try environment.value("\(prefix)_EMAIL")
        let password = try environment.value("\(prefix)_PASSWORD")
        return try await retrying {
            try await login.begin(email: email, password: password, deviceName: "Contract test", scopes: scopes)
        }
    }

    // MARK: Discovery

    @Test func discoveryRecognisesTheLocalServer() async throws {
        let result = try await ServerDiscovery().discover(server.absoluteString)
        #expect(result == .tarleMailServer(try ServerDiscovery.normalize(server.absoluteString)))
    }

    // MARK: Device login

    @Test func normalUserGetsADeviceKeyWithTheRequestedScopes() async throws {
        let credential = try await signIn(as: "TM_USER")
        #expect(credential.keyKind == .device)
        #expect(credential.email == (try environment.value("TM_USER_EMAIL")))
        #expect(credential.keyId != nil)
        #expect(credential.scopes.isSuperset(of: ["jmap", "mail:extras", "settings", "contacts"]))
        #expect(!credential.scopes.contains { $0.hasPrefix("admin:") })
        #expect(credential.sessionURL.path == "/jmap/session")
        #expect(credential.serverURL.host() == server.host())
    }

    @Test func withoutRequestedScopesTheKeyIsJmapOnly() async throws {
        let credential = try await signIn(as: "TM_USER", scopes: [])
        #expect(credential.scopes == ["jmap"])
    }

    @Test func mfaAccountFinishesWithTheComputedTOTP() async throws {
        guard case .mfaRequired(let challenge) = try await begin("TM_MFA") else {
            Issue.record("the MFA account must answer with a challenge")
            return
        }
        let secret = try environment.value("TM_MFA_TOTP_SECRET")
        let code = try #require(TOTP.code(secret: secret))
        let result = try await retrying { try await login.complete(challengeToken: challenge, code: code, deviceName: "Contract test") }
        guard case .signedIn(let credential) = result else {
            Issue.record("expected a key after the code, got \(result)")
            return
        }
        #expect(credential.keyKind == .device)
        #expect(credential.email == (try environment.value("TM_MFA_EMAIL")))
        #expect(credential.scopes.isSuperset(of: ["jmap", "mail:extras", "settings", "contacts"]))
    }

    @Test func mfaAccountRejectsAWrongCode() async throws {
        guard case .mfaRequired(let challenge) = try await begin("TM_MFA") else {
            Issue.record("the MFA account must answer with a challenge")
            return
        }
        let valid = TOTP.code(secret: try environment.value("TM_MFA_TOTP_SECRET")) ?? ""
        let wrong = valid == "000000" ? "000001" : "000000"
        await #expect(throws: AuthError.codeMismatch) {
            try await retrying { try await login.complete(challengeToken: challenge, code: wrong, deviceName: "Contract test") }
        }
    }

    @Test func wrongPasswordIsInvalidCredentials() async throws {
        let email = try environment.value("TM_USER_EMAIL")
        await #expect(throws: AuthError.invalidCredentials) {
            try await retrying {
                try await login.begin(email: email, password: "definitely-not-the-password", deviceName: "Contract test")
            }
        }
    }

    @Test func disabledAccountIsRefused() async throws {
        await #expect(throws: AuthError.accountDisabled) { _ = try await begin("TM_DISABLED") }
    }

    @Test func passkeyOnlyAccountCannotUseThePassword() async throws {
        let email = try environment.value("TM_PASSKEY_EMAIL")
        let error = await #expect(throws: AuthError.self) {
            try await retrying { try await login.begin(email: email, password: "any-password", deviceName: "Contract test") }
        }
        // What the server does today: the passkey-only sentinel never verifies, so the answer is 401.
        #expect(error == .invalidCredentials || error == .passkeyOnly)
        // What plans/01 M2.1 needs: 403 "requires a passkey" with the app-password hint. The server only sends it
        // for a second-factor account without TOTP, so this stays a known issue until the route covers passkey-only accounts.
        withKnownIssue("POST /api/auth/device answers 401 for a passkey-only account, not 403 with the passkey hint") {
            #expect(error == .passkeyOnly)
        }
    }

    // MARK: GET /api/v1/me

    @Test func meShowsTheAccountWithFourSharedMailboxesOfFourLevels() async throws {
        let credential = try await signIn(as: "TM_USER")
        let me = try await MeClient(client: URLSessionHTTPClient()).fetch(using: credential)

        #expect(me.email == credential.email)
        #expect(me.role == .user)
        #expect(!me.isPrimaryAdmin && !me.canManageUsers && !me.canManageDomains)
        #expect(me.keyKind == .device)
        #expect(me.scopes == credential.scopes)
        #expect(me.attachmentPolicy.maxMb > 0 && me.attachmentPolicy.cloudThresholdBytes > 0)

        let personal = try #require(me.mailboxes.first { $0.type == .personal })
        #expect(personal.id == (try environment.value("TM_USER_MAILBOX_ID")))
        #expect(personal.isPrimary && personal.permission == .fullAccess)

        let shared = me.mailboxes.filter { $0.type == .shared }
        #expect(shared.count == 4)
        #expect(Set(shared.map(\.permission)) == Set(MailboxPermission.allCases))
        for (key, permission) in [
            ("READ_ONLY", MailboxPermission.readOnly), ("SEND_ON_BEHALF", .sendOnBehalf), ("SEND_AS", .sendAs),
            ("FULL_ACCESS", .fullAccess),
        ] {
            let id = try environment.value("TM_SHARED_\(key)_ID")
            let mailbox = try #require(shared.first { $0.id == id }, "shared mailbox \(id)")
            #expect(mailbox.permission == permission)
            #expect(!mailbox.isPrimary)
            #expect(me.mailboxAddresses[id] == (try environment.value("TM_SHARED_\(key)_ADDRESS")))
        }
    }

    @Test func delegatedAdminShowsTheEffectiveAdminRights() async throws {
        let credential = try await signIn(as: "TM_DELEGATED_ADMIN")
        let me = try await MeClient(client: URLSessionHTTPClient()).fetch(using: credential)
        #expect(me.role == .admin)
        #expect(me.canManageUsers)
        #expect(!me.canManageDomains)
        #expect(!me.isPrimaryAdmin)
        // Device keys never carry admin scopes, even for an admin.
        #expect(!me.scopes.contains { $0.hasPrefix("admin:") })
    }

    // MARK: Sign-out

    @Test func signingOutRevokesTheKey() async throws {
        let credential = try await signIn(as: "TM_USER")
        let client = URLSessionHTTPClient()
        let me = MeClient(client: client)
        _ = try await me.fetch(using: credential)

        let account = AccountID(rawValue: "contract-user")
        let store = InMemoryCredentialStore()
        try store.save(credential, for: account)
        let outcome = try await SignOut(client: client, store: store).signOut(account: account)

        #expect(outcome == .revokedOnServer)
        #expect(try store.load(for: account) == nil)
        await #expect {
            try await me.fetch(using: credential)
        } throws: { error in
            if case HTTPError.unauthorized = error { return true }
            return false
        }
    }
}
