import XCTest

/// UI tests against the in-app fake server (`-uiTesting`, see `UITestFixtures`): no network, a fresh container per launch.
final class TarleMailUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: Helpers

    private func launch(
        signedIn: Bool, deepLink: String? = nil, undoSeconds: Int? = nil, vault: String? = nil, app existing: XCUIApplication? = nil
    ) -> XCUIApplication {
        let app = existing ?? XCUIApplication()
        app.launchArguments = ["-uiTesting", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if signedIn { app.launchArguments.append("-uiSignedIn") }
        if let deepLink { app.launchArguments += ["-uiDeepLink", deepLink] }
        if let undoSeconds { app.launchArguments += ["-uiUndoDelay", String(undoSeconds)] }
        app.launchArguments += ["-uiVault", vault ?? UUID().uuidString]
        app.launch()
        return app
    }

    private func fieldText(_ element: XCUIElement) -> String {
        (element.value as? String) ?? ""
    }

    /// Fills the open composer: one recipient, a subject and a line of text.
    private func fillComposer(_ app: XCUIApplication, to address: String, subject: String, body: String? = nil) {
        let to = app.textFields["composer-to"]
        XCTAssertTrue(to.waitForExistence(timeout: 15), "the composer did not open")
        to.tap()
        to.typeText(address + ",")
        XCTAssertTrue(element(app, "composer-to-chip-\(address)").waitForExistence(timeout: 5), "the address did not become a token")
        let subjectField = app.textFields["composer-subject"]
        subjectField.tap()
        subjectField.typeText(subject)
        if let body {
            let editor = app.textViews["composer-body"]
            editor.tap()
            editor.typeText(body)
        }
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

    // MARK: Composer

    func testComposeSendAndUndo() {
        let app = launch(signedIn: true, undoSeconds: 4)
        assertMailboxList(app)
        element(app, "compose-button").tap()
        fillComposer(app, to: "grace@example.com", subject: "Hello from the UI test", body: "Typed in the editor.")
        element(app, "composer-send").tap()
        // The composer closes and the toast offers Undo for the length of the delay.
        XCTAssertTrue(element(app, "toast-action").waitForExistence(timeout: 10), "no undo toast after sending")
        XCTAssertTrue(app.textFields["composer-subject"].waitForNonExistence(timeout: 10), "the composer stayed open")
        element(app, "toast-action").tap()
        let subject = app.textFields["composer-subject"]
        XCTAssertTrue(subject.waitForExistence(timeout: 10), "undo did not bring the composer back")
        XCTAssertEqual(fieldText(subject), "Hello from the UI test")
        XCTAssertTrue(element(app, "composer-to-chip-grace@example.com").exists)
        // Send for real and wait until the server has it in Sent.
        element(app, "composer-send").tap()
        XCTAssertTrue(app.staticTexts["Message sent"].waitForExistence(timeout: 30), "the message was not sent")
        element(app, "mailbox-favorite:sent").tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Hello from the UI test'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the sent message is not in Sent")
    }

    func testReplyFromConversation() {
        let app = launch(signedIn: true, deepLink: "tarlemail://account/acct-ada/mailbox/mb-personal~inbox/email/e2")
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 30))
        element(app, "reader-reply").tap()
        let subject = app.textFields["composer-subject"]
        XCTAssertTrue(subject.waitForExistence(timeout: 15), "the reply composer did not open")
        XCTAssertEqual(fieldText(subject), "Re: Kernel patch review")
        XCTAssertTrue(element(app, "composer-to-chip-linus@example.com").exists, "the sender is not the recipient")
        // An untouched reply is not worth a question: Cancel closes it.
        element(app, "composer-cancel").tap()
        XCTAssertTrue(subject.waitForNonExistence(timeout: 10))
    }

    func testMailtoLinkOpensComposer() {
        let app = launch(signedIn: true, deepLink: "mailto:grace@example.com?subject=Hello%20Grace")
        let subject = app.textFields["composer-subject"]
        XCTAssertTrue(subject.waitForExistence(timeout: 30), "the mailto link did not open the composer")
        XCTAssertEqual(fieldText(subject), "Hello Grace")
        XCTAssertTrue(element(app, "composer-to-chip-grace@example.com").exists)
    }

    func testDraftSurvivesTermination() {
        let vault = UUID().uuidString
        let app = launch(signedIn: true, vault: vault)
        assertMailboxList(app)
        element(app, "compose-button").tap()
        fillComposer(app, to: "grace@example.com", subject: "Keep this draft")
        // The composer writes the draft to the device a moment after the last change.
        sleep(4)
        app.terminate()
        _ = launch(signedIn: true, vault: vault, app: app)
        let subject = app.textFields["composer-subject"]
        XCTAssertTrue(subject.waitForExistence(timeout: 30), "the draft did not come back")
        XCTAssertEqual(fieldText(subject), "Keep this draft")
        XCTAssertTrue(element(app, "composer-to-chip-grace@example.com").exists)
    }

    func testSwipingDownAsksWhatToDoWithTheDraft() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        element(app, "compose-button").tap()
        fillComposer(app, to: "grace@example.com", subject: "Do not lose me")
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
            .press(forDuration: 0.1, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        XCTAssertTrue(element(app, "composer-delete-draft").waitForExistence(timeout: 5), "swiping down did not ask about the draft")
        element(app, "composer-delete-draft").tap()
        XCTAssertTrue(app.textFields["composer-subject"].waitForNonExistence(timeout: 10))
    }

    // MARK: Organizing and search

    func testEditModeMovesMessageToFolder() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        element(app, "select-button").tap()
        element(app, "message-e2").tap()
        XCTAssertTrue(element(app, "bar-move").waitForExistence(timeout: 5))
        element(app, "bar-move").tap()
        let target = element(app, "move-target-mb-personal~f~projects")
        XCTAssertTrue(target.waitForExistence(timeout: 10), "the folder tree has no Projects folder")
        target.tap()
        XCTAssertTrue(element(app, "message-e2").waitForNonExistence(timeout: 10), "the moved row is still listed")
        XCTAssertTrue(element(app, "toast-action").waitForExistence(timeout: 5), "no undo toast after moving")
        // Undo brings it back.
        element(app, "toast-action").tap()
        XCTAssertTrue(element(app, "message-e2").waitForExistence(timeout: 10), "undo did not bring the row back")
    }

    func testSearchWithTokenFiltersUnread() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        let tab = app.tabBars.buttons["Search"]
        tab.tap()
        let field = app.searchFields.firstMatch
        // The first tap can be swallowed while the list settles; a second one on the selected tab is harmless.
        if !field.waitForExistence(timeout: 8) { tab.tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 15), "the search field did not appear")
        field.tap()
        let unread = element(app, "suggestion-is:unread")
        XCTAssertTrue(unread.waitForExistence(timeout: 10), "the Unread token is not suggested")
        unread.tap()
        XCTAssertTrue(element(app, "search-result-e1").waitForExistence(timeout: 15), "an unread message is missing")
        XCTAssertFalse(element(app, "search-result-e2").exists, "a read message is in the unread results")
    }
}
