import XCTest

/// The administration (plans/01 M9) against the fake server of `-uiTesting`: `-uiTestingAdmin` signs in the primary admin,
/// `-uiTestingDelegatedAdmin` an admin with user and domain rights. The fake code is `123456`, the password `secret`.
/// These tests take over the screen; they are written to compile and run on the owner's Mac, not in the agent runs.
final class AdminUITests: TarleMailUITestCase {
    private func unlock(code: String = "123456", wait area: String = "users.table") {
        waitFor(element("sidebar.admin")).click()
        let password = waitFor(element("admin.unlock.password"))
        password.click()
        password.typeText("secret")
        let field = waitFor(element("admin.unlock.code"))
        field.click()
        field.typeText(code)
        waitFor(element("admin.unlock.submit")).click()
        if code == "123456" { waitFor(element(area)) }
    }

    private func gone(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element(identifier))
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 10), .completed, file: file, line: line)
    }

    func testTheSectionIsHiddenForAnAccountThatIsNoAdmin() {
        launch(signedIn: true)
        waitFor(element("sidebar.contacts"))
        XCTAssertFalse(element("sidebar.admin").exists)
    }

    func testAWrongCodeIsRefusedAndTheRightOneUnlocks() {
        launch(signedIn: true, extraArguments: ["-uiTestingAdmin"])
        unlock(code: "000000")
        waitFor(element("admin.unlock.problem"))
        let field = element("admin.unlock.code")
        field.click()
        field.typeText("123456")
        waitFor(element("admin.unlock.submit")).click()
        waitFor(element("users.table"))
        waitFor(element("admin.expiry"))
        waitFor(element("sidebar.admin.system"))
    }

    func testLockingFromTheMenuBringsTheUnlockPromptBack() {
        launch(signedIn: true, extraArguments: ["-uiTestingAdmin"])
        unlock()
        app.menuBars.menuBarItems["Administration"].click()
        app.menuBars.menuItems["Lock Administration"].click()
        waitFor(element("admin.locked"))
        gone("admin.expiry")
    }

    func testCreateAnAccountShareAMailboxChangeTheRightAndDisableAnAccount() {
        launch(signedIn: true, extraArguments: ["-uiTestingAdmin"])
        unlock()
        // Create an account.
        waitFor(element("users.new")).click()
        let name = waitFor(element("user.create.username"))
        name.click()
        name.typeText("ken")
        waitFor(element("user.create.password.generate")).click()
        waitFor(element("user.create.submit")).click()
        waitFor(element("user.ken@example.test"))
        // Share the shared mailbox and change a right.
        waitFor(element("sidebar.admin.mailboxes")).click()
        waitFor(element("mailbox.support@example.test")).click()
        waitFor(element("mailbox.access.grace@example.test.send_as")).click()
        waitFor(element("mailbox.access.grace@example.test.full_access")).click()
        // Disable an account.
        waitFor(element("sidebar.admin.users")).click()
        waitFor(element("user.grace@example.test")).click()
        waitFor(element("user.disabled")).click()
        waitFor(element("user.save")).click()
        let filter = waitFor(element("users.filter"))
        filter.click()
        app.menuItems["Disabled"].click()
        waitFor(element("user.grace@example.test"))
    }

    func testDeletingAnAccountNeedsItsName() {
        launch(signedIn: true, extraArguments: ["-uiTestingAdmin"])
        unlock()
        waitFor(element("user.grace@example.test")).click()
        waitFor(element("user.delete")).click()
        let confirm = waitFor(element("user.delete.confirm"))
        XCTAssertFalse(confirm.isEnabled)
        let typed = waitFor(element("user.delete.name"))
        typed.click()
        typed.typeText("Grace Hopper")
        XCTAssertTrue(confirm.isEnabled)
        confirm.click()
        gone("user.delete.confirm")
    }

    func testAPasswordResetAsksForTheAdminPasswordAndCode() {
        launch(signedIn: true, extraArguments: ["-uiTestingAdmin"])
        unlock()
        waitFor(element("user.grace@example.test")).click()
        waitFor(element("user.resetPassword")).click()
        waitFor(element("stepUp.newPassword.generate")).click()
        let password = waitFor(element("stepUp.adminPassword"))
        password.click()
        password.typeText("secret")
        let code = waitFor(element("stepUp.code"))
        code.click()
        code.typeText("123456")
        waitFor(element("stepUp.submit")).click()
        waitFor(element("stepUp.done.text"))
        waitFor(element("stepUp.done")).click()
    }

    func testADelegatedAdminHasNoSystemAreaAndSeesWhyAdminActionsAreOff() {
        launch(signedIn: true, extraArguments: ["-uiTestingDelegatedAdmin"])
        unlock()
        waitFor(element("sidebar.admin.domains"))
        XCTAssertFalse(element("sidebar.admin.system").exists)
        waitFor(element("user.linus@example.test")).click()
        waitFor(element("user.edit.reason"))
        XCTAssertFalse(element("user.save").isEnabled)
    }

    func testAnMXConflictAsksBeforeReplacing() {
        launch(signedIn: true, extraArguments: ["-uiTestingAdmin"])
        unlock()
        waitFor(element("sidebar.admin.domains")).click()
        waitFor(element("domains.connect")).click()
        let hostname = waitFor(element("domains.connect.hostname"))
        hostname.click()
        hostname.typeText("conflict.test")
        waitFor(element("domains.connect.submit")).click()
        waitFor(element("domains.mx.confirm"))
        waitFor(element("domains.mx.cancel")).click()
        gone("domains.mx.confirm")
    }

    func testAWebhookSecretIsShownOnce() {
        launch(signedIn: true, extraArguments: ["-uiTestingAdmin"])
        unlock()
        waitFor(element("sidebar.admin.system")).click()
        let tab = waitFor(element("system.tab"))
        tab.click()
        app.menuItems["Webhooks"].click()
        waitFor(element("system.webhook.new")).click()
        let url = waitFor(element("webhook.url"))
        url.click()
        url.typeText("https://hooks.example.net/new")
        waitFor(element("webhook.save")).click()
        waitFor(element("webhook.secret.value"))
        waitFor(element("webhook.secret.copy"))
        waitFor(element("webhook.secret.done")).click()
        gone("webhook.secret.value")
    }
}
