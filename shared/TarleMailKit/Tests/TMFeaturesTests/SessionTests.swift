import Foundation
import Synchronization
import Testing
import TMAuth
import TMModel
import TMNetworking
import TMStore
import TMSync
@testable import TMFeatures

@MainActor
struct SessionTests {
    // MARK: Feature flags from key kind and scopes

    @Test func deviceKeyWithAllScopesUnlocksTheTarleFeatures() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let features = f.session.features
        #expect(features.mail && features.extras && features.settings && features.contacts && features.drive)
        #expect(!features.admin)
        #expect(!features.isMailOnly)
    }

    @Test func legacyKeyIsMailOnly() async throws {
        // Even a profile that claims more (and an admin role) must not unlock anything for an app password.
        let profile = profileJSON(
            keyKind: "legacy", scopes: ["jmap", "drive", "settings"], role: "admin", driveEnabled: true)
        let f = try await Fixture.make(keyKind: .legacy, scopes: ["jmap"], profile: profile)
        let features = f.session.features
        #expect(features.mail)
        #expect(!features.drive && !features.admin && !features.extras && !features.settings && !features.contacts)
        #expect(features.isMailOnly)
    }

    @Test func legacyKeyIsMailOnlyBeforeTheProfileArrives() async throws {
        let f = try await Fixture.make(keyKind: .legacy, scopes: ["jmap"])
        #expect(f.session.features == .mailOnly)
    }

    @Test func mcpKeyCountsAsMailOnly() async throws {
        let f = try await Fixture.make(profile: profileJSON(keyKind: "mcp", scopes: ["jmap", "drive"]))
        #expect(f.session.features.isMailOnly)
    }

    @Test func driveNeedsTheScopeAndTheServerSwitch() async throws {
        let off = try await Fixture.make(profile: profileJSON(driveEnabled: false))
        #expect(!off.session.features.drive)
        let noScope = try await Fixture.make(profile: profileJSON(scopes: ["jmap", "settings"], driveEnabled: true))
        #expect(!noScope.session.features.drive && noScope.session.features.settings && !noScope.session.features.contacts)
    }

    @Test func adminAreasFollowTheRoleAndNeverTheKey() async throws {
        let admin = try await Fixture.make(profile: profileJSON(role: "admin"))
        #expect(admin.session.features.adminUsers && admin.session.features.adminSystem && admin.session.features.adminDomains)
        let user = try await Fixture.make(profile: profileJSON(role: "user"))
        #expect(!user.session.features.admin)
        let delegated = AccountFeatures(
            keyKind: .device, scopes: ["jmap"], role: .admin, isPrimaryAdmin: false, canManageUsers: true)
        #expect(delegated.adminUsers && !delegated.adminDomains && !delegated.adminSystem)
        let appPassword = AccountFeatures(keyKind: .legacy, scopes: ["jmap"], role: .admin, isPrimaryAdmin: true)
        #expect(!appPassword.admin)
    }

    // MARK: Profile

    @Test func permissionsFromTheProfileReachTheOutboxProvider() async throws {
        let f = try await Fixture.make(profile: profileJSON(sharedPermission: "send_on_behalf"))
        #expect(await f.permissions.permission(forMailbox: "mb2~inbox") == .sendOnBehalf)
        #expect(f.permissions.permission(for: "mb1") == .fullAccess)
        #expect(f.session.profile?.attachmentPolicy.maxMb == 25)
    }

    @Test func revokedKeyMeansSignInAgain() async throws {
        let f = try await Fixture.make()
        f.http.fail("GET", "/api/v1/me", .unauthorized(body: Data()))
        await f.session.refreshProfile()
        #expect(f.session.profileFailure == .unauthorized)
        #expect(f.session.needsSignIn)
    }

    @Test func offlineProfileKeepsWhatWasKnown() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("GET", "/api/v1/me", .transport(.notConnectedToInternet))
        await f.session.refreshProfile()
        #expect(f.session.profileFailure == .offline)
        #expect(f.session.features.drive)
        #expect(!f.session.needsSignIn)
    }

    // MARK: Lifecycle

    @Test func startRunsTheSyncAndPublishesItsStatus() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        await f.session.start()
        #expect(try await eventually { if case .upToDate = f.session.syncStatus { true } else { false } })
        await f.session.stop()
        #expect(!f.session.isRunning)
    }

    @Test func unreachableServerShowsOffline() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.service.setError(.http(.transport(.notConnectedToInternet)))
        await f.session.start()
        #expect(try await eventually { f.session.syncStatus == .offline })
        await f.session.stop()
    }

    @Test func rejectedKeyStopsTheSyncAndAsksForSignIn() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.service.setError(.http(.unauthorized(body: Data())))
        await f.session.start()
        #expect(try await eventually { f.session.needsSignIn })
        await f.session.stop()
    }

    @Test func changesFireAfterASyncPass() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        var changes = f.session.changes().makeAsyncIterator()
        await f.session.start()
        _ = await changes.next()
        await f.session.stop()
    }
}

