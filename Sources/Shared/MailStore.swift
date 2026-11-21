import Combine
import Foundation
import TarleMailKit

@MainActor
final class MailStore: ObservableObject {
    @Published private(set) var isSignedIn = false
    @Published private(set) var isBusy = false
    @Published private(set) var folders: [Mailbox] = []
    @Published private(set) var messages: [MailMessage] = []
    @Published private(set) var detail: MailMessage?
    @Published private(set) var identities: [MailIdentity] = []
    @Published var selectedMailboxID: String?
    @Published var selectedMessageID: String?
    @Published var errorMessage: String?
    @Published var serverAddress = UserDefaults.standard.string(forKey: "tarle.server") ?? ""
    @Published var accountEmail = UserDefaults.standard.string(forKey: "tarle.email") ?? ""

    private var client: JMAPClient?
    private var session: JMAPSession?
    private var attemptedRestore = false

    private func credentialKey(server: String, email: String) -> String {
        let host = URL(string: server)?.host?.lowercased() ?? server.lowercased()
        return "\(host)|\(email.lowercased())"
    }

    func restoreIfPossible() async {
        guard !attemptedRestore else { return }
        attemptedRestore = true
        guard !serverAddress.isEmpty, !accountEmail.isEmpty,
              let password = KeychainStore.read(account: credentialKey(server: serverAddress, email: accountEmail))
        else { return }
        await connect(server: serverAddress, email: accountEmail, password: password, persist: false)
    }

    func signIn(server: String, email: String, appPassword: String) async {
        await connect(server: server, email: email, password: appPassword, persist: true)
    }

    private func connect(server: String, email: String, password: String, persist: Bool) async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            guard let url = URL(string: server.trimmingCharacters(in: .whitespacesAndNewlines))
            else { throw MailError.invalidServerURL }
            let credentials = try MailServer(baseURL: url, email: email, appPassword: password)
            let nextClient = JMAPClient(server: credentials)
            let nextSession = try await nextClient.discover()
            let available = try await nextClient.mailboxes(in: nextSession)
            let senders = try await nextClient.identities(in: nextSession)

            if persist {
                let account = credentialKey(server: credentials.baseURL.absoluteString, email: credentials.email)
                guard KeychainStore.save(password, account: account)
                else {
                    throw NSError(domain: "TarleMail", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Passwort konnte nicht sicher im Keychain gespeichert werden."])
                }
                UserDefaults.standard.set(credentials.baseURL.absoluteString, forKey: "tarle.server")
                UserDefaults.standard.set(credentials.email, forKey: "tarle.email")
            }

            client = nextClient
            session = nextSession
            serverAddress = credentials.baseURL.absoluteString
            accountEmail = credentials.email
            folders = available.sorted { ($0.sortOrder ?? 0) < ($1.sortOrder ?? 0) }
            identities = senders
            isSignedIn = true
            selectedMailboxID = folders.first(where: { $0.role == "inbox" })?.id ?? folders.first?.id
            if let id = selectedMailboxID { await loadMessages(in: id) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadMessages(in mailboxID: String, search: String? = nil) async {
        guard let client, let session else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await client.messages(in: session, mailboxID: mailboxID, search: search)
            guard mailboxID == selectedMailboxID else { return }
            messages = result
            selectedMessageID = nil
            detail = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func openMessage(_ id: String?) async {
        guard let id, let client, let session else { detail = nil; return }
        do {
            let mail = try await client.message(in: session, id: id)
            guard selectedMessageID == id else { return }
            detail = mail
            if mail.isUnread {
                try? await client.setSeen(in: session, id: id, seen: true)
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func send(from: String, to: String, subject: String, text: String) async -> Bool {
        guard let client, let session else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            try await client.send(in: session, from: from, to: to, subject: subject, text: text)
            if let id = selectedMailboxID { await loadMessages(in: id) }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func signOut() {
        KeychainStore.delete(account: credentialKey(server: serverAddress, email: accountEmail))
        UserDefaults.standard.removeObject(forKey: "tarle.server")
        UserDefaults.standard.removeObject(forKey: "tarle.email")
        client = nil
        session = nil
        isSignedIn = false
        folders = []
        messages = []
        identities = []
        detail = nil
        selectedMailboxID = nil
        selectedMessageID = nil
        serverAddress = ""
        accountEmail = ""
    }
}
