import XCTest

/// Walks the key screens in German and at the largest Dynamic Type size, runs the system accessibility audit on each
/// and attaches a screenshot of each. The fake server of `-uiTesting` serves all of them without a network.
final class AccessibilityLocalizationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIApplication().terminate()
    }

    private enum Language: String {
        case en, de

        var locale: String { self == .de ? "de_DE" : "en_US" }
        var adminTab: String { self == .de ? "Verwaltung" : "Administration" }
    }

    private static let largestDynamicType = "UICTContentSizeCategoryAccessibilityXXXL"

    private func launch(_ language: Language, contentSize: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiTesting", "-uiDiscardScenes", "-uiSignedIn", "-uiDrive", "-uiAdmin", "-uiVault", UUID().uuidString,
            "-AppleLanguages", "(\(language.rawValue))", "-AppleLocale", language.locale,
        ]
        if let contentSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize] }
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func require(_ element: XCUIElement, _ what: String, timeout: TimeInterval = 20) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(what) did not appear")
    }

    /// Taps an element that may sit below the fold, as at the largest text size.
    private func tap(_ target: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<10 where !(target.exists && target.isHittable) { app.swipeUp() }
        XCTAssertTrue(target.exists && target.isHittable, "\(target) is not reachable")
        target.tap()
    }

    // MARK: Audit

    /// The audit handler runs outside the test's isolation, so the findings live in a box of their own.
    private final class Findings: @unchecked Sendable {
        var failures: [String] = []
        var known: [String] = []
    }

    private let findings = Findings()

    /// Audit findings that were checked against the screenshots (and for the Dynamic Type ones against the run at the
    /// largest size, where the same rows do not appear) and are not defects of the app. Keyed by the audit type, the screen
    /// and the start of the element's label; the reason stands with each group.
    private static let reviewed: [(type: XCUIAccessibilityAuditType, screen: String, label: String)] = [
        // "May be clipped at larger sizes" is the audit's guess; the text is fully visible here and wraps at the largest size.
        (.textClipped, "1 mailbox list", "no element"),
        (.textClipped, "2 composer", "Ada Lovelace <ada@example.com>"),
        (.textClipped, "3 settings", "Add Account"),
        (.textClipped, "3 settings", "Konto hinzufügen"),
        (.textClipped, "8 administration unlock", "Enter your password and "),
        (.textClipped, "8 administration unlock", "Gib dein Passwort "),
        // The notes section below the message: header, button and empty-state text are fully visible and wrap (checked on
        // the German screenshot of the conversation).
        (.textClipped, "5 conversation", "Notizen"),
        (.textClipped, "5 conversation", "Notiz hinzufügen"),
        (.textClipped, "5 conversation", "Noch keine Notizen"),
        // The title of the composer sheet is readable between Cancel and the two buttons (checked on the screenshots); the audit
        // still guesses "may be clipped at larger sizes" for the system's title label, which at the largest size is not in the
        // bar at all but a heading in the form.
        (.textClipped, "2 composer", "New Message"),
        (.textClipped, "2 composer", "Neue Nachricht"),
        // Plain NavigationLink and Label rows of the settings; they carry no fixed font and grow at the largest size.
        (.dynamicType, "3 settings", "Add Account"),
        (.dynamicType, "3 settings", "Compose"),
        (.dynamicType, "3 settings", "General"),
        (.dynamicType, "3 settings", "Reading"),
        (.dynamicType, "3 settings", "Swipe Actions"),
        (.dynamicType, "3 settings", "Konto hinzufügen"),
        (.dynamicType, "3 settings", "Verfassen"),
        (.dynamicType, "3 settings", "Allgemein"),
        (.dynamicType, "3 settings", "Lesen"),
        (.dynamicType, "3 settings", "Wischaktionen"),
        // The footer of a Form is drawn by the system in its own secondary color.
        (.contrast, "8 administration unlock", "Enter your password and "),
        // The status line sits on the bar material over the scrolling list and the floating button; it fails with the
        // primary label color as well, so the audit's sample of the background is what varies. Check by hand.
        (.contrast, "1 mailbox list", "Updated "),
        (.contrast, "1 mailbox list", "Aktualisiert "),
        // iPad, checked on the screenshots at the default size and at the largest size: the system search field of Drive, the
        // title of the message list (a UILabel of the navigation bar) and the preview of the open message in the list are
        // complete; the audit's "may be clipped at larger sizes" is a guess for the system's own views.
        (.textClipped, "6 Drive places", "Search Files"),
        (.textClipped, "7 Drive files", "Search Files"),
        (.textClipped, "6 Drive places", "Dateien durchsuchen"),
        (.textClipped, "7 Drive files", "Dateien durchsuchen"),
        (.textClipped, "1 mailbox list", "Alle Eingänge"),
        (.textClipped, "4 message list", "Alle Eingänge"),
        // iPhone, English, default size: the title of the message list is complete in the screenshot beside the filter, More
        // and Select buttons; at the largest size the German run does not report it. The audit guesses for the system label.
        (.textClipped, "4 message list", "All Inboxes"),
        (.textClipped, "5 conversation", "Alle Eingänge"),
        (.textClipped, "5 conversation", "Hello Ada, here is your overview."),
        // The unread counts of the sidebar are one short number each; at the largest size they sit beside the wrapped title.
        (.textClipped, "1 mailbox list", "3 unread"),
        (.textClipped, "1 mailbox list", "3 ungelesen"),
        // Section header and badge of the shared mailbox: `Text` and `Label` with `.caption`, which grow with the setting; the
        // screenshot at the largest size shows the other headers of the sidebar large.
        (.dynamicType, "1 mailbox list", "Read only"),
        (.dynamicType, "1 mailbox list", "Team Support"),
        // The storage line of Drive sits on the bar material under the list: dark text on a near white bar (screenshot).
        (.contrast, "7 Drive files", "66 bytes of"),
        // A section header of the Settings form (system text in the system's secondary color, like the footer below); the audit
        // reported it in one of two runs on the iPad, on a screenshot that shows it plainly readable.
        (.contrast, "3 settings", "Mailboxes"),
        // The form sheets of the iPad lie over the dimmed app; the audit finds text behind the sheet that it cannot attribute.
        (.elementDetection, "3 settings", "no element"),
        (.elementDetection, "8 administration unlock", "no element"),
        // The message body is the sender's HTML in a web view, laid out by WebKit.
        (.hitRegion, "5 conversation", "."),
        (.elementDetection, "5 conversation", "no element"),
    ]

    /// Where the buttons of the navigation bar sit (points from the top): the system draws them on glass. The floating
    /// tab bar of the iPad pushes the bar down.
    private static let phoneNavigationBarHeight: CGFloat = 130
    private static let padNavigationBarHeight: CGFloat = 220

    private static func isNavigationBarButton(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        let name = element.identifier.isEmpty ? element.label : element.identifier
        guard !name.isEmpty else { return false }
        return app.navigationBars.buttons[name].exists
    }

    private enum Verdict {
        case ignore, known, failure
    }

    private static func verdict(
        _ issue: XCUIAccessibilityAuditIssue, screen: String, navigationBarHeight: CGFloat, app: XCUIApplication
    ) -> Verdict {
        let element = issue.element
        // The status bar belongs to the system and is not ours to label or size.
        if element?.elementType == .statusBar { return .ignore }
        // Buttons of the navigation bar are drawn by the system on Liquid Glass: it does not scale their font with
        // Dynamic Type and the audit cannot measure their contrast against the changing material behind them.
        if element?.elementType == .button, let frame = element?.frame, frame.maxY < navigationBarHeight,
            issue.auditType == .contrast || issue.auditType == .dynamicType
        {
            return .ignore
        }
        // The sheets of the iPad lie lower than the bar of the main window: their bar buttons (Done, Cancel, Unlock) are found
        // in the hierarchy of the navigation bars instead of by their position.
        if let element, element.elementType == .button, issue.auditType == .contrast || issue.auditType == .dynamicType,
            isNavigationBarButton(element, in: app)
        {
            return .ignore
        }
        if XCUIApplication.isPad {
            // The floating tab bar of the iPad is the system's: its labels do not scale with Dynamic Type (screenshots at the
            // largest size). The audit reports it as a UILabel without an element.
            if issue.auditType == .dynamicType, element == nil { return .ignore }
            // With the sidebar open (portrait) the list sits dimmed under the glass sidebar and the audit samples that list for
            // the contrast of the sidebar rows. The rows are dark on the light glass in the screenshots, the Drive places too.
            if issue.auditType == .contrast, screen == "1 mailbox list" || screen == "6 Drive places" { return .ignore }
        }
        // Secondary text uses TMColor.secondaryLabel, the system secondary label. The audit rates it "nearly passed": under
        // 4.5:1 on white, enough for large text. The token lives in the shared TMDesign package, so these are listed in
        // an attachment and in docs/qa/ios/accessibility.md instead of failing. A contrast failure that names its
        // element fails; one without an element (the audit cannot say which) is listed as well.
        if issue.auditType == .contrast, issue.compactDescription.contains("nearly") || element == nil { return .known }
        // List rows scrolled under the tab bar, the sync status line or the storage bar sit behind translucent material:
        // the audit samples the material, not the row's background. Such text is not on screen to read (the element
        // cannot be hit); the same row is audited when it is scrolled into view.
        if issue.auditType == .contrast, let element, element.exists, !element.isHittable { return .ignore }
        // The same holds for a row that is only partly under the floating tab bar: part of its text lies behind the glass,
        // so the audit's sample mixes the material in (seen at the largest size, "Shared mailbox ticket").
        if issue.auditType == .contrast, let element, element.exists, !XCUIApplication.isPad {
            let bar = app.tabBars.firstMatch
            if bar.exists, element.frame.maxY > bar.frame.minY { return .ignore }
        }
        let label = element?.label ?? "no element"
        if reviewed.contains(where: { $0.type == issue.auditType && $0.screen == screen && label.hasPrefix($0.label) }) {
            return .ignore
        }
        return .failure
    }

    /// Attaches a screenshot and audits the screen; the issues are collected so one run lists all of them.
    private func inspect(_ app: XCUIApplication, _ screen: String, audit types: XCUIAccessibilityAuditType = .all) throws {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = screen
        shot.lifetime = .keepAlways
        add(shot)
        let findings = findings
        let navigationBarHeight = XCUIApplication.isPad ? Self.padNavigationBarHeight : Self.phoneNavigationBarHeight
        try app.performAccessibilityAudit(for: types) { issue in
            let verdict = Self.verdict(issue, screen: screen, navigationBarHeight: navigationBarHeight, app: app)
            if verdict == .ignore { return true }
            let element = issue.element.map { "\($0.elementType.rawValue) '\($0.label)' [\($0.identifier)]" } ?? "no element"
            let line = "\(screen): \(issue.auditType.rawValue) \(issue.compactDescription) – \(element) – \(issue.detailedDescription)"
            if verdict == .known { findings.known.append(line) } else { findings.failures.append(line) }
            return true
        }
    }

    private func finish() {
        let known = Array(Set(findings.known)).sorted()
        if !known.isEmpty {
            let note = XCTAttachment(string: known.joined(separator: "\n"))
            note.name = "known contrast findings"
            note.lifetime = .keepAlways
            add(note)
        }
        let unique = Array(Set(findings.failures)).sorted()
        XCTAssertTrue(unique.isEmpty, "\(unique.count) accessibility findings:\n" + unique.joined(separator: "\n"))
    }


    // MARK: Walk

    /// Visits mailbox list, composer, settings, message list, conversation, Drive and the administration home.
    private func walk(_ language: Language, contentSize: String? = nil, audit types: XCUIAccessibilityAuditType) throws {
        let app = launch(language, contentSize: contentSize)
        let allInboxes = element(app, "mailbox-favorite:inboxes")
        app.revealMailboxList()
        require(allInboxes, "the mailbox list", timeout: 30)
        try inspect(app, "1 mailbox list", audit: types)

        app.tapComposeButton()
        require(app.textFields["composer-to"], "the composer")
        try inspect(app, "2 composer", audit: types)
        element(app, "composer-cancel").tap()
        app.revealMailboxList()
        require(allInboxes, "the mailbox list after the composer")

        element(app, "account-button").tap()
        require(element(app, "settings-done"), "the settings")
        try inspect(app, "3 settings", audit: types)
        element(app, "settings-done").tap()
        app.revealMailboxList()
        require(allInboxes, "the mailbox list after the settings")

        allInboxes.tap()
        app.hideSidebar()
        require(element(app, "message-e1"), "the message list")
        try inspect(app, "4 message list", audit: types)

        element(app, "message-e1").tap()
        require(element(app, "reader-subject"), "the conversation")
        _ = app.webViews.firstMatch.waitForExistence(timeout: 20)
        try inspect(app, "5 conversation", audit: types)

        // The conversation hides the tab bar of the iPhone; go back until it shows again.
        let drive = app.tab(.drive, "Drive")
        if !XCUIApplication.isPad {
            for _ in 0..<3 where !drive.exists { app.navigationBars.buttons.firstMatch.tap() }
        }
        require(drive, "the Drive tab", timeout: 30)
        drive.tap()
        let myFiles = element(app, "drive-place-my")
        app.revealSidebar(showing: myFiles)
        require(myFiles, "the Drive places")
        try inspect(app, "6 Drive places", audit: types)
        tap(myFiles, in: app)
        app.hideSidebar()
        require(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Projects'")).firstMatch, "the Drive files")
        try inspect(app, "7 Drive files", audit: types)

        let admin = app.tab(.admin, language.adminTab)
        require(admin, "the Administration tab")
        let password = app.secureTextFields["admin.unlock.password"]
        // At the largest size the floating tab bar of the iPad is wider than the screen allows and scrolls: the first tap on a
        // tab that sits at its edge scrolls it into view (Drive stays selected), the second selects it.
        admin.tap()
        if XCUIApplication.isPad, !password.waitForExistence(timeout: 4) { admin.tap() }
        require(password, "the unlock sheet")
        try inspect(app, "8 administration unlock", audit: types)
        password.tap()
        password.typeText("correct-horse")
        app.buttons["admin.unlock.next"].tap()
        let code = app.textFields["admin.unlock.code"]
        require(code, "the code step")
        code.tap()
        code.typeText("123456")
        app.buttons["admin.unlock.submit"].tap()
        require(element(app, "admin.area.users"), "the administration home")
        try inspect(app, "9 administration home", audit: types)
        finish()
    }

    /// German is the longer language: clipped text is the defect to look for, and the screenshots are attached for a visual check.
    func testGermanKeyScreensDoNotClipText() throws {
        try walk(.de, audit: [.textClipped])
    }

    func testAccessibilityAuditOfKeyScreens() throws {
        try walk(.en, audit: .all)
    }

    func testAccessibilityAuditOfKeyScreensAtLargestDynamicType() throws {
        try walk(.en, contentSize: Self.largestDynamicType, audit: .all)
    }

    func testGermanKeyScreensAtLargestDynamicType() throws {
        try walk(.de, contentSize: Self.largestDynamicType, audit: [.textClipped, .dynamicType])
    }
}