// MARK: AppEnvironment

/// What the sign-out hook saw.
@MainActor
private final class HookLog {
    private(set) var entries: [(AccountID, Bool)] = []
    func append(_ entry: (AccountID, Bool)) { entries.append(entry) }
}

@MainActor
struct AppEnvironmentTests {
    struct Setup {
        let environment: AppEnvironment
        let http: FakeHTTP
        let credentials: InMemoryCredentialStore
        let registry: InMemoryAccountRegistry
        let container: URL
        let unregistered: Counter
    }

    private func setup() -> Setup {
        let http = FakeHTTP()
        let credentials = InMemoryCredentialStore()
        let registry = InMemoryAccountRegistry()
        let container = FileManager.default.temporaryDirectory.appending(path: "tm-features-\(UUID().uuidString)")
        let unregistered = Counter()
        let configuration = AppEnvironmentConfiguration(
            container: container, http: http, authTransport: FakeAuthTransport(), credentials: credentials,
            registry: registry,
            unregisterPush: { _ in unregistered.increment() },
            makeServices: { _, _, directory in
                Fixture.services(
                    store: try AccountStore(directory: directory), service: FakeMailService(), backend: FakeBackend(),
                    http: http, permissions: PermissionBook(), clock: TestClock())
            })
        return Setup(
            environment: AppEnvironment(configuration: configuration), http: http, credentials: credentials,
            registry: registry, container: container, unregistered: unregistered)
    }

    @Test func signInStoresTheKeyOnceAndStartsTheSession() async throws {
        let s = setup()
        s.http.json("GET", "/api/v1/me", profileJSON())
        let session = try await s.environment.signIn(with: credential(scopes: ["jmap", "settings"]))
        #expect(session.id == AccountID(rawValue: "u1"))
        #expect(session.account.keyKind == .device)
        #expect(try s.credentials.load(for: session.id)?.key == "ep_test_key")
        #expect(try s.registry.load().map(\.id) == [session.id])
        #expect(s.environment.activeSession?.id == session.id)
        #expect(FileManager.default.fileExists(atPath: s.container.appending(path: "accounts/u1").path))
        await session.stop()
    }

