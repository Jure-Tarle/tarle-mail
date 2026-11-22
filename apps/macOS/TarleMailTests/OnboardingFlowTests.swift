import Foundation
import Testing
import TMFeatures
import TMModel
@testable import TarleMail

/// The sign-in paths of plans/01 M2.1 against the fake server, through the same `AccountsModel` the onboarding view shows.
@MainActor
@Suite("Onboarding flow")
struct OnboardingFlowTests {
    private func model() -> AccountsModel {
        AppModel(configuration: UITesting.configuration(signedIn: false)).accounts
    }

    private let server = URL(string: "https://mail.example.test")!

    @Test func happyPathStoresOnlyTheKey() async throws {
        let app = AppModel(configuration: UITesting.configuration(signedIn: false))
        await app.accounts.submitServer("mail.example.test")
        #expect(app.accounts.step == .credentials(server: server))
        await app.accounts.submitCredentials(email: "ada@example.test", password: "secret")
        guard case .finished(let id) = app.accounts.step else {
            Issue.record("not finished: \(app.accounts.step) \(String(describing: app.accounts.problem))")
            return
        }
        #expect(app.environment.sessions.count == 1)
        let stored = try app.environment.configuration.credentials.load(for: id)
        #expect(stored?.key == "ep_fake_ada@example.test")
        #expect(stored?.keyKind == .device)
        #expect(!String(describing: stored).contains("secret"))
    }

    @Test func mfaPathAsksForTheCodeAndRejectsAWrongOne() async {
        let accounts = model()
        await accounts.submitServer("mail.example.test")
        await accounts.submitCredentials(email: "mfa@example.test", password: "secret")
        #expect(accounts.step == .code(server: server))
        await accounts.submitCode("000000")
        #expect(accounts.problem == .codeMismatch)
        #expect(accounts.step == .code(server: server))
        await accounts.submitCode("123456")
        guard case .finished = accounts.step else {
            Issue.record("not finished: \(accounts.step)")
            return
        }
    }

    @Test func wrongPasswordIsInvalidCredentials() async {
        let accounts = model()
        await accounts.submitServer("mail.example.test")
        await accounts.submitCredentials(email: "ada@example.test", password: "wrong")
        #expect(accounts.problem == .invalidCredentials)
        #expect(accounts.step == .credentials(server: server))
    }

    @Test func passkeyOnlyAccountMovesToTheAppPasswordStep() async {
        let accounts = model()
        await accounts.submitServer("mail.example.test")
        await accounts.submitCredentials(email: "passkey@example.test", password: "secret")
        #expect(accounts.isPasskeyOnly)
        #expect(accounts.problem == .passkeyOnly)
        #expect(accounts.step == .appPassword(server: server))
        await accounts.submitAppPassword("app-password-ok")
        guard case .finished(let id) = accounts.step else {
            Issue.record("not finished: \(accounts.step) \(String(describing: accounts.problem))")
            return
        }
        let row = accounts.accounts.first { $0.id == id }
        #expect(row?.keyKind == .legacy)
        #expect(row?.features.isMailOnly == true)
    }

    @Test func disabledAccountIsReported() async {
        let accounts = model()
        await accounts.submitServer("mail.example.test")
        await accounts.submitCredentials(email: "disabled@example.test", password: "secret")
        #expect(accounts.problem == .accountDisabled)
    }

    @Test func rateLimitCountsDownAndBlocksSubmitting() async {
        let accounts = model()
        await accounts.submitServer("mail.example.test")
        await accounts.submitCredentials(email: "limited@example.test", password: "secret")
        #expect(accounts.problem == .rateLimited(retrySeconds: 3))
        #expect(accounts.retryCountdown != nil)
        #expect(!accounts.canSubmit)
        let released = await eventually { accounts.canSubmit }
        #expect(released)
    }

    @Test func otherServersAreNotTarleMailOrUnreachable() async {
        let other = model()
        await other.submitServer("other.example.test")
        #expect(other.problem == .notTarleMail)
        let gone = model()
        await gone.submitServer("nowhere.example.test")
        #expect(gone.problem == .unreachable(.cannotFindHost))
        let insecure = model()
        await insecure.submitServer("http://mail.example.test")
        #expect(insecure.problem == .insecureServer)
    }

    @Test func serverSuggestionsComeFromTheEmailDomain() {
        let suggestions = model().serverSuggestions(forEmail: "ada@example.test").map { $0.host() }
        #expect(suggestions == ["mail.example.test", "example.test"])
    }

    @Test func signingOutRemovesKeyAndSession() async throws {
        let (app, session) = try await signedInApp()
        let id = session.id
        _ = await app.accounts.remove(id)
        #expect(app.environment.sessions.isEmpty)
        #expect(try app.environment.configuration.credentials.load(for: id) == nil)
        #expect(try app.environment.configuration.registry.load().isEmpty)
    }
}
