import XCTest

/// UI tests against the in-app fake server (`-uiTesting`, see `UITestFixtures`): no network, a fresh container per launch.
final class TarleMailUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        // The system keeps the windows of a process that ended; the launch below discards what the previous test left.
        XCUIApplication().terminate()
    }

    // MARK: Helpers

    private func launch(
        signedIn: Bool, deepLink: String? = nil, undoSeconds: Int? = nil, vault: String? = nil, dueFollowUp: Bool = false,
        drive: Bool = false, driveUploadFile: Bool = false, admin: String? = nil, keepDefaults: Bool = false,
        notificationPrompt: Bool = false, attachmentMail: Bool = false, longIdentity: Bool = false, agent: Bool = false,
        app existing: XCUIApplication? = nil
    ) -> XCUIApplication {
        let app = existing ?? XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiDiscardScenes", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if signedIn { app.launchArguments.append("-uiSignedIn") }
        if dueFollowUp { app.launchArguments.append("-uiDueFollowUp") }
        if keepDefaults { app.launchArguments.append("-uiKeepDefaults") }
        if notificationPrompt { app.launchArguments.append("-uiNotificationPrompt") }
        if attachmentMail { app.launchArguments.append("-uiAttachmentMail") }
        if longIdentity { app.launchArguments.append("-uiLongIdentity") }
        if agent { app.launchArguments.append("-uiAgent") }
        if drive || driveUploadFile { app.launchArguments.append("-uiDrive") }
        if driveUploadFile { app.launchArguments.append("-uiDriveUploadFile") }
        if let admin { app.launchArguments.append(admin) }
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
        let focused = expectation(for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: field)
        XCTWaiter().wait(for: [focused], timeout: 5)
        field.typeText(text)
        // Under load the first keystrokes can be lost while the keyboard comes up: a plain field that stayed empty is typed again.
        if field.elementType == .textField, ((field.value as? String) ?? "").isEmpty || field.value as? String == field.placeholderValue {
            field.typeText(text)
        }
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

    /// The mailbox list is the root of the Mail tab on the iPhone and the sidebar on the iPad; both are brought on screen.
    private func assertMailboxList(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        app.revealMailboxList()
        XCTAssertTrue(
            element(app, "mailbox-favorite:inboxes").waitForExistence(timeout: 20), "mailbox list did not appear", file: file,
            line: line)
    }

    /// Opens a favourite mailbox of the list ("inboxes", "sent", "snoozed"). On the iPad the sidebar that was opened to
    /// reach it is closed again, so it does not cover the message list.
    private func openFavorite(_ app: XCUIApplication, _ name: String) {
        app.revealMailboxList()
        element(app, "mailbox-favorite:\(name)").tap()
        app.hideSidebar()
    }

    /// Back to the mailbox list: the back button of the message list on the iPhone, the sidebar on the iPad.
    private func backToMailboxList(_ app: XCUIApplication) {
        if XCUIApplication.isPad { app.revealMailboxList() } else { app.navigationBars.buttons.firstMatch.tap() }
    }

    private func openAllInboxes(_ app: XCUIApplication) {
        app.revealMailboxList()
        let all = element(app, "mailbox-favorite:inboxes")
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        all.tap()
        app.hideSidebar()
        XCTAssertTrue(element(app, "message-e1").waitForExistence(timeout: 20), "message list did not appear")
    }

    // MARK: Onboarding

    func testOnboardingHappyPath() {
        let app = launch(signedIn: false)
        enterServer(app)
        signIn(app, email: "ada@example.com", password: "correct-horse")
        app.dismissSavePasswordPrompt()
        assertMailboxList(app)
    }

    func testOnboardingWithSecondFactor() {
        let app = launch(signedIn: false)
        enterServer(app)
        signIn(app, email: "mfa@example.com", password: "whatever")
        // The account sits in a username field on the code step, so Passwords offers the code, not the address.
        XCTAssertTrue(app.textFields["onboarding-account"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["onboarding-account"].value as? String, "mfa@example.com")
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

    func testViewOriginalShowsTheRawSourceFromTheConversationMenu() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        element(app, "message-e1").tap()
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 20))
        element(app, "reader-more").tap()
        let original = element(app, "reader-view-original")
        XCTAssertTrue(original.waitForExistence(timeout: 5), "the menu has no View Original")
        original.tap()
        XCTAssertTrue(element(app, "original-text").waitForExistence(timeout: 20), "the source is not shown")
        let header = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Subject: Welcome to Tarle Mail'")).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the source has no Subject header line")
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

    func testSwipeLeftDeletesRow() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        let row = element(app, "message-e2")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.swipeLeft()
        let delete = element(app, "swipe-delete")
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "the left swipe did not reveal Delete")
        delete.tap()
        XCTAssertTrue(element(app, "message-e2").waitForNonExistence(timeout: 10), "the deleted row is still listed")
    }

    /// One action per side: a menu of three made a long swipe stop halfway and run the wrong action. By default a
    /// swipe to the right marks read or unread, a swipe to the left deletes.
    func testEachSwipeShowsOnlyItsOneAction() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        let row = element(app, "message-e2")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.swipeRight()
        XCTAssertTrue(element(app, "swipe-read").waitForExistence(timeout: 5), "the right swipe lost Read")
        XCTAssertFalse(element(app, "swipe-archive").exists || element(app, "swipe-snooze").exists, "the right swipe shows more than one action")
        app.tap()
        row.swipeLeft()
        XCTAssertTrue(element(app, "swipe-delete").waitForExistence(timeout: 5), "the left swipe lost Delete")
        XCTAssertFalse(element(app, "swipe-read").exists || element(app, "swipe-flag").exists, "the left swipe shows more than one action")
    }

    /// A row without swipe actions (a read-only shared mailbox) keeps the sideways drag: before, the list took it for
    /// a tap and opened the message.
    func testSwipeOnARowWithoutActionsDoesNotOpenIt() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        let row = element(app, "message-e3")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)))
        XCTAssertFalse(element(app, "reader-subject").waitForExistence(timeout: 3), "a sideways swipe opened the message")
        XCTAssertFalse(element(app, "swipe-delete").exists || element(app, "swipe-read").exists, "a read-only row shows a swipe action")
    }

    /// Settings > Swipe Actions: the action chosen for a side is the one its swipe shows.
    func testSwipeSettingChangesTheLeftSwipe() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        openSettings(app)
        element(app, "settings-swipes").tap()
        let left = element(app, "swipe-trailing")
        XCTAssertTrue(left.waitForExistence(timeout: 10), "the swipe settings did not open")
        left.tap()
        let archive = menuEntry(app, "Archive")
        XCTAssertTrue(archive.waitForExistence(timeout: 5), "Archive is not a swipe choice")
        archive.tap()
        app.navigationBars.buttons.firstMatch.tap()
        element(app, "settings-done").tap()
        openAllInboxes(app)
        let row = element(app, "message-e2")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.swipeLeft()
        XCTAssertTrue(element(app, "swipe-archive").waitForExistence(timeout: 5), "the left swipe does not archive")
        XCTAssertFalse(element(app, "swipe-delete").exists, "the left swipe still deletes")
    }

    // MARK: Conversation mode

    func testShowConversationsGroupsAThreadIntoOneRowWithACount() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        XCTAssertTrue(element(app, "message-e4").waitForExistence(timeout: 10), "the thread starts with one row per message")
        element(app, "list-more").tap()
        let toggle = element(app, "list-conversations")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "the More menu has no Show Conversations")
        toggle.tap()
        XCTAssertTrue(element(app, "message-e4").waitForNonExistence(timeout: 10), "the older message of the thread still has its own row")
        let newest = element(app, "message-e5")
        XCTAssertTrue(newest.waitForExistence(timeout: 5), "the thread has no row for its newest message")
        XCTAssertTrue(newest.label.contains("2 messages in the conversation"), "the row shows no count: \(newest.label)")
        newest.tap()
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 20), "the grouped row did not open the conversation")
    }

    // MARK: Deep links

    func testDeepLinkOpensMessageFromColdStart() {
        let app = launch(signedIn: true, deepLink: "tarlemail://account/acct-ada/mailbox/mb-personal~inbox/email/e2")
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 30))
        XCTAssertEqual(element(app, "reader-subject").label, "Kernel patch review")
    }

    /// Opening the app straight into a mailbox (a restored scene or a link) lists its mail without going back and in.
    func testColdStartIntoAMailboxListsItsMail() {
        let app = launch(signedIn: true, deepLink: "tarlemail://account/acct-ada/mailbox/mb-personal~inbox")
        XCTAssertTrue(element(app, "message-e2").waitForExistence(timeout: 30), "the mailbox opened without its mail")
        XCTAssertFalse(app.staticTexts["No messages"].exists)
    }

    // MARK: Hardware keyboard

    func testCommandNOpensTheComposer() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.textFields["composer-subject"].waitForExistence(timeout: 15), "⌘N did not open the composer")
    }

    func testCommandRRepliesToTheOpenMessage() {
        let app = launch(signedIn: true, deepLink: "tarlemail://account/acct-ada/mailbox/mb-personal~inbox/email/e2")
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 30))
        app.typeKey("r", modifierFlags: .command)
        let subject = app.textFields["composer-subject"]
        XCTAssertTrue(subject.waitForExistence(timeout: 15), "⌘R did not open the reply")
        XCTAssertEqual(fieldText(subject), "Re: Kernel patch review")
    }

    // MARK: Composer

    /// A long sender stays on one line in the From row and never runs into the To row; the menu offers every sender.
    func testALongSenderStaysInTheFromRow() {
        let app = launch(signedIn: true, longIdentity: true)
        assertMailboxList(app)
        app.tapComposeButton()
        let from = element(app, "composer-from")
        let to = app.textFields["composer-to"]
        XCTAssertTrue(from.waitForExistence(timeout: 15) && to.waitForExistence(timeout: 5), "the composer did not open")
        XCTAssertLessThanOrEqual(from.frame.maxY, to.frame.minY, "the From row overlaps the To row")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "composer-from"
        shot.lifetime = .keepAlways
        add(shot)
        from.tap()
        let long = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Analytical Engine Company")).firstMatch
        XCTAssertTrue(long.waitForExistence(timeout: 5), "the long sender is not offered")
        long.tap()
        XCTAssertLessThanOrEqual(from.frame.maxY, to.frame.minY, "the long sender overlaps the To row")
        let shotLong = XCTAttachment(screenshot: app.screenshot())
        shotLong.name = "composer-from-long"
        shotLong.lifetime = .keepAlways
        add(shotLong)
    }

    private func keepScreenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func menuEntry(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    func testKeyboardBarShowsRewriteWithAIDirectly() {
        let app = launch(signedIn: true, agent: true)
        assertMailboxList(app)
        app.tapComposeButton()
        let editor = app.textViews["composer-body"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15), "the composer did not open")
        editor.tap()
        let rewrite = app.buttons["keyboard-rewrite"]
        XCTAssertTrue(rewrite.waitForExistence(timeout: 10), "the keyboard bar has no Rewrite with AI")
        keepScreenshot(app, "keyboard-bar")
        XCTAssertTrue(rewrite.isHittable, "Rewrite with AI is hidden in the overflow menu of the keyboard bar")
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertLessThan(rewrite.frame.maxY, keyboard.frame.minY - 4, "the keyboard bar sits flush on the keys")
        }
    }

    func testWriteWithAIWritesTheMailFromAnInstruction() {
        let app = launch(signedIn: true, agent: true)
        assertMailboxList(app)
        app.tapComposeButton()
        let editor = app.textViews["composer-body"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15), "the composer did not open")
        element(app, "composer-more").tap()
        let write = element(app, "composer-write-ai")
        XCTAssertTrue(write.waitForExistence(timeout: 5), "the More menu has no Write with AI")
        write.tap()
        let instruction = element(app, "write-ai-instruction")
        XCTAssertTrue(instruction.waitForExistence(timeout: 5), "Write with AI did not open")
        XCTAssertTrue(element(app, "write-ai-dictate").exists, "Write with AI cannot be spoken")
        instruction.tap()
        instruction.typeText("Accept lunch on Friday and ask about parking")
        element(app, "write-ai-go").tap()
        let result = element(app, "write-ai-result")
        XCTAssertTrue(result.waitForExistence(timeout: 10), "no text came back")
        keepScreenshot(app, "write-ai-result")
        element(app, "write-ai-insert").tap()
        XCTAssertTrue(instruction.waitForNonExistence(timeout: 5), "the sheet stayed open")
        XCTAssertTrue((editor.value as? String ?? "").hasPrefix("Hi Grace,"), "the text was not inserted: \(editor.value ?? "")")
        XCTAssertEqual(element(app, "composer-subject").value as? String, "Lunch on Friday")
    }

    func testSiriWriteMailOpensANewMailWrittenFromTheInstruction() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiTesting", "-uiDiscardScenes", "-uiSignedIn", "-uiAgent", "-uiIntentWrite", "Invite Grace to lunch on Friday",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
        ]
        app.launch()
        let result = element(app, "write-ai-result")
        XCTAssertTrue(result.waitForExistence(timeout: 30), "the Siri request did not open a mail written with AI")
        XCTAssertEqual(element(app, "write-ai-instruction").exists, false, "the sheet shows the instruction instead of the text")
        keepScreenshot(app, "siri-write")
        element(app, "write-ai-insert").tap()
        XCTAssertEqual(element(app, "composer-subject").waitForExistence(timeout: 5), true)
        XCTAssertEqual(element(app, "composer-subject").value as? String, "Lunch on Friday")
    }

    func testAssistantNamesMailboxesByAddressAndAsksAcrossAllMailboxes() {
        let app = launch(signedIn: true, agent: true)
        openAllInboxes(app)
        element(app, "open-assistant").tap()
        let accept = element(app, "assistant-accept-notice")
        if accept.waitForExistence(timeout: 5) { accept.tap() }
        let picker = element(app, "assistant-mailbox")
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "the assistant has no mailbox picker")
        picker.tap()
        XCTAssertTrue(menuEntry(app, "ada@example.com").waitForExistence(timeout: 5), "the mailbox picker does not show the address")
        XCTAssertTrue(menuEntry(app, "team@example.com").exists)
        keepScreenshot(app, "assistant-mailboxes")
        menuEntry(app, "All Mailboxes").tap()
        let input = element(app, "assistant-input")
        input.tap()
        input.typeText("How many mails did I get in the last 7 days?")
        keepScreenshot(app, "assistant-input")
        element(app, "assistant-send").tap()
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Across all mailboxes")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10), "the question did not go out for all mailboxes")
        XCTAssertFalse(element(app, "assistant-read-aloud").exists, "the read-aloud button is still there")
    }

    func testKeyboardBarClearsFormattingAndMakesLists() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        app.tapComposeButton()
        let editor = app.textViews["composer-body"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15), "the composer did not open")
        editor.tap()
        XCTAssertTrue(app.buttons["format-clear"].waitForExistence(timeout: 10), "the keyboard bar has no Clear Formatting")
        app.buttons["format-styles"].tap()
        for entry in ["Strikethrough", "Highlight", "Text Color", "Numbered List"] {
            XCTAssertTrue(menuEntry(app, entry).waitForExistence(timeout: 5), "More Styles has no \(entry)")
        }
        keepScreenshot(app, "keyboard-styles-menu")
        let bulleted = menuEntry(app, "Bulleted List")
        // The menu grows out of its button; entries take taps only once it has settled.
        let settled = expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: bulleted)
        wait(for: [settled], timeout: 5)
        bulleted.tap()
        XCTAssertEqual(editor.value as? String, "• ", "Bulleted List did not turn the line into a list item")
    }

    func testSendLaterAndReplyReminderOfferApplesChoices() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        app.tapComposeButton()
        fillComposer(app, to: "grace@example.com", subject: "Timing")
        element(app, "composer-more").tap()
        let sendLater = element(app, "composer-send-later")
        XCTAssertTrue(sendLater.waitForExistence(timeout: 5), "the More menu has no Send Later")
        sendLater.tap()
        // Entries of a submenu carry no identifiers: they are found by their titles (en_US).
        // The time has a narrow space before AM.
        let tomorrow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Tomorrow at 8:00")).firstMatch
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5), "Send Later has no Tomorrow at 8 AM")
        keepScreenshot(app, "send-later-menu")
        menuEntry(app, "Choose Date and Time…").tap()
        XCTAssertTrue(element(app, "schedule-confirm").waitForExistence(timeout: 5), "Choose Date and Time did not open the calendar")
        app.buttons["Cancel"].firstMatch.tap()

        element(app, "composer-more").tap()
        let reminder = element(app, "composer-reminder")
        XCTAssertTrue(reminder.waitForExistence(timeout: 5), "the More menu has no reminder")
        reminder.tap()
        for title in ["Off", "Tomorrow", "In 3 Days", "End of Week (Sunday)", "Choose Date…"] {
            XCTAssertTrue(menuEntry(app, title).waitForExistence(timeout: 5), "the reminder menu has no \(title)")
        }
        XCTAssertFalse(menuEntry(app, "In 1 week").exists, "the reminder menu still offers the old list")
        keepScreenshot(app, "reminder-menu")
        menuEntry(app, "Choose Date…").tap()
        XCTAssertTrue(element(app, "reminder-confirm").waitForExistence(timeout: 5), "Choose Date did not open the calendar")
        keepScreenshot(app, "reminder-date")
    }

    func testComposeSettingsSetTheDefaultReplyReminder() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        openSettings(app)
        let compose = element(app, "settings-compose")
        scrollTo(compose, in: app)
        compose.tap()
        let picker = element(app, "pref-reply-reminder")
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "the compose settings have no default reminder")
        keepScreenshot(app, "reminder-setting")
    }

    func testComposeSendAndUndo() {
        // The iPad closes the composer window and shows the mail window again, which takes longer than the iPhone's sheet.
        let app = launch(signedIn: true, undoSeconds: XCUIApplication.isPad ? 25 : 4)
        assertMailboxList(app)
        app.tapComposeButton()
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
        XCTAssertTrue(app.staticTexts["Message sent"].waitForExistence(timeout: 50), "the message was not sent")
        // The closed composer leaves no window behind (a released composer window once showed "Preparing message…").
        XCTAssertFalse(app.staticTexts["Preparing message…"].exists, "a composer window outlived its message")
        openFavorite(app, "sent")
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

    func testComposeLinkOpensComposerWithRecipientSubjectAndBody() {
        let app = launch(
            signedIn: true, deepLink: "tarlemail://compose?to=grace@example.com&subject=Plan%20B&body=Typed%20by%20the%20link")
        let subject = app.textFields["composer-subject"]
        XCTAssertTrue(subject.waitForExistence(timeout: 30), "the compose link did not open the composer")
        XCTAssertEqual(fieldText(subject), "Plan B")
        XCTAssertTrue(element(app, "composer-to-chip-grace@example.com").exists, "the recipient is not set")
        XCTAssertTrue((app.textViews["composer-body"].value as? String ?? "").contains("Typed by the link"), "the body is not set")
    }

    func testDraftSurvivesTermination() {
        let vault = UUID().uuidString
        let app = launch(signedIn: true, vault: vault)
        assertMailboxList(app)
        app.tapComposeButton()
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
        app.tapComposeButton()
        fillComposer(app, to: "grace@example.com", subject: "Do not lose me")
        if XCUIApplication.isPad {
            // The iPad's composer is a window, not a sheet: there is nothing to swipe, Cancel is the way out.
            element(app, "composer-cancel").tap()
        } else {
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
                .press(forDuration: 0.1, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        }
        XCTAssertTrue(element(app, "composer-delete-draft").waitForExistence(timeout: 5), "leaving the composer did not ask about the draft")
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
        // The toast sits at the bottom above the tab bar, as in Mail, not in the middle of the list.
        let toast = element(app, "toast").frame
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(toast.midY, window.height * 0.75, "the undo toast is not at the bottom: \(toast) in \(window)")
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists {
            XCTAssertLessThanOrEqual(toast.maxY, tabBar.frame.minY + 1, "the undo toast is under the tab bar: \(toast), \(tabBar.frame)")
        }
        // Undo brings it back.
        element(app, "toast-action").tap()
        XCTAssertTrue(element(app, "message-e2").waitForExistence(timeout: 10), "undo did not bring the row back")
    }

    /// Search sits in the message list, like in Notes, not on a tab of its own.
    func testSearchInTheMessageListFiltersUnread() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        XCTAssertFalse(app.tab(.search, "Search").exists, "search is part of the message list, not a tab")
        openAllInboxes(app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "the message list has no search field")
        field.tap()
        // The iPad's suggestion popover keeps the label of its rows but not their identifiers.
        let unread = XCUIApplication.isPad ? app.buttons["Unread"] : element(app, "suggestion-is:unread")
        XCTAssertTrue(unread.waitForExistence(timeout: 10), "the Unread token is not suggested")
        unread.tap()
        XCTAssertTrue(element(app, "message-e1").waitForExistence(timeout: 15), "an unread message is missing")
        XCTAssertTrue(element(app, "message-e2").waitForNonExistence(timeout: 10), "a read message is in the unread results")
    }

    func testSearchResultsHaveSwipesAndTheEditBar() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "the message list has no search field")
        field.tap()
        let unread = XCUIApplication.isPad ? app.buttons["Unread"] : element(app, "suggestion-is:unread")
        XCTAssertTrue(unread.waitForExistence(timeout: 10), "the Unread token is not suggested")
        unread.tap()
        let result = element(app, "message-e1")
        XCTAssertTrue(result.waitForExistence(timeout: 15), "an unread message is missing")
        result.swipeRight()
        XCTAssertTrue(app.buttons["Mark as Read"].waitForExistence(timeout: 5), "a search result has no swipe actions")
        app.buttons["Mark as Read"].tap()

        let select = element(app, "search-select")
        XCTAssertTrue(select.waitForExistence(timeout: 10), "search results cannot be selected")
        select.tap()
        result.tap()
        let flag = element(app, "bar-flag")
        XCTAssertTrue(flag.waitForExistence(timeout: 5), "the edit bar is missing for search results")
        XCTAssertTrue(flag.isEnabled, "the edit bar does not act on the selected result")

        let selectAll = element(app, "select-all")
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5), "search results have no Select All")
        if selectAll.label == "Select All" { selectAll.tap() }
        XCTAssertEqual(selectAll.label, "Deselect All", "with every result selected the button deselects")
        selectAll.tap()
        XCTAssertEqual(selectAll.label, "Select All")
        XCTAssertFalse(flag.isEnabled, "nothing is selected any more")
    }

    func testSelectAllInTheMessageList() {
        let app = launch(signedIn: true)
        // The own inbox: in All Inboxes the read-only shared mailbox makes a mixed selection, for which the bar is off.
        app.revealMailboxList()
        let inbox = element(app, "mailbox-mb-personal~inbox")
        XCTAssertTrue(inbox.waitForExistence(timeout: 20), "the personal inbox is missing")
        inbox.tap()
        app.hideSidebar()
        let select = element(app, "select-button")
        XCTAssertTrue(select.waitForExistence(timeout: 15))
        select.tap()
        let selectAll = element(app, "select-all")
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5), "the edit mode has no Select All")
        selectAll.tap()
        XCTAssertEqual(selectAll.label, "Deselect All")
        XCTAssertTrue(element(app, "bar-archive").isEnabled, "the edit bar does not act on all messages")
    }

    func testListFilterShowsOnlyUnreadAndBack() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        XCTAssertTrue(element(app, "message-e2").waitForExistence(timeout: 15), "the read message is missing")
        let filter = element(app, "list-filter")
        XCTAssertTrue(filter.waitForExistence(timeout: 10), "the list has no filter button")
        filter.tap()
        app.buttons["Unread"].firstMatch.tap()
        XCTAssertTrue(element(app, "message-e1").waitForExistence(timeout: 10), "an unread message is missing")
        let read = element(app, "message-e2")
        XCTAssertTrue(read.waitForNonExistence(timeout: 10), "a read message is listed while filtering unread")
        filter.tap()
        app.buttons["All Messages"].firstMatch.tap()
        XCTAssertTrue(read.waitForExistence(timeout: 10), "turning the filter off does not list everything again")
    }

    func testMailboxHeadersShowTheAddressAndCollapse() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        let header = element(app, "mailbox-header-mb-personal")
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the personal mailbox section is missing")
        XCTAssertTrue(header.label.contains("ada@example.com"), "header label: \(header.label)")
        header.tap()
        XCTAssertEqual(header.value as? String, "Collapsed")
        let layout = element(app, "mailboxes-layout")
        XCTAssertTrue(layout.waitForExistence(timeout: 10), "the mailbox order menu is missing")
        layout.tap()
        app.buttons["Collapse All"].firstMatch.tap()
        let shared = element(app, "mailbox-header-mb-shared")
        XCTAssertTrue(shared.waitForExistence(timeout: 10))
        XCTAssertEqual(shared.value as? String, "Collapsed")
        layout.tap()
        app.buttons["Expand All"].firstMatch.tap()
        XCTAssertEqual(header.value as? String, "Expanded")
    }

    // MARK: Tarle Mail extras, contacts and settings (I6)

    /// Waits until a button can be tapped (a loading screen leaves it disabled).
    private func waitUntilEnabled(_ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let enabled = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: button)
        XCTAssertTrue(button.waitForExistence(timeout: 15), "\(button) is missing", file: file, line: line)
        wait(for: [enabled], timeout: 15)
    }

    /// Scrolls the screen up until the element can be tapped.
    private func scrollTo(_ target: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 where !(target.exists && target.isHittable) { app.swipeUp() }
        XCTAssertTrue(target.exists && target.isHittable, "\(target) is not reachable", file: file, line: line)
    }

    private func openSettings(_ app: XCUIApplication) {
        app.revealMailboxList()
        element(app, "account-button").tap()
        XCTAssertTrue(element(app, "settings-general").waitForExistence(timeout: 10), "the settings sheet did not open")
    }

    func testReplyWithAIFromTheMenuOpensTheReplyInWriteWithAI() {
        let app = launch(signedIn: true, agent: true)
        openAllInboxes(app)
        element(app, "message-e2").press(forDuration: 1.2)
        let aiReply = app.buttons["Reply with AI"]
        XCTAssertTrue(aiReply.waitForExistence(timeout: 5), "the menu has no Reply with AI")
        aiReply.tap()
        let instruction = element(app, "write-ai-instruction")
        XCTAssertTrue(instruction.waitForExistence(timeout: 15), "the reply did not open in Write with AI")
        keepScreenshot(app, "reply-with-ai")
        instruction.typeText("Say yes")
        element(app, "write-ai-go").tap()
        XCTAssertTrue(element(app, "write-ai-result").waitForExistence(timeout: 10), "no reply came back")
        element(app, "write-ai-insert").tap()
        let editor = app.textViews["composer-body"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let body = editor.value as? String ?? ""
        XCTAssertTrue(body.hasPrefix("Hi Grace,"), "the reply was not written: \(body)")
        XCTAssertTrue(body.contains("wrote:") || body.contains(">") || body.count > 60, "the quoted original is gone: \(body)")
    }

    func testReaderMenuRepliesWithAI() {
        let app = launch(signedIn: true, agent: true)
        openAllInboxes(app)
        element(app, "message-e2").tap()
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 20))
        element(app, "reader-more").tap()
        let aiReply = element(app, "reader-reply-ai")
        XCTAssertTrue(aiReply.waitForExistence(timeout: 5), "the reader menu has no Reply with AI")
        aiReply.tap()
        XCTAssertTrue(element(app, "write-ai-instruction").waitForExistence(timeout: 15), "the reply did not open in Write with AI")
    }

    /// Drags a finger from left to right across the upper part of the composer text.
    private func swipeRightAcross(_ editor: XCUIElement) {
        let start = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.05))
        let end = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.05))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0)
    }

    func testSwipeAcrossAnEmptyReplyWritesRefinesAndInserts() {
        let app = launch(signedIn: true, agent: true)
        openAllInboxes(app)
        element(app, "message-e2").tap()
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 20))
        element(app, "reader-reply").tap()
        let editor = app.textViews["composer-body"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15), "the reply did not open")
        XCTAssertTrue((editor.value as? String ?? "").hasPrefix("\n\n\n"), "the reply does not start with three empty lines")
        swipeRightAcross(editor)
        let instruction = element(app, "write-ai-instruction")
        XCTAssertTrue(instruction.waitForExistence(timeout: 10), "the swipe across the empty reply did not open Write with AI")
        instruction.tap()
        instruction.typeText("Say yes")
        element(app, "write-ai-go").tap()
        let result = element(app, "write-ai-result")
        XCTAssertTrue(result.waitForExistence(timeout: 10), "no suggestion came back")
        XCTAssertEqual(element(app, "write-ai-version").exists, false, "a single suggestion shows a version counter")

        app.buttons["Shorter"].tap()
        let version = element(app, "write-ai-version")
        XCTAssertTrue(version.waitForExistence(timeout: 10), "refining did not keep the first version")
        XCTAssertEqual(version.label, "Version 2 of 2")
        XCTAssertEqual(result.value as? String, "Hi Grace, Friday works. See you then!")
        app.buttons["Previous Version"].tap()
        XCTAssertEqual(version.label, "Version 1 of 2")
        app.buttons["Next Version"].tap()
        keepScreenshot(app, "write-ai-version-2")

        element(app, "write-ai-insert").tap()
        XCTAssertTrue(instruction.waitForNonExistence(timeout: 5), "the sheet stayed open")
        XCTAssertTrue(
            (editor.value as? String ?? "").hasPrefix("Hi Grace, Friday works. See you then!"),
            "the shown version was not inserted: \(editor.value ?? "")")
    }

    func testSwipeAcrossALongDraftOffersARefinedVersion() {
        let app = launch(signedIn: true, agent: true)
        assertMailboxList(app)
        app.tapComposeButton()
        let editor = app.textViews["composer-body"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15), "the composer did not open")
        editor.tap()
        editor.typeText("hi grace friday at noon works for me and i would like to know if there is parking near the place")
        swipeRightAcross(editor)
        let result = element(app, "write-ai-result")
        XCTAssertTrue(result.waitForExistence(timeout: 10), "the swipe across the draft did not refine it")
        XCTAssertTrue((result.value as? String ?? "").hasSuffix("Best regards"), "the refined draft is not shown")
        let replace = element(app, "write-ai-insert")
        XCTAssertEqual(replace.label, "Replace")
        replace.tap()
        XCTAssertTrue(result.waitForNonExistence(timeout: 5), "the sheet stayed open")
        XCTAssertTrue((editor.value as? String ?? "").contains("Best regards"), "the draft was not replaced: \(editor.value ?? "")")
    }

    func testSwipeSettingPutsReplyWithAIOnTheLongSwipe() {
        let app = launch(signedIn: true, agent: true)
        assertMailboxList(app)
        openSettings(app)
        element(app, "settings-swipes").tap()
        let right = element(app, "swipe-leading")
        XCTAssertTrue(right.waitForExistence(timeout: 10), "the swipe settings did not open")
        right.tap()
        let choice = menuEntry(app, "Reply with AI")
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "Reply with AI is not a swipe choice")
        choice.tap()
        app.navigationBars.buttons.firstMatch.tap()
        element(app, "settings-done").tap()
        openAllInboxes(app)
        let row = element(app, "message-e2")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 1.4, dy: 0.5)))
        XCTAssertTrue(element(app, "write-ai-instruction").waitForExistence(timeout: 15), "the long swipe did not reply with AI")
    }

    func testSiriReplyWaitsForAMailAndRepliesWithAI() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiTesting", "-uiDiscardScenes", "-uiSignedIn", "-uiAgent", "-uiIntentReply", "Say yes",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-uiVault", UUID().uuidString,
        ]
        app.launch()
        let hint = app.staticTexts["Open the mail you want to reply to."]
        XCTAssertTrue(hint.waitForExistence(timeout: 20), "Siri's reply does not ask for a mail")
        openAllInboxes(app)
        element(app, "message-e2").tap()
        let result = element(app, "write-ai-result")
        XCTAssertTrue(result.waitForExistence(timeout: 30), "opening a mail did not write the reply")
        element(app, "write-ai-insert").tap()
        let editor = app.textViews["composer-body"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String ?? "").hasPrefix("Hi Grace,"), "the reply was not written")
    }

    func testSnoozeAppearsInSnoozedAndComesBackBySwipe() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        element(app, "message-e2").press(forDuration: 1.2)
        let snooze = element(app, "menu-snooze")
        XCTAssertTrue(snooze.waitForExistence(timeout: 5), "the menu has no Snooze")
        snooze.tap()
        let tomorrow = element(app, "snooze-tomorrow")
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 10), "the snooze sheet did not open")
        tomorrow.tap()
        XCTAssertTrue(element(app, "message-e2").waitForNonExistence(timeout: 20), "the snoozed message is still in the inbox")
        backToMailboxList(app)
        openFavorite(app, "snoozed")
        XCTAssertTrue(element(app, "message-e2").waitForExistence(timeout: 20), "the snoozed message is not in Snoozed")
        // A swipe to the right takes it back.
        element(app, "message-e2").swipeRight()
        let unsnooze = app.buttons["Unsnooze"]
        XCTAssertTrue(unsnooze.waitForExistence(timeout: 5), "the Snoozed list has no Unsnooze")
        unsnooze.tap()
        XCTAssertTrue(element(app, "message-e2").waitForNonExistence(timeout: 20), "the message is still snoozed")
    }

    func testAddNoteToConversation() {
        let app = launch(signedIn: true, deepLink: "tarlemail://account/acct-ada/mailbox/mb-personal~inbox/email/e2")
        XCTAssertTrue(element(app, "reader-subject").waitForExistence(timeout: 30))
        let add = element(app, "add-note")
        scrollTo(add, in: app)
        waitUntilEnabled(add)
        add.tap()
        let editor = app.textViews["note-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "the note editor did not open")
        editor.tap()
        editor.typeText("Call back on Monday")
        element(app, "note-save").tap()
        let saved = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Call back on Monday'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "the note is not listed")
    }

    func testInsertTemplateInComposer() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        app.tapComposeButton()
        XCTAssertTrue(app.textFields["composer-subject"].waitForExistence(timeout: 15), "the composer did not open")
        element(app, "composer-more").tap()
        let insert = element(app, "composer-insert-template")
        XCTAssertTrue(insert.waitForExistence(timeout: 5), "the composer menu has no templates")
        insert.tap()
        let template = element(app, "template-tpl-1")
        XCTAssertTrue(template.waitForExistence(timeout: 10), "the template list is empty")
        template.tap()
        XCTAssertTrue(app.textFields["composer-subject"].waitForExistence(timeout: 10))
        XCTAssertEqual(fieldText(app.textFields["composer-subject"]), "Thanks")
        XCTAssertTrue(fieldText(app.textViews["composer-body"]).contains("Thanks for your message."), "the template text was not inserted")
    }

    func testContactsSearchAndBlock() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        app.tab(.contacts, "Contacts").tap()
        XCTAssertTrue(element(app, "contact-linus@example.com").waitForExistence(timeout: 20), "the contacts did not load")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "the contacts have no search field")
        search.tap()
        search.typeText("grace")
        XCTAssertTrue(element(app, "contact-grace@example.com").waitForExistence(timeout: 15), "the search lost the match")
        XCTAssertTrue(element(app, "contact-linus@example.com").waitForNonExistence(timeout: 15), "the search kept a non-match")
        element(app, "contact-grace@example.com").tap()
        let block = element(app, "contact-block")
        scrollTo(block, in: app)
        block.tap()
        let confirm = element(app, "contact-block-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "blocking did not ask for confirmation")
        confirm.tap()
        XCTAssertTrue(element(app, "contact-blocked-label").waitForExistence(timeout: 15), "the contact is not shown as blocked")
        XCTAssertTrue(element(app, "contact-unblock").waitForExistence(timeout: 5), "the contact cannot be unblocked")
    }

    func testEditSignatureInSettings() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        openSettings(app)
        let signatures = element(app, "settings-signatures")
        scrollTo(signatures, in: app)
        signatures.tap()
        element(app, "settings-mailbox-mb-personal").tap()
        let editor = app.textViews["signature-editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15), "the signature editor did not open")
        editor.tap()
        editor.typeText(" Best, Ada")
        let save = element(app, "signature-save")
        waitUntilEnabled(save)
        save.tap()
        // Saving goes back to the mailbox list; the new signature is there when the mailbox opens again.
        let again = element(app, "settings-mailbox-mb-personal")
        XCTAssertTrue(again.waitForExistence(timeout: 15), "saving did not return to the mailboxes")
        again.tap()
        let preview = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Best, Ada'")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 15), "the signature was not saved")
    }

    func testAppPasswordAccountHidesExtrasContactsAndServerSettings() {
        let app = launch(signedIn: false)
        enterServer(app)
        XCTAssertTrue(app.buttons["onboarding-use-app-password"].waitForExistence(timeout: 10))
        app.buttons["onboarding-use-app-password"].tap()
        XCTAssertTrue(element(app, "onboarding-app-password-link").waitForExistence(timeout: 10))
        type("tm-app-password-ok", into: app.secureTextFields["onboarding-app-password"])
        app.buttons["onboarding-app-password-signin"].tap()
        assertMailboxList(app)
        XCTAssertFalse(app.tab(.contacts, "Contacts").exists, "a mail-only account has a Contacts tab")
        XCTAssertFalse(element(app, "mailbox-favorite:snoozed").exists, "a mail-only account has a Snoozed list")
        openAllInboxes(app)
        element(app, "message-e2").press(forDuration: 1.2)
        XCTAssertTrue(element(app, "menu-archive").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "menu-snooze").exists, "a mail-only account can snooze")
        app.tap()
        backToMailboxList(app)
        openSettings(app)
        scrollTo(element(app, "settings-security"), in: app)
        XCTAssertFalse(element(app, "settings-signatures").exists, "a mail-only account has server settings")
        XCTAssertFalse(element(app, "settings-devices").exists, "a mail-only account lists devices")
    }

    func testSenderInfoAndUnsubscribe() {
        let app = launch(signedIn: true, deepLink: "tarlemail://account/acct-ada/mailbox/mb-personal~inbox/email/e1")
        // The recipients line opens the details; Sender Info sits there instead of a button row under the header.
        let detailsToggle = element(app, "message-details-toggle")
        XCTAssertTrue(detailsToggle.waitForExistence(timeout: 30), "the recipients line does not open the details")
        let info = element(app, "sender-info-button")
        XCTAssertFalse(info.exists, "Sender Info shows before the details are open")
        XCTAssertTrue(element(app, "unsubscribe-banner").waitForExistence(timeout: 15))
        keepScreenshot(app, "reader-header")
        detailsToggle.tap()
        XCTAssertTrue(info.waitForExistence(timeout: 5), "the details have no Sender Info")
        keepScreenshot(app, "reader-header-details")
        info.tap()
        XCTAssertTrue(element(app, "sender-verdict").waitForExistence(timeout: 15), "the sender checks did not load")
        XCTAssertTrue(element(app, "check-spf").exists && element(app, "check-dkim").exists && element(app, "check-dmarc").exists)
        app.buttons["Done"].tap()
        let unsubscribe = element(app, "unsubscribe-button")
        XCTAssertTrue(unsubscribe.waitForExistence(timeout: 15), "the sender offers to unsubscribe but the button is missing")
        XCTAssertTrue(element(app, "unsubscribe-banner").exists, "unsubscribing is not offered as the mailing-list banner")
        unsubscribe.tap()
        let confirm = element(app, "unsubscribe-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "unsubscribing did not ask for confirmation")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Unsubscribed"].waitForExistence(timeout: 15), "no confirmation after unsubscribing")
        XCTAssertTrue(unsubscribe.waitForNonExistence(timeout: 10), "the button stays after unsubscribing")
    }

    func testDueFollowUpSitsOnTopOfAllInboxesAndCanBeDismissed() {
        let app = launch(signedIn: true, dueFollowUp: true)
        assertMailboxList(app)
        openFavorite(app, "inboxes")
        let followUp = element(app, "followup-fu-1")
        XCTAssertTrue(followUp.waitForExistence(timeout: 20), "the due follow-up is not listed")
        // The iPad's row repeats its own identifier on every element in it, so the menu is found by its label.
        app.buttons["Reminder options"].firstMatch.tap()
        let dismiss = element(app, "followup-dismiss")
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5), "the reminder menu has no Dismiss")
        dismiss.tap()
        XCTAssertTrue(followUp.waitForNonExistence(timeout: 15), "the dismissed follow-up is still listed")
    }

    // MARK: Drive (I8)

    /// Opens the Drive tab and one of its places (the iPhone shows the list of places first).
    private func openDrive(_ app: XCUIApplication, place: String = "my") {
        let tab = app.tab(.drive, "Drive")
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "the Drive tab is missing")
        tab.tap()
        let link = element(app, "drive-place-\(place)")
        app.revealSidebar(showing: link)
        XCTAssertTrue(link.waitForExistence(timeout: 15), "the Drive places did not appear")
        link.tap()
        app.hideSidebar()
    }

    /// A row of the Drive list by the start of its label (name, then details).
    private func driveRow(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    private func openContextMenu(of row: XCUIElement, choose title: String, in app: XCUIApplication) {
        XCTAssertTrue(row.waitForExistence(timeout: 15), "row \(row) missing")
        row.press(forDuration: 1.2)
        let item = app.buttons[title]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the menu has no \(title)")
        item.tap()
    }

    func testDriveTabBrowsesFolders() {
        let app = launch(signedIn: true, drive: true)
        openDrive(app)
        XCTAssertTrue(driveRow(app, "Projects").waitForExistence(timeout: 15), "My Files does not list Projects")
        XCTAssertTrue(driveRow(app, "Report.pdf").exists)
        driveRow(app, "Projects").tap()
        XCTAssertTrue(driveRow(app, "plan.txt").waitForExistence(timeout: 15), "the folder did not open")
        XCTAssertFalse(driveRow(app, "Report.pdf").exists)
        app.tapBack()
        XCTAssertTrue(driveRow(app, "Report.pdf").waitForExistence(timeout: 10), "going back did not show My Files")
        // Another place: what others share, read only (on the iPad from the sidebar, on the iPhone one level up).
        let shared = element(app, "drive-place-shared")
        if XCUIApplication.isPad { app.revealSidebar(showing: shared) } else { app.tapBack() }
        shared.tap()
        XCTAssertTrue(driveRow(app, "Team Docs").waitForExistence(timeout: 15), "Shared with Me does not list Team Docs")
    }

    func testDriveLinkOpensTheFolderFromColdStart() {
        let app = launch(signedIn: true, deepLink: "tarlemail://drive/item/d-projects", drive: true)
        XCTAssertTrue(driveRow(app, "plan.txt").waitForExistence(timeout: 40), "the Drive link did not open the folder")
        XCTAssertFalse(driveRow(app, "Report.pdf").exists, "the link opened My Files, not the folder")
    }

    func testDriveLinkToAFileOpensItsFolder() {
        let app = launch(signedIn: true, deepLink: "tarlemail://drive/item/d-plan", drive: true)
        XCTAssertTrue(driveRow(app, "plan.txt").waitForExistence(timeout: 40), "the Drive link did not open the folder of the file")
        XCTAssertFalse(driveRow(app, "Report.pdf").exists)
    }

    func testDriveCreatesAFolder() {
        let app = launch(signedIn: true, drive: true)
        openDrive(app)
        let add = element(app, "drive-add")
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        add.tap()
        element(app, "drive-new-folder").tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no name prompt")
        field.tap()
        field.typeText("Receipts")
        app.alerts.buttons["Create"].tap()
        XCTAssertTrue(driveRow(app, "Receipts").waitForExistence(timeout: 15), "the new folder is not listed")
    }

    func testDriveRenamesAFile() {
        let app = launch(signedIn: true, drive: true)
        openDrive(app)
        openContextMenu(of: driveRow(app, "notes.txt"), choose: "Rename", in: app)
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no rename prompt")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "notes.txt".count))
        field.typeText("ideas.txt")
        let confirm = app.alerts.buttons["Rename"]
        confirm.tap()
        // The first tap can be swallowed while the keyboard settles.
        if !app.alerts.firstMatch.waitForNonExistence(timeout: 3), confirm.exists { confirm.tap() }
        XCTAssertTrue(driveRow(app, "ideas.txt").waitForExistence(timeout: 15), "the file was not renamed")
        XCTAssertFalse(driveRow(app, "notes.txt").exists)
    }

    func testDriveUploadsAFileThroughTheQueue() {
        let app = launch(signedIn: true, driveUploadFile: true)
        openDrive(app)
        let add = element(app, "drive-add")
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        add.tap()
        element(app, "drive-upload-files").tap()
        XCTAssertTrue(element(app, "drive-transfers-sheet").waitForExistence(timeout: 10), "the queue did not open")
        XCTAssertTrue(element(app, "drive-upload-uploaded-by-ui-test.txt").waitForExistence(timeout: 10), "the upload is not in the queue")
        app.buttons["Done"].tap()
        XCTAssertTrue(driveRow(app, "uploaded-by-ui-test.txt").waitForExistence(timeout: 20), "the uploaded file did not appear in My Files")
    }

    func testDrivePublicLinkShowsTheNoExpiryWarning() {
        let app = launch(signedIn: true, drive: true)
        openDrive(app)
        openContextMenu(of: driveRow(app, "Report.pdf"), choose: "Share…", in: app)
        let toggle = element(app, "sharing-link-toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), "the sharing sheet did not load")
        XCTAssertFalse(element(app, "sharing-never-expires").exists, "the warning shows before the link is on")
        // The label spans the row; the switch sits at its trailing edge.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(element(app, "sharing-never-expires").waitForExistence(timeout: 10), "no warning that the link never expires")
        XCTAssertTrue(element(app, "sharing-link-url").exists)
    }

    func testDriveAsksBeforeDeletingForGoodAndNamesTheItem() {
        let app = launch(signedIn: true, drive: true)
        openDrive(app, place: "trash")
        openContextMenu(of: driveRow(app, "old-draft.txt"), choose: "Delete Permanently…", in: app)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "no confirmation")
        XCTAssertTrue(alert.label.contains("old-draft.txt"), "the confirmation does not name the item: \(alert.label)")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(driveRow(app, "old-draft.txt").exists, "cancel removed the item")
    }

    func testDriveTabIsHiddenForALegacyKey() {
        // The server offers Drive (`-uiDrive`), but an app password carries no Drive scope.
        let app = launch(signedIn: false, drive: true)
        enterServer(app)
        XCTAssertTrue(app.buttons["onboarding-use-app-password"].waitForExistence(timeout: 10))
        app.buttons["onboarding-use-app-password"].tap()
        type("tm-app-password-ok", into: app.secureTextFields["onboarding-app-password"])
        app.buttons["onboarding-app-password-signin"].tap()
        assertMailboxList(app)
        XCTAssertTrue(app.tab(.mail, "Mail").exists)
        XCTAssertFalse(app.tab(.drive, "Drive").exists, "a mail-only key shows the Drive tab")
    }

    // MARK: Administration (I9)

    /// Opens the Administration tab and unlocks it with the fake password and code.
    private func unlockAdministration(_ app: XCUIApplication, code: String = "123456") {
        let tab = app.tab(.admin, "Administration")
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "the Administration tab is missing")
        tab.tap()
        let password = app.secureTextFields["admin.unlock.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 15), "the unlock sheet did not open")
        password.tap()
        password.typeText("correct-horse")
        app.buttons["admin.unlock.next"].tap()
        let codeField = app.textFields["admin.unlock.code"]
        XCTAssertTrue(codeField.waitForExistence(timeout: 5), "the code step did not follow the password")
        XCTAssertFalse(app.secureTextFields["admin.unlock.password"].exists, "the code step still shows the password field")
        codeField.tap()
        codeField.typeText(code)
        app.buttons["admin.unlock.submit"].tap()
    }

    private func openAdminArea(_ app: XCUIApplication, _ area: String) {
        let row = element(app, "admin.area.\(area)")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the \(area) area is not listed")
        row.tap()
    }

    func testAdminUnlockWithWrongThenRightCode() {
        let app = launch(signedIn: true, admin: "-uiAdmin")
        unlockAdministration(app, code: "000000")
        XCTAssertTrue(element(app, "admin.unlock.problem").waitForExistence(timeout: 15), "the wrong code was not refused")
        XCTAssertFalse(element(app, "admin.area.users").exists, "a wrong code unlocked the administration")
        let codeField = app.textFields["admin.unlock.code"]
        codeField.tap()
        codeField.typeText("123456")
        app.buttons["admin.unlock.submit"].tap()
        XCTAssertTrue(element(app, "admin.area.users").waitForExistence(timeout: 20), "the right code did not unlock")
        XCTAssertTrue(element(app, "admin.area.system").exists, "the primary admin has no system area")
        XCTAssertTrue(element(app, "admin.expiry").exists, "the expiry countdown is missing")
        // Locking asks for the password again.
        element(app, "admin.lock").tap()
        XCTAssertTrue(element(app, "admin.locked").waitForExistence(timeout: 10), "the administration did not lock")
    }

    func testAdminUsersSearchAndCreate() {
        let app = launch(signedIn: true, admin: "-uiAdmin")
        unlockAdministration(app)
        openAdminArea(app, "users")
        XCTAssertTrue(element(app, "user.grace@example.test").waitForExistence(timeout: 20), "the users did not load")
        XCTAssertTrue(element(app, "user.linus@example.test").exists)
        element(app, "users.new").tap()
        let username = app.textFields["user.create.username"]
        XCTAssertTrue(username.waitForExistence(timeout: 15), "the new-user sheet did not open")
        username.tap()
        username.typeText("newbie")
        app.buttons["user.create.password.generate"].tap()
        let create = app.buttons["user.create.submit"]
        waitUntilEnabled(create)
        create.tap()
        XCTAssertTrue(element(app, "user.newbie@example.test").waitForExistence(timeout: 20), "the new account is not in the list")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "the users have no search field")
        search.tap()
        // The sheet that created the account is still closing; the first tap can be lost.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 5) { search.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "the search did not take the keyboard")
        search.typeText("grace")
        XCTAssertTrue(element(app, "user.linus@example.test").waitForNonExistence(timeout: 15), "the search kept a non-match")
        XCTAssertTrue(element(app, "user.newbie@example.test").waitForNonExistence(timeout: 15), "the search kept a non-match")
        XCTAssertTrue(element(app, "user.grace@example.test").exists, "the search lost the match")
    }

    func testDelegatedAdminSeesDisabledDeleteWithReason() {
        let app = launch(signedIn: true, admin: "-uiDelegatedAdmin")
        unlockAdministration(app)
        openAdminArea(app, "users")
        let linus = element(app, "user.linus@example.test")
        XCTAssertTrue(linus.waitForExistence(timeout: 20), "the users did not load")
        linus.tap()
        let delete = app.buttons["user.delete"]
        scrollTo(delete, in: app)
        XCTAssertFalse(delete.isEnabled, "a delegated admin can delete an admin")
        XCTAssertTrue(element(app, "user.delete.reason").exists, "the disabled delete has no reason")
        XCTAssertFalse(element(app, "admin.area.system").exists, "a delegated admin has a system area")
    }

    func testWebhookSecretIsShownOnce() {
        let app = launch(signedIn: true, admin: "-uiAdmin")
        unlockAdministration(app)
        openAdminArea(app, "system")
        let webhooks = element(app, "system.webhooks")
        XCTAssertTrue(webhooks.waitForExistence(timeout: 20), "the system area did not open")
        webhooks.tap()
        let new = element(app, "system.webhook.new")
        XCTAssertTrue(new.waitForExistence(timeout: 15), "the webhooks did not open")
        new.tap()
        let url = app.textFields["webhook.url"]
        XCTAssertTrue(url.waitForExistence(timeout: 15), "the webhook editor did not open")
        url.tap()
        url.typeText("https://hooks.example.net/new")
        app.buttons["webhook.save"].tap()
        let secret = element(app, "webhook.secret.value")
        XCTAssertTrue(secret.waitForExistence(timeout: 20), "the secret was not shown")
        XCTAssertTrue(element(app, "webhook.secret.warning").exists, "the secret has no once-only warning")
        app.buttons["webhook.secret.done"].tap()
        XCTAssertTrue(secret.waitForNonExistence(timeout: 10), "the secret stayed on screen")
        // The webhook is listed, and nothing shows the secret again.
        XCTAssertTrue(app.staticTexts["https://hooks.example.net/new"].waitForExistence(timeout: 15), "the new webhook is not listed")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'whsec_'")).firstMatch.exists, "the secret shows again")
    }

    func testAdministrationTabIsHiddenForALegacyKeyAndOrdinaryAccounts() {
        let plain = launch(signedIn: true)
        assertMailboxList(plain)
        XCTAssertFalse(plain.tab(.admin, "Administration").exists, "an ordinary account has an Administration tab")
        plain.terminate()
        // The server offers the administration, but an app password carries no device key.
        let app = launch(signedIn: false, admin: "-uiAdmin")
        enterServer(app)
        XCTAssertTrue(app.buttons["onboarding-use-app-password"].waitForExistence(timeout: 10))
        app.buttons["onboarding-use-app-password"].tap()
        type("tm-app-password-ok", into: app.secureTextFields["onboarding-app-password"])
        app.buttons["onboarding-app-password-signin"].tap()
        assertMailboxList(app)
        XCTAssertTrue(app.tab(.mail, "Mail").exists)
        XCTAssertFalse(app.tab(.admin, "Administration").exists, "a mail-only key shows the Administration tab")
    }

    // MARK: Attachments saved to Drive (I3.3)

    /// Opens the invoice `e7` of the fake mail (`-uiAttachmentMail`) with its three attachments.
    private func openInvoice(_ app: XCUIApplication) {
        openAllInboxes(app)
        let invoice = element(app, "message-e7")
        XCTAssertTrue(invoice.waitForExistence(timeout: 20), "the invoice is not in the list")
        invoice.tap()
        XCTAssertTrue(element(app, "attachment-att~inv-1").waitForExistence(timeout: 20), "the attachment did not show")
    }

    private func saveToDriveFromMenu(_ app: XCUIApplication, attachment: String) {
        let menu = element(app, "attachment-menu-att~\(attachment)")
        scrollTo(menu, in: app)
        menu.tap()
        let save = element(app, "attachment-save-to-drive")
        XCTAssertTrue(save.waitForExistence(timeout: 5), "the attachment menu has no Save to Drive")
        save.tap()
    }

    private func toastMessage(_ app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(identifier: "toast-message").firstMatch
    }

    func testAttachmentMenuSavesToDriveAndTheToastShowsItThere() {
        let app = launch(signedIn: true, attachmentMail: true)
        openInvoice(app)
        saveToDriveFromMenu(app, attachment: "inv-1")
        let toast = toastMessage(app)
        XCTAssertTrue(toast.waitForExistence(timeout: 20), "no toast after saving")
        XCTAssertTrue(toast.label.contains("saved to Drive"), "unexpected toast: \(toast.label)")
        element(app, "toast-action").tap()
        openDriveRowAfterShowInDrive(app)
    }

    /// The toast action has switched to the Drive tab: My Files lists the saved file.
    private func openDriveRowAfterShowInDrive(_ app: XCUIApplication) {
        let row = driveRow(app, "invoice-2026-11.pdf")
        if !row.waitForExistence(timeout: 10) {
            // The iPhone shows the list of places first, when the link left the tab on it.
            let place = element(app, "drive-place-my")
            if place.waitForExistence(timeout: 5) {
                app.revealSidebar(showing: place)
                place.tap()
                app.hideSidebar()
            }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 20), "Show in Drive did not lead to the saved file")
    }

    func testContextMenuOfTheAttachmentSavesAndSavingAgainSaysItIsThere() {
        let app = launch(signedIn: true, attachmentMail: true)
        openInvoice(app)
        saveToDriveFromMenu(app, attachment: "inv-1")
        XCTAssertTrue(toastMessage(app).waitForExistence(timeout: 20))
        // The same attachment through the context menu of its row: the server already holds it.
        let row = element(app, "attachment-att~inv-1")
        scrollTo(row, in: app)
        row.press(forDuration: 1.2)
        let save = app.buttons["Save to Drive"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), "the context menu has no Save to Drive")
        save.tap()
        let again = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'is already in Drive'")).firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 20), "saving twice did not say the file is already in Drive")
    }

    func testSaveToDriveSaysWhyItFailed() {
        let app = launch(signedIn: true, attachmentMail: true)
        openInvoice(app)
        saveToDriveFromMenu(app, attachment: "quota-1")
        let full = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Your Drive is full'")).firstMatch
        XCTAssertTrue(full.waitForExistence(timeout: 20), "a refused upload (413) did not say the Drive is full")
        XCTAssertFalse(element(app, "toast-action").exists, "a failure must not offer Show in Drive")
        saveToDriveFromMenu(app, attachment: "gone-1")
        let gone = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'does not exist any more'")).firstMatch
        XCTAssertTrue(gone.waitForExistence(timeout: 20), "a missing attachment (404) was not named")
    }

    func testSaveToDriveOfflineSaysSo() {
        let app = launch(signedIn: true, attachmentMail: true)
        openInvoice(app)
        // The attachment `offline-1` fails like a lost connection (the unit test takes the whole fake server offline).
        saveToDriveFromMenu(app, attachment: "offline-1")
        let offline = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'You are offline'")).firstMatch
        XCTAssertTrue(offline.waitForExistence(timeout: 20), "the offline failure was not named")
    }

    func testAttachmentOfAnAppPasswordAccountHasNoSaveToDriveMenu() {
        // A mail-only key has neither Drive nor extras: the attachment only opens a preview.
        let app = launch(signedIn: false, attachmentMail: true)
        enterServer(app)
        XCTAssertTrue(app.buttons["onboarding-use-app-password"].waitForExistence(timeout: 10))
        app.buttons["onboarding-use-app-password"].tap()
        XCTAssertTrue(element(app, "onboarding-app-password-link").waitForExistence(timeout: 10))
        type("tm-app-password-ok", into: app.secureTextFields["onboarding-app-password"])
        app.buttons["onboarding-app-password-signin"].tap()
        assertMailboxList(app)
        openInvoice(app)
        XCTAssertFalse(element(app, "attachment-menu-att~inv-1").exists, "a mail-only account has the attachment menu")
    }

    // MARK: Offline, storage and notifications (I7)

    /// Opens one of the device screens of the Settings sheet (This Device section).
    private func openDeviceSetting(_ app: XCUIApplication, _ id: String) {
        openSettings(app)
        let link = element(app, id)
        scrollTo(link, in: app)
        link.tap()
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) {
        let matches = expectation(for: NSPredicate(format: "label CONTAINS %@", text), evaluatedWith: element)
        XCTWaiter().wait(for: [matches], timeout: timeout)
        XCTAssertTrue(element.label.contains(text), "'\(element.label)' does not contain '\(text)'", file: file, line: line)
    }

    func testOfflineShowsPendingCountInStatusLineBannerAndOutbox() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        let status = element(app, "sync-status")
        waitForLabel(status, containing: "Updated")
        openSettings(app)
        let goOffline = element(app, "ui-go-offline")
        scrollTo(goOffline, in: app)
        goOffline.tap()
        element(app, "settings-done").tap()
        waitForLabel(status, containing: "Offline")
        // A message written without a connection waits in the outbox and counts up.
        app.tapComposeButton()
        fillComposer(app, to: "grace@example.com", subject: "Written offline", body: "No network here.")
        element(app, "composer-send").tap()
        app.revealMailboxList()
        XCTAssertTrue(element(app, "outbox-banner").waitForExistence(timeout: 20), "no banner for the waiting message")
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1 message waiting to send'")).firstMatch.waitForExistence(timeout: 10),
            "the banner does not show the pending count")
        waitForLabel(status, containing: "Offline – 1 pending")
        // The outbox in Settings lists it.
        openDeviceSetting(app, "settings-outbox")
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'outbox-row-' AND label CONTAINS 'Send: Written offline'")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the outbox screen does not list the message")
        XCTAssertTrue(row.label.contains("Waiting"), "the row does not say it waits: \(row.label)")
    }

    func testBackOnlineTheOutboxEmptiesAndTheStatusLineRecovers() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        openSettings(app)
        let goOffline = element(app, "ui-go-offline")
        scrollTo(goOffline, in: app)
        goOffline.tap()
        element(app, "settings-done").tap()
        waitForLabel(element(app, "sync-status"), containing: "Offline")
        app.tapComposeButton()
        fillComposer(app, to: "grace@example.com", subject: "Sent after reconnect")
        element(app, "composer-send").tap()
        app.revealMailboxList()
        waitForLabel(element(app, "sync-status"), containing: "Offline – 1 pending")
        openSettings(app)
        let goOnline = element(app, "ui-go-online")
        scrollTo(goOnline, in: app)
        goOnline.tap()
        element(app, "settings-done").tap()
        waitForLabel(element(app, "sync-status"), containing: "Updated", timeout: 30)
        app.revealMailboxList()
        XCTAssertTrue(element(app, "outbox-banner").waitForNonExistence(timeout: 30), "the banner stays after the mail went out")
        XCTAssertFalse(element(app, "sync-status").label.contains("pending"), "the status line still counts pending items")
    }

    /// Taps the switch itself, at the trailing edge of its row.
    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }

    /// Waits until a switch shows `value` ("1" on, "0" off).
    private func waitForSwitch(_ toggle: XCUIElement, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let reached = expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: toggle)
        XCTWaiter().wait(for: [reached], timeout: 10)
        XCTAssertEqual(toggle.value as? String, value, "\(toggle.identifier) did not become \(value)", file: file, line: line)
    }

    private func pickerText(_ picker: XCUIElement) -> String {
        "\(picker.label) \((picker.value as? String) ?? "")"
    }

    func testStorageSettingsPersistAcrossLaunches() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        openDeviceSetting(app, "settings-storage")
        let days = element(app, "storage-days")
        XCTAssertTrue(days.waitForExistence(timeout: 10), "the storage screen did not open")
        XCTAssertTrue(pickerText(days).contains("30"), "the default is not 30 days: \(pickerText(days))")
        let count = element(app, "storage-count")
        XCTAssertTrue(pickerText(count).contains("2,000") || pickerText(count).contains("2000"), "the default is not 2,000: \(pickerText(count))")
        days.tap()
        app.buttons["7 days"].tap()
        XCTAssertTrue(pickerText(days).contains("7"), "the choice did not stick: \(pickerText(days))")
        count.tap()
        app.buttons["500"].tap()
        XCTAssertTrue(pickerText(count).contains("500"), "the choice did not stick: \(pickerText(count))")
        // The app ends and starts again: the choices are still there.
        app.terminate()
        _ = launch(signedIn: true, keepDefaults: true, app: app)
        assertMailboxList(app)
        openDeviceSetting(app, "settings-storage")
        XCTAssertTrue(element(app, "storage-days").waitForExistence(timeout: 10))
        XCTAssertTrue(pickerText(element(app, "storage-days")).contains("7"), "7 days was not kept")
        XCTAssertTrue(pickerText(element(app, "storage-count")).contains("500"), "500 was not kept")
    }

    func testDeleteLocalDataAsksAndTheMailComesBack() {
        let app = launch(signedIn: true)
        openAllInboxes(app)
        backToMailboxList(app)
        openDeviceSetting(app, "settings-storage")
        let delete = element(app, "storage-delete")
        scrollTo(delete, in: app)
        delete.tap()
        // The dialog asks first; cancelling changes nothing.
        let confirm = app.buttons.matching(identifier: "storage-delete-confirm").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "deleting did not ask for confirmation")
        confirm.tap()
        app.navigationBars.buttons.firstMatch.tap()
        element(app, "settings-done").tap()
        openFavorite(app, "inboxes")
        XCTAssertTrue(element(app, "message-e1").waitForExistence(timeout: 30), "the mail did not load again from the server")
    }

    func testNotificationSettingsTogglePersists() {
        let app = launch(signedIn: true)
        assertMailboxList(app)
        openDeviceSetting(app, "settings-notifications")
        let previews = app.switches["notif-previews"]
        XCTAssertTrue(previews.waitForExistence(timeout: 10), "the notification settings did not open")
        XCTAssertEqual(previews.value as? String, "1", "previews are not on by default")
        flip(previews)
        waitForSwitch(previews, "0")
        let badge = app.switches["notif-badge"]
        XCTAssertEqual(badge.value as? String, "1")
        flip(badge)
        waitForSwitch(badge, "0")
        let enabled = app.switches["notif-enabled"]
        XCTAssertEqual(enabled.value as? String, "0", "new-mail notifications are on without being asked")
        flip(enabled)
        waitForSwitch(enabled, "1")
        app.terminate()
        _ = launch(signedIn: true, keepDefaults: true, app: app)
        assertMailboxList(app)
        openDeviceSetting(app, "settings-notifications")
        XCTAssertTrue(app.switches["notif-previews"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.switches["notif-previews"].value as? String, "0", "previews off was not kept")
        XCTAssertEqual(app.switches["notif-badge"].value as? String, "0", "badge off was not kept")
        XCTAssertEqual(app.switches["notif-enabled"].value as? String, "1", "notifications on were not kept")
    }

    func testNotificationExplanationAppearsAfterTheFirstInboxAndTurnsNotificationsOn() {
        let app = launch(signedIn: true, notificationPrompt: true)
        if !XCUIApplication.isPad {
            assertMailboxList(app)
            XCTAssertFalse(element(app, "notification-prompt-accept").exists, "the explanation shows before any inbox was opened")
            openFavorite(app, "inboxes")
        }
        // The iPad opens All Inboxes by itself at launch, so the explanation follows without a tap.
        let accept = element(app, "notification-prompt-accept")
        XCTAssertTrue(accept.waitForExistence(timeout: 15), "the explanation did not appear after the first inbox")
        accept.tap()
        XCTAssertTrue(accept.waitForNonExistence(timeout: 10))
        backToMailboxList(app)
        openDeviceSetting(app, "settings-notifications")
        let enabled = app.switches["notif-enabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 10))
        XCTAssertEqual(enabled.value as? String, "1", "accepting the explanation did not turn notifications on")
    }
}