    @Test func rejectedKeyLeavesNoTrace() async throws {
        let s = setup()
        s.http.fail("GET", "/api/v1/me", .unauthorized(body: Data()))
        await #expect(throws: SignInError.profile(.unauthorized)) {
            try await s.environment.signIn(with: credential())
        }
        #expect(try s.credentials.load(for: AccountID(rawValue: "u1")) == nil)
        #expect(try s.registry.load().isEmpty)
        #expect(s.environment.sessions.isEmpty)
    }

    @Test func unsupportedKeyKindIsRefused() async throws {
        let s = setup()
        s.http.json("GET", "/api/v1/me", profileJSON(keyKind: "mcp"))
        await #expect(throws: SignInError.unsupportedKey) {
            try await s.environment.signIn(with: credential())
        }
        #expect(try s.credentials.load(for: AccountID(rawValue: "u1")) == nil)
    }

    @Test func signOutOfADeviceKeyRevokesItAndRemovesEverything() async throws {
        let s = setup()
        s.http.json("GET", "/api/v1/me", profileJSON())
        s.http.json("DELETE", "/api/auth/device", #"{"ok":true}"#)
        let session = try await s.environment.signIn(with: credential())
        let directory = s.container.appending(path: "accounts/u1")
        #expect(FileManager.default.fileExists(atPath: directory.path))
        // Files a feature keeps next to the database: a queue file and a nested staging folder.
        let staging = directory.appending(path: "DriveUploadFiles/abc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: staging.appending(path: "big.bin"))
        try Data("[]".utf8).write(to: directory.appending(path: "DriveUploads.json"))
        // Another account's directory stays.
        let other = s.container.appending(path: "accounts/u2")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("y".utf8).write(to: other.appending(path: "keep.json"))
        let hooked = HookLog()
        s.environment.onSignOut = { id in
            // The hook runs while the files are still there, so the app can stop what writes into them.
            hooked.append((id, FileManager.default.fileExists(atPath: staging.path)))
        }

        let outcome = try await s.environment.signOut(session.id)

        #expect(hooked.entries.map(\.0) == [session.id] && hooked.entries.map(\.1) == [true])
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "DriveUploads.json").path))
        #expect(FileManager.default.fileExists(atPath: other.appending(path: "keep.json").path))
        #expect(outcome == .revokedOnServer)
        #expect(s.http.requests("DELETE", "/api/auth/device").count == 1)
        #expect(s.unregistered.value == 1)
        #expect(try s.credentials.load(for: session.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(try s.registry.load().isEmpty)
        #expect(s.environment.sessions.isEmpty && s.environment.activeAccountID == nil)
    }

    @Test func signOutOfAnAppPasswordAsksToRevokeItInTheWeb() async throws {
        let s = setup()
        s.http.json("GET", "/api/v1/me", profileJSON(keyKind: "legacy", scopes: ["jmap"]))
        let session = try await s.environment.signIn(with: credential(kind: .legacy))
        let outcome = try await s.environment.signOut(session.id)
        #expect(outcome == .revokeAppPasswordInWeb)
        #expect(s.http.requests("DELETE", "/api/auth/device").isEmpty)
        #expect(s.unregistered.value == 1)
        #expect(try s.credentials.load(for: session.id) == nil)
    }

    @Test func restoreOpensRegisteredAccountsAndReportsMissingKeys() async throws {
        let s = setup()
        s.http.json("GET", "/api/v1/me", profileJSON())
        let session = try await s.environment.signIn(with: credential())
        await session.stop()
        let ghost = Account(
            id: AccountID(rawValue: "ghost"), serverURL: URL(string: "https://mail.example.test")!, email: "g@example.com",
            keyKind: .device, scopes: ["jmap"])
        try s.registry.save([session.account, ghost])

        let fresh = AppEnvironment(configuration: s.environment.configuration)
        await fresh.restore()

        #expect(fresh.sessions.map(\.id) == [session.id])
        #expect(fresh.restoreFailures[ghost.id] != nil)
        for restored in fresh.sessions { await restored.stop() }
    }

    @Test func restoreRemovesKeysWithoutARegistryEntry() async throws {
        let s = setup()
        s.http.json("GET", "/api/v1/me", profileJSON())
        let session = try await s.environment.signIn(with: credential())
        await session.stop()
        // What a reinstall leaves behind: keys in the keychain, an empty registry or one without them.
        let leftover = AccountID(rawValue: "old")
        try s.credentials.save(credential(), for: leftover)
        try s.credentials.save(credential(), for: AccountID(rawValue: "older"))

        let fresh = AppEnvironment(configuration: s.environment.configuration)
        await fresh.restore()

        #expect(try s.credentials.load(for: leftover) == nil)
        #expect(try s.credentials.load(for: AccountID(rawValue: "older")) == nil)
        #expect(try s.credentials.allAccounts() == [session.id])
        #expect(fresh.sessions.map(\.id) == [session.id])
        #expect(fresh.restoreFailures.isEmpty)
        for restored in fresh.sessions { await restored.stop() }
    }

    @Test func restoreKeepsEveryKeyWhenTheStoreCannotListItsItems() async throws {
        struct Unlisted: CredentialStore {
            let inner = InMemoryCredentialStore()
            func save(_ credential: AccountCredential, for account: AccountID) throws { try inner.save(credential, for: account) }
            func load(for account: AccountID) throws -> AccountCredential? { try inner.load(for: account) }
            func delete(for account: AccountID) throws { try inner.delete(for: account) }
        }
        let store = Unlisted()
        try store.save(credential(), for: AccountID(rawValue: "old"))
        var configuration = setup().environment.configuration
        configuration.credentials = store

        await AppEnvironment(configuration: configuration).restore()

        #expect(try store.load(for: AccountID(rawValue: "old")) != nil)
    }

    @Test func accountDirectoryIsOneSafePathComponent() {
        let configuration = setup().environment.configuration
        let directory = configuration.directory(for: AccountID(rawValue: "../../evil/id"))
        #expect(directory.deletingLastPathComponent().lastPathComponent == "accounts")
        #expect(!directory.lastPathComponent.contains("/") && directory.lastPathComponent != "..")
    }
}
