import Foundation
import TMFeatures
import TMSync
@testable import TarleMail

/// Waits until `condition` holds (polling); false after about ten seconds.
@MainActor
func eventually(_ condition: @MainActor () async throws -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if (try? await condition()) == true { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return (try? await condition()) == true
}

enum TestFailure: Error {
    case notSignedIn
}

/// An app model on the fake server, signed in through the real onboarding path, with the first sync done.
@MainActor
func signedInApp(
    email: String = "ada@example.test", dueFollowUp: Bool = false, server: FakeServer? = nil
) async throws -> (app: AppModel, session: AccountSession) {
    let app = AppModel(configuration: UITesting.configuration(signedIn: false, dueFollowUp: dueFollowUp, server: server))
    await app.accounts.submitServer("mail.example.test")
    await app.accounts.submitCredentials(email: email, password: "secret")
    guard let session = app.environment.activeSession else { throw TestFailure.notSignedIn }
    _ = await eventually {
        if case .upToDate = session.syncStatus, session.profile != nil { true } else { false }
    }
    return (app, session)
}
