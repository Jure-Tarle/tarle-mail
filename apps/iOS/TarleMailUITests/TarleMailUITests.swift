import XCTest

/// UI tests against the in-app fake server (`-uiTesting`, see `UITestFixtures`): no network, a fresh container per launch.
final class TarleMailUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: Helpers

    private func launch(signedIn: Bool, deepLink: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if signedIn { app.launchArguments.append("-uiSignedIn") }
        if let deepLink { app.launchArguments += ["-uiDeepLink", deepLink] }
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 10), "field \(field) missing")
        field.tap()
        field.typeText(text)
    }

    private func enterServer(_ app: XCUIApplication) {
        type("mail.example.com", into: app.textFields["onboarding-server"])
        let next = app.buttons["onboarding-continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        // The first tap can be swallowed while the keyboard settles; a second one is harmless on the next step.
        if !app.textFields["onboarding-email"].waitForExistence(timeout: 5), next.exists { next.tap() }
        XCTAssertTrue(app.textFields["onboarding-email"].waitForExistence(timeout: 10), "credentials step did not appear")
    }

    private func signIn(_ app: XCUIApplication, email: String, password: String) {
        type(email, into: app.textFields["onboarding-email"])
        type(password, into: app.secureTextFields["onboarding-password"])
        app.buttons["onboarding-signin"].tap()
    }

    private func assertMailboxList(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            element(app, "mailbox-favorite:inboxes").waitForExistence(timeout: 20), "mailbox list did not appear", file: file,
            line: line)
    }

    private func openAllInboxes(_ app: XCUIApplication) {
        let all = element(app, "mailbox-favorite:inboxes")
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        all.tap()
        XCTAssertTrue(element(app, "message-e1").waitForExistence(timeout: 20), "message list did not appear")
    }

    // MARK: Onboarding

    func testOnboardingHappyPath() {
        let app = launch(signedIn: false)
        enterServer(app)
        signIn(app, email: "ada@example.com", password: "correct-horse")
        assertMailboxList(app)
    }

    func testOnboardingWithSecondFactor() {
        let app = launch(signedIn: false)
        enterServer(app)
        signIn(app, email: "mfa@example.com", password: "whatever")
        type("123456", into: app.textFields["onboarding-code"])
        app.buttons["onboarding-verify"].tap()
        assertMailboxList(app)
    }

    func testWrongPasswordShowsAppPasswordHint() {
        let app = launch(signedIn: false)
        enterServer(app)
        signIn(app, email: "ada@example.com", password: "wrong")
        XCTAssertTrue(element(app, "onboarding-error").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "onboarding-app-password-hint").exists)
    }

    func testAppPasswordPath() {
        let app = launch(signedIn: false)
        enterServer(app)
        XCTAssertTrue(app.buttons["onboarding-use-app-password"].waitForExistence(timeout: 10))
        app.buttons["onboarding-use-app-password"].tap()
        XCTAssertTrue(element(app, "onboarding-app-password-link").waitForExistence(timeout: 10))
        type("tm-app-password-ok", into: app.secureTextFields["onboarding-app-password"])
        app.buttons["onboarding-app-password-signin"].tap()
        assertMailboxList(app)
    }

    func testRateLimitShowsCountdown() {
        let app = launch(signedIn: false)
        enterServer(app)
        signIn(app, email: "limited@example.com", password: "x")
        XCTAssertTrue(element(app, "onboarding-error").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["onboarding-signin"].label.contains("Try again in"))
        XCTAssertFalse(app.buttons["onboarding-signin"].isEnabled)
    }

    // MARK: Mailboxes

    func testMailboxListShowsSharedMailboxBadge() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        let header = element(app, "mailbox-header-mb-shared")
        for _ in 0..<4 where !header.exists { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the shared mailbox section is missing")
        XCTAssertTrue(header.label.contains("Read only"), "header label: \(header.label)")
    }

    // MARK: Reader

    func testOpenMessageRendersReader() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        openAllInboxes(app)
        element(app, "message-e1").tap()
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 20))
        XCTAssertEqual(element(app, "reader-subject").label, "Welcome to Tarle Mail")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20), "the message body is not shown in a web view")
        let body = app.staticTexts["Hello Ada, this is the reader test message."]
        if !body.waitForExistence(timeout: 20) { print("UIDUMP\n" + app.debugDescription) }
        XCTAssertTrue(body.exists, "the message text is not rendered")
        XCTAssertTrue(element(app, "remote-content-banner").exists, "the remote image is blocked until the user allows it")
    }

    // MARK: Gestures and their alternatives

    func testContextMenuArchiveIsTheVisibleAlternativeToTheSwipe() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        // The row's swipe, its context menu and its VoiceOver actions are built from one action list in the app.
        element(app, "message-e5").press(forDuration: 1.2)
        let archive = element(app, "menu-archive")
        XCTAssertTrue(archive.waitForExistence(timeout: 5), "context menu lacks Archive")
        archive.tap()
        XCTAssertTrue(element(app, "message-e5").waitForNonExistence(timeout: 10), "the archived row is still listed")
    }

    func testSwipeArchiveRemovesRow() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        let row = element(app, "message-e2")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.swipeRight()
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5), "swipe did not reveal Archive")
        archive.tap()
        XCTAssertTrue(element(app, "message-e2").waitForNonExistence(timeout: 10), "the archived row is still listed")
    }

    // MARK: Deep links

    func testDeepLinkOpensMessageFromColdStart() {
        let app = launch(signedIn: true, deepLink: "tarlemail://account/acct-ada/mailbox/mb-personal~inbox/email/e2")
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 30))
        XCTAssertEqual(element(app, "reader-subject").label, "Kernel patch review")
    }
}
