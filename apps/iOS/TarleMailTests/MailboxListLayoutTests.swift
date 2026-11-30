import Testing
import TMFeatures
import TMModel
@testable import TarleMail

/// Many mailboxes stay navigable: each can be collapsed, all at once too, and sorted by address or by hand. The
/// choices stay after a restart and belong to one account.
@MainActor
@Suite("Mailbox list layout")
struct MailboxListLayoutTests {
    private let groups = [
        MailboxGroup(
            id: "mb1", name: "jure@tarle.de", isShared: false, unreadCount: 0, roleFolders: [], customFolders: []),
        MailboxGroup(
            id: "mb2", name: "info@example.com", isShared: true, unreadCount: 0, roleFolders: [], customFolders: []),
        MailboxGroup(
            id: "mb3", name: "billing@tarle.de", isShared: true, unreadCount: 0, roleFolders: [], customFolders: []),
    ]
    private let account = AccountID(rawValue: "acc1")

    @Test func collapsesOneOrAllAndRemembersIt() {
        let defaults = isolatedDefaults()
        let layout = MailboxListLayout(account: account, defaults: defaults)
        #expect(!layout.isCollapsed(groups[0]))
        layout.toggle(groups[1])
        #expect(layout.isCollapsed(groups[1]) && !layout.allCollapsed(groups))
        layout.toggleAll(groups)
        #expect(layout.allCollapsed(groups))
        #expect(MailboxListLayout(account: account, defaults: defaults).allCollapsed(groups))
        layout.toggleAll(groups)
        #expect(groups.allSatisfy { !layout.isCollapsed($0) })
        #expect(!MailboxListLayout(account: AccountID(rawValue: "acc2"), defaults: defaults).isCollapsed(groups[1]))
    }

    @Test func sortsAlphabeticallyOrInTheArrangedOrder() {
        let defaults = isolatedDefaults()
        let layout = MailboxListLayout(account: account, defaults: defaults)
        #expect(layout.ordered(groups).map(\.id) == ["mb1", "mb2", "mb3"])
        layout.sort = .alphabetical
        #expect(layout.ordered(groups).map(\.name) == ["billing@tarle.de", "info@example.com", "jure@tarle.de"])
        layout.arrange(["mb3", "mb1", "mb2"])
        #expect(layout.sort == .custom)
        let restarted = MailboxListLayout(account: account, defaults: defaults)
        #expect(restarted.ordered(groups).map(\.id) == ["mb3", "mb1", "mb2"])
    }
}
