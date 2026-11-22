import XCTest

/// Drive in the Mac app against the fake server (plans/01 M8). These need a window, so they run on an unlocked screen.
final class DriveUITests: TarleMailUITestCase {
    private func openMyFiles(extraArguments: [String] = []) {
        launch(signedIn: true, extraArguments: extraArguments)
        // The Drive section appears once the profile says the account has Drive.
        waitFor(element("sidebar.drive.my"), timeout: 20).click()
        waitFor(element("drive.table"))
    }

    func testBrowseShowsTheRowsTheStorageBarAndTheOtherPlaces() {
        openMyFiles()
        waitFor(element("drive.name.d-projects"))
        waitFor(element("drive.name.d-report"))
        waitFor(element("drive.pathBar"))
        waitFor(element("drive.storage"))

        element("sidebar.drive.shared").click()
        waitFor(element("drive.name.d-budget"))
        element("sidebar.drive.attachments").click()
        waitFor(element("drive.name.d-invoice"))
        element("sidebar.drive.trash").click()
        waitFor(element("drive.name.d-old"))
    }

    func testOpeningAFolderShowsItsContentAndTheBreadcrumbLeadsBack() {
        openMyFiles()
        waitFor(element("drive.name.d-projects")).doubleClick()
        waitFor(element("drive.name.d-plan"))
        waitFor(element("drive.crumb.d-projects"))
        waitFor(element("drive.crumb.root")).click()
        waitFor(element("drive.name.d-report"))
    }

    func testNewFolderAppearsInTheTable() {
        openMyFiles()
        waitFor(element("drive.newFolder")).click()
        let name = waitFor(element("drive.newFolder.name"))
        name.click()
        name.typeText("Receipts")
        element("drive.newFolder.create").click()
        waitFor(app.staticTexts["Receipts"])
    }

    func testUploadThroughTheFakeServerShowsTheFileAndTheQueue() {
        openMyFiles(extraArguments: ["-uiTestingUploadFile"])
        waitFor(element("drive.upload")).click()
        waitFor(app.staticTexts["uploaded-by-ui-test.txt"], timeout: 20)
        waitFor(element("transfers.popover"))
    }

    func testShareLinkToggleShowsTheNeverExpiresNotice() {
        openMyFiles()
        waitFor(element("drive.name.d-report")).click()
        waitFor(element("drive.share")).click()
        waitFor(element("sharing.sheet"))
        let toggle = waitFor(element("sharing.linkToggle"))
        XCTAssertFalse(element("sharing.neverExpires").exists)
        toggle.click()
        waitFor(element("sharing.neverExpires"))
        waitFor(element("sharing.linkURL"))
        waitFor(element("sharing.copyLink"))
        toggle.click()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("sharing.neverExpires"))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed)
        element("sharing.done").click()
    }
}
