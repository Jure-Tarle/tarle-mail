import UIKit
import XCTest

/// The tabs of the app, with the SF Symbol each one uses.
enum AppTabItem {
    case mail, drive, contacts, admin, search

    /// The system gives the button of a tab the name of its symbol as identifier.
    var symbol: String {
        switch self {
        case .mail: "envelope"
        case .drive: "externaldrive"
        case .contacts: "person.crop.circle"
        case .admin: "gearshape.2"
        case .search: "magnifyingglass"
        }
    }
}

/// What differs between the iPhone and the iPad in the UI tests: the tab bar floats at the top of the iPad and is not
/// returned by `tabBars`, and in portrait the first column (mailboxes, Drive places) is a sidebar that starts collapsed.
extension XCUIApplication {
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private static let showSidebarLabels = ["Show Sidebar", "Seitenleiste einblenden"]

    /// The button of a tab by its label.
    func tab(_ item: AppTabItem, _ label: String) -> XCUIElement {
        guard Self.isPad else { return tabBars.buttons[label] }
        return buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", item.symbol, label)).firstMatch
    }

    /// Opens the sidebar of the iPad until `row` (an element of its first column) can be tapped. Nothing happens on the
    /// iPhone, where that column is a screen of its own, and when the screen is wide enough to show it.
    func revealSidebar(showing row: XCUIElement, timeout: TimeInterval = 30) {
        guard Self.isPad else { return }
        let show = buttons.matching(NSPredicate(format: "label IN %@", Self.showSidebarLabels)).firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if row.exists && row.isHittable { return }
            if show.exists && show.isHittable {
                show.tap()
                _ = row.waitForExistence(timeout: 10)
                return
            }
            usleep(250_000)
        }
    }

    /// The mailbox list: the root of the Mail tab on the iPhone, the sidebar on the iPad.
    func revealMailboxList(timeout: TimeInterval = 30) {
        revealSidebar(showing: descendants(matching: .any).matching(identifier: "mailbox-favorite:inboxes").firstMatch, timeout: timeout)
    }

    /// Closes the sidebar that the iPad shows over the list in portrait, as a person does: a tap on the dimmed rest of the
    /// screen. (The toolbar button closes it as well, but the first tap on the list after that is lost.) Landscape shows
    /// the sidebar next to the list, so there is nothing to close.
    func hideSidebar() {
        let window = windows.firstMatch
        guard Self.isPad, window.frame.width < window.frame.height else { return }
        let rows = descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'mailbox-favorite:' OR identifier BEGINSWITH 'drive-place-'")
        ).firstMatch
        guard rows.exists else { return }
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        // The rows count as on screen until the sidebar has slid away; a tap before that hits the sidebar.
        _ = rows.waitForNonExistence(timeout: 10)
    }

    /// Taps "New Message": in the toolbar of the iPad, the round button of the tab bar on the iPhone.
    func tapComposeButton() {
        guard Self.isPad else {
            tabBars.buttons.containing(.image, identifier: "square.and.pencil").firstMatch.tap()
            return
        }
        hideSidebar()
        descendants(matching: .any).matching(identifier: "compose-button").firstMatch.tap()
    }

    /// Goes one level up in the navigation bar: the back button, not the sidebar button the iPad has in the same bar.
    func tapBack() {
        let back = navigationBars.buttons.matching(
            NSPredicate(format: "NOT (label IN %@) AND NOT (label IN %@)", Self.showSidebarLabels, ["Hide Sidebar", "Seitenleiste ausblenden"])
        ).firstMatch
        back.tap()
    }

    /// The iPad asks "Save Password?" over the app after a sign-in; the alert blocks every tap until it is answered. It is
    /// an alert in the hierarchy of the app (not of Springboard), in the language of the system, whatever language the app
    /// runs in. Leaving out the content types of the sign-in fields does not stop it.
    func dismissSavePasswordPrompt() {
        guard Self.isPad else { return }
        let notNow = alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Not Now", "Später"])).firstMatch
        if notNow.waitForExistence(timeout: 10) { notNow.tap() }
    }
}
