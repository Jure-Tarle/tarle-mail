import XCTest

/// The Contacts area (plans/01 M6.6) against the fake server of `-uiTesting`.
final class ContactsUITests: TarleMailUITestCase {
    private func openContacts() {
        waitFor(element("sidebar.contacts")).click()
        waitFor(element("contacts.table"))
    }

    func testTheTableListsTheAddressBookAndSearchNarrowsIt() {
        launch(signedIn: true)
        openContacts()
        waitFor(element("contact.grace@example.test"))
        waitFor(element("contact.edsger@example.test"))
        app.typeKey("f", modifierFlags: [.command, .option])
        let field = waitFor(app.searchFields.firstMatch)
        field.typeText("grace")
        waitFor(element("contact.grace@example.test"))
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("contact.edsger@example.test"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
    }

    func testAddingAContactShowsItInTheTable() {
        launch(signedIn: true)
        openContacts()
        waitFor(element("contacts.add")).click()
        let address = waitFor(element("contacts.editor.address"))
        address.click()
        address.typeText("ken@example.test")
        let name = waitFor(element("contacts.editor.name"))
        name.click()
        name.typeText("Ken Thompson")
        waitFor(element("contacts.editor.save")).click()
        waitFor(element("contact.ken@example.test"))
    }

    func testBlockingAContactAsksFirstAndMarksIt() {
        launch(signedIn: true)
        openContacts()
        waitFor(element("contact.grace@example.test")).click()
        waitFor(element("contacts.detail.block")).click()
        waitFor(element("contacts.block.confirm")).click()
        waitFor(element("contacts.blockedLabel"))
        waitFor(element("contacts.detail.unblock")).click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("contacts.blockedLabel"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
    }

    func testAMailboxWithReadAccessShowsTheNoteAndDisablesChanges() {
        launch(signedIn: true)
        openContacts()
        waitFor(element("contacts.mailbox")).click()
        app.menuItems["Support"].click()
        waitFor(element("contacts.readOnly"))
        XCTAssertFalse(element("contacts.add").isEnabled)
    }

    func testDeletingAContactAsksFirst() {
        launch(signedIn: true)
        openContacts()
        waitFor(element("contact.linus@example.test")).click()
        waitFor(element("contacts.detail.delete")).click()
        waitFor(element("contacts.delete.confirm")).click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("contact.linus@example.test"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
    }
}
