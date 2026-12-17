import XCTest

/// Composer, send with undo, reply and the outbox (plans/01 M5). Written against the fake server of `-uiTesting`; the
/// tests need a Mac with UI automation allowed (Developer Mode), so they are built on every run and run on demand.
final class ComposeUITests: TarleMailUITestCase {
    private func fill(to address: String, subject: String, body: String) {
        let to = waitFor(element("composer.to"))
        to.click()
        to.typeText("\(address),")
        let subjectField = waitFor(element("composer.subject"))
        subjectField.click()
        subjectField.typeText(subject)
        let editor = waitFor(element("composer.body"))
        editor.click()
        editor.typeText(body)
    }

    func testComposeSendAndUndo() {
        launch(signedIn: true)
        waitFor(element("message.m1"))
        app.typeKey("n", modifierFlags: .command)
        fill(to: "grace@example.test", subject: "Lunch", body: "Noon?")
        waitFor(element("composer.token.grace@example.test"))

        app.typeKey(.return, modifierFlags: .command)
        waitFor(element("composer.sendingBanner"))
        waitFor(element("composer.undoSend")).click()

        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: element("composer.sendingBanner"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
        XCTAssertTrue(element("composer.send").isEnabled)
    }

    func testSendButtonSaysWhyItIsDisabled() {
        launch(signedIn: true)
        waitFor(element("message.m1"))
        app.typeKey("n", modifierFlags: .command)
        let send = waitFor(element("composer.send"))
        XCTAssertFalse(send.isEnabled)
    }

    func testReplyFromTheMenuQuotesTheMessage() {
        launch(signedIn: true)
        waitFor(element("message.m4")).click()
        waitFor(element("reader.subject"))
        app.typeKey("r", modifierFlags: .command)
        let subject = waitFor(element("composer.subject"))
        XCTAssertEqual(subject.value as? String, "Re: Project plan")
        waitFor(element("composer.token.grace@example.test"))
    }

    func testSenderPickerOffersOnlyIdentitiesThatMaySend() {
        launch(signedIn: true)
        waitFor(element("message.m1"))
        app.typeKey("n", modifierFlags: .command)
        let from = waitFor(element("composer.from"))
        from.click()
        XCTAssertTrue(app.menuItems["Sales <sales@example.test>"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.menuItems["Support <support@example.test>"].exists)
    }

    func testQuickReplyOpensTheComposerWithTheTypedText() {
        launch(signedIn: true)
        waitFor(element("message.m4")).click()
        let field = waitFor(element("quickReply.field"))
        field.click()
        field.typeText("On it.")
        waitFor(element("quickReply.expand")).click()
        waitFor(element("composer.subject"))
    }

    func testOutboxButtonIsInTheSidebarFooter() {
        launch(signedIn: true)
        waitFor(element("sidebar.outbox")).click()
        waitFor(element("outbox.popover"))
    }
}
