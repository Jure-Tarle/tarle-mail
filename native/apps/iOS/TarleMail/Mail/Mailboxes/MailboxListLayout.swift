import Foundation
import Observation
import TMFeatures
import TMModel

/// How this device shows the mailboxes of one account: which are collapsed, how they are sorted and the order the
/// user arranged. Kept per account on this device, like the other display settings.
@MainActor
@Observable
final class MailboxListLayout {
    private(set) var collapsed: Set<String>
    var sort: MailboxGroupSort {
        didSet { defaults.set(sort.rawValue, forKey: key("sort")) }
    }
    private(set) var customOrder: [String]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let account: String

    init(account: AccountID, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.account = account.rawValue
        let prefix = "tm.mailboxList.\(account.rawValue)."
        collapsed = Set(defaults.stringArray(forKey: prefix + "collapsed") ?? [])
        sort = defaults.string(forKey: prefix + "sort").flatMap(MailboxGroupSort.init(rawValue:)) ?? .automatic
        customOrder = defaults.stringArray(forKey: prefix + "order") ?? []
    }

    func ordered(_ groups: [MailboxGroup]) -> [MailboxGroup] {
        groups.ordered(by: sort, custom: customOrder)
    }

    func isCollapsed(_ group: MailboxGroup) -> Bool {
        collapsed.contains(group.id)
    }

    func toggle(_ group: MailboxGroup) {
        setCollapsed(collapsed.symmetricDifference([group.id]))
    }

    /// Collapses every group, or expands them all when every one is collapsed already.
    func toggleAll(_ groups: [MailboxGroup]) {
        let ids = Set(groups.map(\.id))
        setCollapsed(ids.isSubset(of: collapsed) ? collapsed.subtracting(ids) : collapsed.union(ids))
    }

    func allCollapsed(_ groups: [MailboxGroup]) -> Bool {
        !groups.isEmpty && Set(groups.map(\.id)).isSubset(of: collapsed)
    }

    /// Saves the order the user arranged and switches to it.
    func arrange(_ ids: [String]) {
        customOrder = ids
        defaults.set(ids, forKey: key("order"))
        sort = .custom
    }

    private func setCollapsed(_ ids: Set<String>) {
        collapsed = ids
        defaults.set(ids.sorted(), forKey: key("collapsed"))
    }

    private func key(_ name: String) -> String {
        "tm.mailboxList.\(account).\(name)"
    }
}
