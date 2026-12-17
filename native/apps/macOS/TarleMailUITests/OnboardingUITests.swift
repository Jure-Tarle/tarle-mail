import XCTest

final class OnboardingUITests: TarleMailUITestCase {
    private func enterServer(_ address: String = "mail.example.test") {
        let field = waitFor(app.textFields["onboarding.server"])
        field.click()
        field.typeText(address)
        app.buttons["onboarding.primary"].click()
    }

    private func enterCredentials(email: String, password: String = "secret") {
        let emailField = waitFor(app.textFields["onboarding.email"])
        emailField.click()
        emailField.typeText(email)
        let passwordField = app.secureTextFields["onboarding.password"]
        passwordField.click()
        passwordField.typeText(password)
        app.buttons["onboarding.primary"].click()
    }

    func testHappyPathSignsInAndShowsTheMailWindow() {
        launch(signedIn: false)
        enterServer()
        enterCredentials(email: "ada@example.test")
        waitFor(element("mail.window"))
        waitFor(element("sidebar.favorite:inboxes"))
    }

    func testReturnKeyIsTheDefaultButtonOfEveryStep() {
        launch(signedIn: false)
        let server = waitFor(app.textFields["onboarding.server"])
        server.click()
        server.typeText("mail.example.test\r")
        let email = waitFor(app.textFields["onboarding.email"])
        email.click()
        email.typeText("ada@example.test")
        let password = app.secureTextFields["onboarding.password"]
        password.click()
        password.typeText("secret\r")
        waitFor(element("mail.window"))
    }

    func testMFAPathAsksForTheCodeAndAcceptsIt() {
        launch(signedIn: false)
        enterServer()
        enterCredentials(email: "mfa@example.test")
        let code = waitFor(app.textFields["onboarding.code"])
        code.click()
        code.typeText("000000")
        app.buttons["onboarding.primary"].click()
        let problem = waitFor(element("onboarding.problem"))
        XCTAssertTrue(problem.label.contains("code does not match"), problem.label)
        code.click()
        code.typeKey("a", modifierFlags: .command)
        code.typeText("123456")
        app.buttons["onboarding.primary"].click()
        waitFor(element("mail.window"))
    }

    func testServerThatIsNotTarleMailShowsAnError() {
        launch(signedIn: false)
        enterServer("other.example.test")
        XCTAssertTrue(waitFor(element("onboarding.problem")).label.contains("does not answer like Tarle Mail"))
    }

    func testUnreachableServerShowsAnError() {
        launch(signedIn: false)
        enterServer("nowhere.example.test")
        XCTAssertTrue(waitFor(element("onboarding.problem")).label.contains("cannot be reached"))
    }

    func testWrongPasswordShowsTheErrorAndTheAppPasswordHint() {
        launch(signedIn: false)
        enterServer()
        enterCredentials(email: "ada@example.test", password: "wrong")
        XCTAssertTrue(waitFor(element("onboarding.problem")).label.contains("wrong"))
        waitFor(element("onboarding.useAppPassword"))
    }

    func testPasskeyOnlyAccountLeadsToTheAppPasswordStep() {
        launch(signedIn: false)
        enterServer()
        enterCredentials(email: "passkey@example.test")
        waitFor(element("onboarding.passkeyExplanation"))
        waitFor(element("onboarding.appPasswordLink"))
        let field = app.secureTextFields["onboarding.appPassword"]
        field.click()
        field.typeText("app-password-ok\r")
        waitFor(element("mail.window"))
        waitFor(element("sidebar.mailOnlyNote"))
    }

    func testDisabledAccountShowsTheError() {
        launch(signedIn: false)
        enterServer()
        enterCredentials(email: "disabled@example.test")
        XCTAssertTrue(waitFor(element("onboarding.problem")).label.contains("disabled"))
    }

    func testRateLimitShowsACountdownAndBlocksSubmitting() {
        launch(signedIn: false)
        enterServer()
        enterCredentials(email: "limited@example.test")
        let problem = waitFor(element("onboarding.problem"))
        XCTAssertTrue(problem.label.contains("Too many attempts"), problem.label)
        XCTAssertFalse(app.buttons["onboarding.primary"].isEnabled)
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: app.buttons["onboarding.primary"])
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 10), .completed)
    }
}
