import Foundation
import Observation
import TMFeatures
import TMMailContent

/// The three columns of the main window, for the keyboard (plans/01 section 2).
enum MailColumn: Hashable {
    case sidebar, list, reader
}

/// What one main window shows: the sidebar of the active account, the list of the selected folder and the reader.
/// Every window has its own, so two windows can show different folders of the same account.
@MainActor
@Observable
final class MailWindowModel {
    let environment: AppEnvironment
    private(set) var session: AccountSession?
    private(set) var mailboxes: MailboxListModel?
    private(set) var list: MessageListModel?
    private(set) var reader: ReaderModel?
    private(set) var selection: MailSelection?
    /// Set by the menu; the window moves the keyboard focus and clears it.
    var focusRequest: MailColumn?

    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored private var mailboxesTask: Task<Void, Never>?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    /// The title of the selected folder, for the window title.
    var title: String {
        guard let selection, let mailboxes else { return String(localized: "Tarle Mail") }
        let entries = mailboxes.favorites + mailboxes.groups.flatMap { $0.roleFolders + $0.customFolders }
        return entries.first { $0.selection == selection }?.title ?? String(localized: "Tarle Mail")
    }

    /// Follows the active account: builds its models, or clears them when no account is left.
    func attach(to session: AccountSession?, restoring stored: MailSelection?) {
        guard session?.id != self.session?.id else { return }
        detach()
        guard let session else { return }
        self.session = session
        let mailboxes = MailboxListModel(session: session)
        self.mailboxes = mailboxes
        reader = ReaderModel(session: session, linkPolicy: LinkPolicy(allowsCalls: false), imageScheme: ReaderModel.imageScheme)
        mailboxesTask = Task { await mailboxes.start() }
        select(stored ?? .allInboxes)
    }

    func select(_ selection: MailSelection?) {
        guard selection != self.selection || list == nil else { return }
        listTask?.cancel()
        list?.stop()
        reader?.close()
        self.selection = selection
        guard let session, let selection else {
            list = nil
            return
        }
        let list = MessageListModel(session: session, selection: selection)
        self.list = list
        listTask = Task { await list.start() }
    }

    /// "Get all new mail": a sync pass of the account.
    func fetchAll() {
        guard let mailboxes else { return }
        Task { await mailboxes.refresh() }
    }

    private func detach() {
        listTask?.cancel()
        mailboxesTask?.cancel()
        list?.stop()
        mailboxes?.stop()
        reader?.close()
        list = nil
        mailboxes = nil
        reader = nil
        selection = nil
        session = nil
    }
}

extension MailSelection {
    /// The form kept in `@SceneStorage`.
    var storageKey: String {
        switch self {
        case .allInboxes: "allInboxes"
        case .flagged: "flagged"
        case .snoozed: "snoozed"
        case .scheduled: "scheduled"
        case .drafts: "drafts"
        case .sent: "sent"
        case .mailbox(let id): "mailbox:\(id)"
        }
    }

    init?(storageKey: String) {
        switch storageKey {
        case "allInboxes": self = .allInboxes
        case "flagged": self = .flagged
        case "snoozed": self = .snoozed
        case "scheduled": self = .scheduled
        case "drafts": self = .drafts
        case "sent": self = .sent
        default:
            guard storageKey.hasPrefix("mailbox:"), storageKey.count > "mailbox:".count else { return nil }
            self = .mailbox(String(storageKey.dropFirst("mailbox:".count)))
        }
    }
}
