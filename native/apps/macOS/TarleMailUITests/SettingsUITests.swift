import XCTest

/// The tabs of the Settings window (plans/01 M6.7) against the fake server of `-uiTesting`.
final class SettingsUITests: TarleMailUITestCase {
    private func openSettings() {
        waitFor(element("message.m1"))
        app.typeKey(",", modifierFlags: .command)
        waitFor(element("settings"))
    }

    func testTheServerTabsAreThereForAFullDeviceKey() {
        launch(signedIn: true)
        openSettings()
        for title in ["Accounts", "General", "Notifications", "Reading", "Compose", "Signatures", "Auto-Reply", "Rules", "Forwarding", "Spam & Trash", "Devices", "Security", "Keyboard", "Storage"] {
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5), "Missing tab \(title)")
        }
    }

    func testGeneralOffersTheLocalChoicesAndTheTimeZone() {
        launch(signedIn: true)
        openSettings()
        app.buttons["General"].click()
        waitFor(element("settings.markRead"))
        waitFor(element("settings.previewLines"))
        waitFor(element("settings.timeZone"))
    }

    func testNotificationsAndStorageOfferTheirChoices() {
        launch(signedIn: true)
        openSettings()
        app.buttons["Notifications"].click()
        waitFor(element("settings.notifications.preview"))
        waitFor(element("settings.notifications.badge"))
        app.buttons["Storage"].click()
        waitFor(element("settings.storage.days"))
        waitFor(element("settings.storage.count"))
        waitFor(element("settings.storage.delete"))
    }

    func testReadingShowsTheRemoteContentModeAndTheRememberedSenders() {
        launch(signedIn: true)
        openSettings()
        app.buttons["Reading"].click()
        waitFor(element("settings.remoteMode"))
        waitFor(element("settings.forget.news@example.net")).click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("settings.forget.news@example.net"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
    }

    func testComposeManagesTemplates() {
        launch(signedIn: true)
        openSettings()
        app.buttons["Compose"].click()
        waitFor(element("settings.undoDelay"))
        waitFor(element("settings.template.tpl-1"))
        waitFor(element("settings.template.add")).click()
        let title = waitFor(element("settings.template.title"))
        title.click()
        title.typeText("Follow up")
        let body = waitFor(element("settings.template.body"))
        body.click()
        body.typeText("Just checking in.")
        waitFor(element("settings.template.save")).click()
        waitFor(app.staticTexts["Follow up"])
    }

    func testTheSignatureOfAMailboxIsEditedAndSaved() {
        launch(signedIn: true)
        openSettings()
        app.buttons["Signatures"].click()
        let editor = waitFor(element("settings.signature.editor"))
        waitFor(element("settings.signature.preview"))
        editor.click()
        editor.typeText(" Regards")
        waitFor(element("settings.signature.save")).click()
        waitFor(element("settings.saved"))
    }

    func testAutoReplyIsSavedPerMailbox() {
        launch(signedIn: true)
        openSettings()
        app.buttons["Auto-Reply"].click()
        waitFor(element("settings.autoReply.toggle")).click()
        let subject = waitFor(element("settings.autoReply.subject"))
        subject.click()
        subject.typeText("Away")
        waitFor(element("settings.autoReply.save")).click()
        waitFor(element("settings.saved"))
    }

    func testRulesCanBeAddedPerMailbox() {
        launch(signedIn: true)
        openSettings()
        app.buttons["Rules"].click()
        waitFor(element("settings.rule.add")).click()
        let value = waitFor(element("settings.rule.value"))
        value.click()
        value.typeText("newsletter")
        waitFor(element("settings.rule.save")).click()
        waitFor(app.staticTexts["If the address contains “newsletter”"])
    }

    func testDevicesCanBeRevoked() {
        launch(signedIn: true)
        openSettings()
        app.buttons["Devices"].click()
        waitFor(element("settings.device.revoke.key-2")).click()
        waitFor(element("settings.device.confirmRevoke")).click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("settings.device.key-2"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
    }

    func testSecurityLinksToTheWebApp() {
        launch(signedIn: true)
        openSettings()
        app.buttons["Security"].click()
        waitFor(element("settings.security.password"))
        waitFor(element("settings.security.appPasswords"))
    }

    func testWithoutAnAccountOnlyTheLocalTabsAreThere() {
        // The tabs of an app-password account are the same four; the window of the onboarding stands in for it here.
        launch(signedIn: false)
        waitFor(element("onboarding.server"))
        app.typeKey(",", modifierFlags: .command)
        waitFor(element("settings"))
        XCTAssertTrue(app.buttons["Keyboard"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Signatures"].exists)
        XCTAssertFalse(app.buttons["Devices"].exists)
    }
}
