import Foundation
import Observation
import TMFeatures
import TMServerAPI

/// One row of the contacts table. The server's id is optional (a contact the server only knows from mail has none), so
/// the address is the identity, as in ``ContactsModel``.
struct ContactItem: Identifiable, Hashable {
    let contact: Contact

    var id: String { contact.email.lowercased() }
    var title: String { contact.title }
    var email: String { contact.email }
    var isBlocked: Bool { contact.blocked }
    /// A contact without a server id (created by an incoming message only) cannot be edited or deleted.
    var isStored: Bool { contact.id != nil }
    /// Never seen sorts before everything else.
    var lastSeen: Date { contact.lastSeenAt ?? .distantPast }

    var sourceRank: Int {
        switch contact.source {
        case .manual?: 0
        case .inbound?: 1
        case .outbound?: 2
        case nil: 3
        }
    }
}

/// What the Contacts area of one window shows: the address book of a mailbox with search, sort, selection and the
/// changes (plans/01 M6.6). The mailbox, the load states and the server calls are ``ContactsModel``.
@MainActor
@Observable
final class ContactsWorkspace {
    static let storageKey = "contacts"

    enum EditorTarget: Identifiable {
        case new
        case edit(ContactItem)

        var id: String {
            switch self {
            case .new: "new"
            case .edit(let item): item.id
            }
        }
    }

    let model: ContactsModel
    var selectedIDs: Set<String> = []
    var sortOrder = [KeyPathComparator(\ContactItem.title, comparator: .localizedStandard)]
    var editor: EditorTarget?
    /// Contacts waiting for the confirmation to be blocked or deleted.
    var pendingBlock: [ContactItem] = []
    var pendingDelete: [ContactItem] = []
    /// Why the last change failed, for the alert of the column.
    var failureMessage: String?
    private(set) var searchText = ""

    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(session: AccountSession, debounce: Duration = .milliseconds(300)) {
        model = ContactsModel(session: session)
        self.debounce = debounce
        loadTask = Task { await model.load() }
    }

    func stop() {
        searchTask?.cancel()
        loadTask?.cancel()
    }

    // MARK: Rows

    var items: [ContactItem] {
        model.contacts.map(ContactItem.init).sorted(using: sortOrder)
    }

    var selectedItems: [ContactItem] {
        items.filter { selectedIDs.contains($0.id) }
    }

    /// The contact the detail column shows: exactly one row selected.
    var selectedItem: ContactItem? {
        let selected = selectedItems
        return selected.count == 1 ? selected.first : nil
    }

    var isFiltering: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: Search and mailbox

    /// The list follows the typing a moment after the last letter.
    func updateSearch(_ text: String) {
        guard text != searchText else { return }
        searchText = text
        searchTask?.cancel()
        searchTask = Task { [debounce] in
            if !text.isEmpty { try? await Task.sleep(for: debounce) }
            guard !Task.isCancelled else { return }
            await model.load(query: text)
        }
    }

    /// Resolves once the list shows the search typed last.
    func waitForSearch() async {
        await searchTask?.value
    }

    func reload() async {
        await model.load(query: searchText)
    }

    func select(mailbox id: String) async {
        selectedIDs = []
        await model.select(mailbox: id, query: searchText)
    }

    // MARK: Changes

    func save(address: String, name: String, isNew: Bool) async -> LoadFailure? {
        await model.save(address: address, name: name, isNew: isNew)
    }

    func setBlocked(_ blocked: Bool, _ items: [ContactItem]) async {
        for item in items where item.isBlocked != blocked {
            if let failure = await model.setBlocked(blocked, address: item.email) {
                failureMessage = failure.message
                return
            }
        }
    }

    func delete(_ items: [ContactItem]) async {
        for item in items {
            if let failure = await model.delete(address: item.email) {
                failureMessage = failure.message
                return
            }
            selectedIDs.remove(item.id)
        }
    }
}

extension ComposeRequest {
    /// A new message to `address`, as the Write Message button of a contact opens it.
    static func writing(to address: String, accountID: String) -> ComposeRequest {
        var url = URLComponents()
        url.scheme = "mailto"
        url.path = address
        return ComposeRequest(accountID: accountID, kind: .mailto, mailto: url.string)
    }
}
