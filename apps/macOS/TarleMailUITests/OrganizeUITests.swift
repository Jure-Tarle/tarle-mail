import XCTest

/// Actions, search and the keyboard (plans/01 M4). Written against the fake server of `-uiTesting`.
final class OrganizeUITests: TarleMailUITestCase {
    private func disappears(_ element: XCUIElement, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: timeout), .completed, file: file, line: line)
    }

    func testMoveViaTheMessageMenu() {
        launch(signedIn: true)
        waitFor(element("message.m1")).click()
        app.menuBars.menuBarItems["Message"].click()
        app.menuBars.menuItems["Move to"].click()
        app.menuBars.menuItems["Archive"].click()
        disappears(element("message.m1"))
    }

    func testArchiveByKeyboardAndUndoWithCommandZ() {
        launch(signedIn: true)
        waitFor(element("message.m2")).click()
        app.typeKey("a", modifierFlags: [.command, .control])
        disappears(element("message.m2"))
        app.typeKey("z", modifierFlags: .command)
        waitFor(element("message.m2"))
    }

    func testToolbarFlagAndMarkAsRead() {
        launch(signedIn: true)
        waitFor(element("message.m1")).click()
        waitFor(element("toolbar.flag")).click()
        app.menuBars.menuBarItems["Message"].click()
        XCTAssertTrue(app.menuBars.menuItems["Remove Flag"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
    }

    func testActionsOfAReadOnlyMailboxAreDisabled() {
        launch(signedIn: true)
        waitFor(element("sidebar.mb2~inbox")).click()
        waitFor(element("message.s1")).click()
        XCTAssertFalse(waitFor(element("toolbar.archive")).isEnabled)
        XCTAssertFalse(element("toolbar.delete").isEnabled)
    }

    func testSearchShowsChipsAndResults() {
        launch(signedIn: true)
        waitFor(element("message.m1"))
        app.typeKey("f", modifierFlags: [.command, .option])
        let field = waitFor(app.searchFields.firstMatch)
        field.typeText("from:billing invoice")
        waitFor(element("searchResults"))
        waitFor(element("search.chip.term0"))
        waitFor(element("message.m3"))
        XCTAssertFalse(element("message.m1").exists)
    }

    func testCommandPaletteRunsACommandFromTheKeyboardOnly() {
        launch(signedIn: true)
        waitFor(element("message.m1"))
        app.typeKey("k", modifierFlags: .command)
        waitFor(element("palette"))
        app.typeText("new message")
        app.typeKey(.return, modifierFlags: [])
        waitFor(element("composer.subject"))
    }

    func testSettingsHasAKeyboardTabWithTheWebKeysOff() {
        launch(signedIn: true)
        waitFor(element("message.m1"))
        app.typeKey(",", modifierFlags: .command)
        app.buttons["Keyboard"].click()
        let toggle = waitFor(element("settings.webShortcuts"))
        XCTAssertEqual(toggle.value as? Int, 0)
    }
}
