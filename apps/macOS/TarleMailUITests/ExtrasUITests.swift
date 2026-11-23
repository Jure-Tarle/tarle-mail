import XCTest

/// Snooze, follow-ups, notes, sender info and unsubscribe (plans/01 M6.1 to M6.5). Written against the fake server of
/// `-uiTesting`; these run on a Mac of their own, never on a machine somebody is working on.
final class ExtrasUITests: TarleMailUITestCase {
    private func disappears(_ element: XCUIElement, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: timeout), .completed, file: file, line: line)
    }

    private func menuItem(_ identifier: String) -> XCUIElement {
        app.menuItems.matching(identifier: identifier).firstMatch
    }

    // MARK: Snooze

    func testSnoozeFromTheToolbarMenuShowsTheNoticeAndTheSnoozedList() {
        launch(signedIn: true)
        waitFor(element("message.m1")).click()
        waitFor(element("toolbar.snooze")).click()
        waitFor(menuItem("snooze.tomorrow")).click()
        waitFor(element("notice"))
        waitFor(element("sidebar.favorite:snoozed")).click()
        waitFor(element("message.m1"))
    }

    func testSnoozeOffersAMenuInTheMessageMenuAndTheContextMenu() {
        launch(signedIn: true)
        waitFor(element("message.m1")).click()
        app.menuBars.menuBarItems["Message"].click()
        XCTAssertTrue(app.menuBars.menuItems["Snooze"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])

        element("message.m1").rightClick()
        XCTAssertTrue(app.menuItems["Snooze"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
    }

    func testPickingADateOpensThePopover() {
        launch(signedIn: true)
        waitFor(element("message.m1")).click()
        waitFor(element("toolbar.snooze")).click()
        waitFor(menuItem("snooze.pickDate")).click()
        waitFor(element("snooze.confirm")).click()
        waitFor(element("notice"))
    }

    func testTheSnoozedListOffersUnsnooze() {
        launch(signedIn: true)
        waitFor(element("message.m3")).click()
        waitFor(element("toolbar.snooze")).click()
        waitFor(menuItem("snooze.tomorrow")).click()
        waitFor(element("sidebar.favorite:snoozed")).click()
        waitFor(element("message.m3")).click()
        waitFor(element("toolbar.snooze")).click()
        waitFor(menuItem("snooze.unsnooze")).click()
        disappears(element("message.m3"))
    }

    // MARK: Follow-ups

    func testDueFollowUpsShowOnTopOfAllInboxesAndCanBeDismissed() {
        launch(signedIn: true, extraArguments: ["-uiTestingDueFollowUp"])
        waitFor(element("followups"))
        waitFor(element("followup.menu.fu-1")).click()
        waitFor(menuItem("followup.dismiss")).click()
        disappears(element("followups"))
    }

    func testTheComposerOffersTemplatesAndAReminder() {
        launch(signedIn: true)
        waitFor(element("toolbar.new")).click()
        waitFor(element("composer.templates")).click()
        waitFor(menuItem("composer.template.tpl-1")).click()
        waitFor(element("composer.followUp")).click()
        app.typeKey(.escape, modifierFlags: [])
    }

    // MARK: Notes

    func testNotesInspectorOpensWithOptionCommandIAndTakesANote() {
        launch(signedIn: true)
        waitFor(element("message.m1")).click()
        app.typeKey("i", modifierFlags: [.command, .option])
        waitFor(element("notes"))
        waitFor(element("notes.add")).click()
        let editor = waitFor(element("note.editor"))
        editor.click()
        editor.typeText("Call back tomorrow")
        waitFor(element("note.save")).click()
        waitFor(app.staticTexts["Call back tomorrow"])
        app.typeKey("i", modifierFlags: [.command, .option])
        disappears(element("notes"))
    }

    // MARK: Reader header

    func testSenderInfoPopoverShowsTheVerdictAndTheChecks() {
        launch(signedIn: true)
        waitFor(element("message.m2")).click()
        waitFor(element("reader.senderInfo")).click()
        waitFor(element("senderInfo.verdict"))
        waitFor(element("senderInfo.check.dmarc"))
    }

    func testUnsubscribeAsksBeforeItActs() {
        launch(signedIn: true)
        waitFor(element("message.m2")).click()
        waitFor(element("reader.unsubscribe")).click()
        waitFor(element("reader.unsubscribe.trash"))
        waitFor(element("reader.unsubscribe.confirm")).click()
        waitFor(element("notice"))
        disappears(element("reader.unsubscribe"))
    }

    func testSentMailShowsHowOftenItWasOpened() {
        launch(signedIn: true)
        waitFor(element("sidebar.favorite:sent")).click()
        waitFor(element("message.m5")).click()
        waitFor(element("reader.opens"))
    }
}
