import Foundation
import Observation
import TMFeatures
import TMModel

enum AppTab: String, Codable, Hashable, Sendable {
    case mail, drive, contacts, admin
    /// The separate round button of the iPhone tab bar: it opens a new message and is never the selected tab.
    case compose
}

/// One step of the iPhone navigation stack in the Mail tab.
enum MailRoute: Hashable {
    case list(MailSelection)
    case message(String)
}

/// Navigation state of one scene: tab, selected mailbox and open message, shared by the iPhone stack and the iPad
/// split view, plus deep links and the state that survives a restart.
@MainActor
@Observable
final class AppRouter {
    var tab: AppTab = .mail
    var selection: MailSelection?
    var emailID: String?
    var isSettingsPresented = false
    /// The assistant sheet (accounts with the `agent` scope).
    var isAssistantPresented = false
    /// A question Siri was asked for the assistant; the sheet sends it when it opens.
    var assistantQuestion: String?
    var isAddingAccount = false
    /// Message ids of the list the open message came from, for the previous/next buttons.
    var siblingIDs: [String] = []
    private(set) var pendingLink: DeepLink?
    /// A Drive item a link named; the Drive tab takes it, opens it and clears it.
    var driveItem: String?
    /// Counts requests to focus the search field of the open message list (⌘F on the iPad).
    var searchRequests = 0

    /// The stack path for the iPhone: mailbox, then message. Pushing and popping write the two values back.
    var phonePath: [MailRoute] {
        get {
            guard let selection else { return [] }
            return [.list(selection)] + (emailID.map { [.message($0)] } ?? [])
        }
        set {
            var list: MailSelection?
            var message: String?
            for route in newValue {
                switch route {
                case .list(let value): list = value
                case .message(let id): message = id
                }
            }
            selection = list
            emailID = message
        }
    }

    /// The iPad opens on a mailbox like Mail does: without a restored or linked selection, All Inboxes is shown.
    func selectDefaultMailbox() {
        if selection == nil { selection = .allInboxes }
    }

    // MARK: Deep links

    /// Navigates to the mailbox, message or Drive item of the link. A composer link is not navigation: the caller opens it.
    func handle(_ link: AppLink, in environment: AppEnvironment) {
        switch link {
        case .mail(let link):
            pendingLink = link
            applyPending(in: environment)
        case .drive(let itemID):
            driveItem = itemID
            openDrive(for: environment.activeSession?.features)
        case .compose:
            break
        }
    }

    /// Switches to Drive once the account has it. The profile that says so can still be on its way at a cold start;
    /// the tab view calls this again when the features change.
    func openDrive(for features: AccountFeatures?) {
        if features?.drive == true { tab = .drive }
    }

    /// Opens the link once its account is signed in. Returns without effect while sessions are still loading.
    func applyPending(in environment: AppEnvironment) {
        guard let link = pendingLink, environment.session(for: link.account) != nil else { return }
        pendingLink = nil
        environment.activeAccountID = link.account
        isSettingsPresented = false
        isAssistantPresented = false
        tab = .mail
        selection = link.selection
        emailID = link.emailID
    }

    /// A link whose account never showed up is dropped.
    func discardPending() {
        pendingLink = nil
    }

    // MARK: State restoration

    private struct Snapshot: Codable {
        var tab: AppTab
        var account: String?
        var selection: String?
        var email: String?
    }

    /// Serialized for `@SceneStorage`.
    func snapshot(account: AccountID?) -> String {
        let value = Snapshot(tab: tab, account: account?.rawValue, selection: selection?.routeKey, email: emailID)
        guard let data = try? JSONEncoder().encode(value) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    func restore(from text: String, in environment: AppEnvironment) {
        guard let data = text.data(using: .utf8), let value = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        if let account = value.account.map(AccountID.init(rawValue:)), environment.session(for: account) != nil {
            environment.activeAccountID = account
        }
        tab = value.tab
        selection = value.selection.flatMap(MailSelection.init(routeKey:))
        emailID = selection == nil ? nil : value.email
    }
}
