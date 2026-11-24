import XCTest

/// Save to Drive for the attachment of the invoice `m3` of the fake server (plans/01 M3.3).
final class AttachmentDriveUITests: TarleMailUITestCase {
    private func openInvoice() {
        launch(signedIn: true)
        waitFor(element("message.m3")).click()
        waitFor(element("reader.attachment"))
    }

    func testTheCardMenuSavesToDriveAndTheNoticeShowsItThere() {
        openInvoice()
        waitFor(element("reader.attachment.more")).click()
        app.menuItems["Save to Drive"].click()
        waitFor(element("notice"))
        waitFor(element("notice.action")).click()
        waitFor(element("drive.table"))
        waitFor(app.staticTexts["invoice-2026-11.pdf"])
    }

    func testTheFileMenuSavesAllAttachmentsToDrive() {
        openInvoice()
        app.menuBars.menuBarItems["File"].click()
        let item = app.menuBars.menuItems["Save All Attachments to Drive"]
        XCTAssertTrue(item.isEnabled)
        item.click()
        waitFor(element("notice.action"))
    }
}
