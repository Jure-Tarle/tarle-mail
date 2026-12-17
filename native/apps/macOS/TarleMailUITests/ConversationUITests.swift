import XCTest

/// The conversation reader, View Original and the message window of plans/01 M1, M3.2 and M3.3. The thread `c1`, `c2`,
/// `c3` of the fake server sits in Archive.
final class ConversationUITests: TarleMailUITestCase {
    private func openTrip() {
        launch(signedIn: true)
        waitFor(element("sidebar.mb1~archive")).click()
        waitFor(element("message.c3")).click()
    }

    func testTheReaderShowsTheThreadWithOlderMessagesFolded() {
        openTrip()
        waitFor(element("reader.conversation"))
        waitFor(element("conversation.message.c1")).click()
        waitFor(element("conversation.expanded.c1"))
        waitFor(element("conversation.expanded.c3"))
    }

    func testExpandAllOpensEveryMessageAndCollapseAllFoldsThem() {
        openTrip()
        waitFor(element("reader.expandAll")).click()
        waitFor(element("conversation.expanded.c1"))
        waitFor(element("conversation.expanded.c2"))
        waitFor(element("reader.expandAll")).click()
        waitFor(element("conversation.message.c1"))
    }

    func testShowConversationsGroupsTheListWithACount() {
        openTrip()
        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Show Conversations"].click()
        waitFor(element("message.c3.count"))
        XCTAssertFalse(element("message.c2").exists)
    }

    func testViewOriginalShowsTheSourceAsText() {
        openTrip()
        waitFor(element("reader.conversation"))
        app.menuBars.menuBarItems["Message"].click()
        app.menuBars.menuItems["View Original"].click()
        waitFor(element("original.sheet"))
        waitFor(element("original.text"))
        waitFor(element("original.copy"))
        waitFor(element("original.done")).click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("original.sheet"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
    }

    func testOpenInNewWindowShowsTheMessageInItsOwnWindow() {
        openTrip()
        waitFor(element("reader.conversation"))
        app.menuBars.menuBarItems["Message"].click()
        app.menuBars.menuItems["Open in New Window"].click()
        waitFor(element("message.window"))
    }

    func testTheMenuHasNoDisabledPlaceholders() {
        launch(signedIn: true)
        waitFor(element("message.m3")).click()
        waitFor(element("reader.attachment"))
        app.menuBars.menuBarItems["File"].click()
        XCTAssertTrue(app.menuBars.menuItems["Save Attachments…"].isEnabled)
    }
}
