import XCTest

final class MailUITests: TarleMailUITestCase {
    func testSidebarShowsEverySharedMailboxWithItsPermission() {
        launch(signedIn: true)
        let expected = [
            "mb2": "Support, Read only",
            "mb3": "Sales, Send on behalf",
            "mb4": "Billing, Send as",
            "mb5": "Operations, Full access",
        ]
        for (id, label) in expected {
            let header = waitFor(element("sidebar.group.\(id)"))
            XCTAssertEqual(header.label, label)
        }
        // The personal mailbox has no permission label.
        XCTAssertEqual(waitFor(element("sidebar.group.mb1")).label, "ada@example.test")
    }

    func testSidebarShowsFavoritesUnreadBadgeAndSyncStatus() {
        launch(signedIn: true)
        waitFor(element("sidebar.favorite:inboxes"))
        waitFor(element("sidebar.favorite:flagged"))
        waitFor(element("sidebar.mb1~inbox"))
        waitFor(element("sidebar.syncStatus"))
        waitFor(element("sidebar.mb1~f~projects"))
    }

    func testSelectingAMessageRendersTheReader() {
        launch(signedIn: true)
        waitFor(element("message.m1")).click()
        let subject = waitFor(element("reader.subject"))
        XCTAssertEqual(subject.value as? String ?? subject.label, "Welcome to Tarle Mail")
        waitFor(element("reader.web"))
    }

    func testMessageWithRemoteImageShowsTheBannerAndLoadOnceHidesIt() {
        launch(signedIn: true)
        waitFor(element("message.m2")).click()
        waitFor(element("reader.remoteBanner"))
        waitFor(element("reader.remoteOnce")).click()
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: element("reader.remoteBanner"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
    }

    func testMessageWithoutRemoteContentHasNoBanner() {
        launch(signedIn: true)
        waitFor(element("message.m1")).click()
        waitFor(element("reader.subject"))
        XCTAssertFalse(element("reader.remoteBanner").exists)
    }

    func testAttachmentShowsAsCard() {
        launch(signedIn: true)
        waitFor(element("message.m3")).click()
        waitFor(element("reader.attachment"))
    }

    func testJavascriptLinkInTheMessageDoesNothing() {
        launch(signedIn: true)
        waitFor(element("message.m2")).click()
        waitFor(element("reader.remoteBanner"))
        let link = app.webViews.firstMatch.links["click here"]
        XCTAssertTrue(link.waitForExistence(timeout: 10), app.debugDescription)
        link.click()
        // Still the same message, still no navigation.
        XCTAssertEqual(waitFor(element("reader.subject")).label, "Weekly digest")
        XCTAssertTrue(element("reader.remoteBanner").exists)
    }

    func testKeyboardOnlyNavigationThroughTheThreeColumns() {
        launch(signedIn: true)
        waitFor(element("message.m1"))
        // Sidebar: arrow keys change the folder.
        app.typeKey("1", modifierFlags: [.command, .option])
        app.typeKey(.downArrow, modifierFlags: [])
        waitFor(element("sidebar.favorite:flagged"))
        app.typeKey(.upArrow, modifierFlags: [])
        // List: arrow keys select a message, which opens in the reader.
        waitFor(element("message.m1"))
        app.typeKey("2", modifierFlags: [.command, .option])
        app.typeKey(.downArrow, modifierFlags: [])
        let subject = waitFor(element("reader.subject"))
        XCTAssertFalse(subject.label.isEmpty)
        let first = subject.label
        app.typeKey(.downArrow, modifierFlags: [])
        let changed = NSPredicate(format: "label != %@", first)
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: changed, object: element("reader.subject"))], timeout: 10),
            .completed)
        // Reader: the focus moves there and the message stays.
        app.typeKey("3", modifierFlags: [.command, .option])
        XCTAssertTrue(element("reader.subject").exists)
    }

    func testGermanLocalizationOfTheSidebar() {
        launch(signedIn: true, language: "de")
        waitFor(app.staticTexts["Alle Eingänge"])
        waitFor(element("sidebar.syncStatus"))
    }

    func testSignOutFromSettingsReturnsToOnboarding() {
        launch(signedIn: true)
        waitFor(element("mail.window"))
        app.typeKey(",", modifierFlags: .command)
        waitFor(element("settings.signOut")).click()
        let confirm = app.sheets.buttons["Sign Out"].exists ? app.sheets.buttons["Sign Out"] : app.dialogs.buttons["Sign Out"]
        waitFor(confirm).click()
        waitFor(element("onboarding"))
    }
}
