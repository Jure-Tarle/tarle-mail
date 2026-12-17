import XCTest

/// The one UI test against a real server (plans/02 I0.4, plans/03 E13): the app is launched without `-uiTesting`, so it uses
/// the real networking and the real Keychain of the simulator. It signs in with the fixture account of the local contract
/// server, opens a seeded message and signs out again.
///
/// It runs only when `scripts/test-e2e.sh` hands over `TM_CONTRACT_SERVER`, `TM_USER_EMAIL` and `TM_USER_PASSWORD` (from
/// `.contract.env`, written by `scripts/contract-server.sh`); without them it is skipped. The fixtures are test-only values.
final class ContractSmokeUITests: XCTestCase {
    private var server = ""
    private var email = ""
    private var password = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["TM_CONTRACT_SERVER"], let email = environment["TM_USER_EMAIL"],
            let password = environment["TM_USER_PASSWORD"], !server.isEmpty, !email.isEmpty, !password.isEmpty
        else { throw XCTSkip("no contract server: start scripts/contract-server.sh and run scripts/test-e2e.sh") }
        self.server = server
        self.email = email
        self.password = password
        XCUIApplication().terminate()
    }

    func testSignInOpenAMessageAndSignOutAgainstTheServer() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // A run that failed halfway leaves its account in the simulator; sign it out so this run starts at the onboarding.
        if !app.textFields["onboarding-server"].waitForExistence(timeout: 15) { signOut(app) }

        type(server, into: app.textFields["onboarding-server"])
        let next = app.buttons["onboarding-continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        if !app.textFields["onboarding-email"].waitForExistence(timeout: 10), next.exists { next.tap() }
        XCTAssertTrue(app.textFields["onboarding-email"].waitForExistence(timeout: 30), "the server was not accepted as a Tarle Mail server")
        type(email, into: app.textFields["onboarding-email"])
        type(password, into: app.secureTextFields["onboarding-password"])
        app.buttons["onboarding-signin"].tap()
        app.dismissSavePasswordPrompt()

        app.revealMailboxList()
        let inboxes = element(app, "mailbox-favorite:inboxes")
        XCTAssertTrue(inboxes.waitForExistence(timeout: 60), "the sign-in did not reach the mailbox list")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'message-' AND identifier != 'message-list'"))
        // The first sync rebuilds the mailbox list while it runs; a tap that lands in between is lost (seen live: the app
        // stayed on the mailbox list with 116 unread). It is repeated until the message list opens.
        for _ in 0..<3 where !rows.firstMatch.exists {
            if inboxes.exists { inboxes.tap() }
            app.hideSidebar()
            _ = rows.firstMatch.waitForExistence(timeout: 30)
        }
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30), "the inbox shows no seeded message")
        // The first sync keeps inserting rows for a moment; a tap that lands in between is lost, so it is repeated once.
        let subject = element(app, "reader-subject")
        for _ in 0..<2 where !subject.exists {
            declineNotificationPrompt(app)
            let row = rows.firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            row.tap()
            _ = subject.waitForExistence(timeout: 15)
        }
        if !subject.exists { print("UIDUMP\n" + app.debugDescription) }
        XCTAssertTrue(subject.exists, "the message did not open")
        XCTAssertFalse(subject.label.isEmpty)

        signOut(app)
        XCTAssertTrue(app.textFields["onboarding-server"].waitForExistence(timeout: 30), "signing out did not return to the onboarding")
    }

    // MARK: Helpers

    /// The explanation before the notification dialog covers the list a moment after the first inbox opens (not with -uiTesting).
    private func declineNotificationPrompt(_ app: XCUIApplication) {
        let decline = element(app, "notification-prompt-decline")
        if decline.waitForExistence(timeout: 10) {
            decline.tap()
            _ = decline.waitForNonExistence(timeout: 10)
        }
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 10), "field \(field) missing")
        field.tap()
        let focused = expectation(for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: field)
        XCTWaiter().wait(for: [focused], timeout: 5)
        field.typeText(text)
    }

    /// Settings sheet of the first account: Sign Out and confirm. On the iPhone the back buttons lead to the mailbox list first.
    private func signOut(_ app: XCUIApplication) {
        let account = element(app, "account-button")
        for _ in 0..<3 where !(account.exists && account.isHittable) && !XCUIApplication.isPad {
            guard app.navigationBars.buttons.firstMatch.exists else { break }
            app.navigationBars.buttons.firstMatch.tap()
        }
        app.revealMailboxList()
        XCTAssertTrue(account.waitForExistence(timeout: 30), "no account button to open the settings")
        account.tap()
        let signOut = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sign-out-'")).firstMatch
        XCTAssertTrue(signOut.waitForExistence(timeout: 15), "the settings have no Sign Out")
        for _ in 0..<8 where !signOut.isHittable { app.swipeUp() }
        signOut.tap()
        let confirm = element(app, "confirm-sign-out")
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "the sign-out was not confirmed")
        confirm.tap()
    }
}
