import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Minimaler eigenständiger Swift-JMAP-Client für Tarle Mail.
/// Upstream-Rust-Code wird nicht kopiert, solange dessen Lizenz ungeklärt ist.
public struct JMAPClient: Sendable {
    private static let core = "urn:ietf:params:jmap:core"
    private static let mail = "urn:ietf:params:jmap:mail"
    private static let submission = "urn:ietf:params:jmap:submission"

    public let server: MailServer

    public init(server: MailServer) { self.server = server }

    public func discover() async throws -> JMAPSession {
        let endpoint = server.baseURL.appendingPathComponent("jmap/session")
        let response = try await request(endpoint, method: "GET")
        let session = try JSONDecoder().decode(JMAPSession.self, from: response)
        guard session.mailAccountID != nil else { throw MailError.missingMailAccount }
        try validateOrigin(session.apiUrl)
        return session
    }

    public func mailboxes(in session: JMAPSession) async throws -> [Mailbox] {
        let data = try await invoke("Mailbox/get", args: ["accountId": try accountID(session)], session: session)
        return try JSONDecoder().decode(JMAPList<Mailbox>.self, from: data).list
    }

    public func identities(in session: JMAPSession) async throws -> [MailIdentity] {
        let data = try await invoke("Identity/get", args: ["accountId": try accountID(session)], session: session)
        return try JSONDecoder().decode(JMAPList<MailIdentity>.self, from: data).list
    }

    public func messages(in session: JMAPSession, mailboxID: String, search: String? = nil) async throws -> [MailMessage] {
        var filter: [String: Any] = ["inMailbox": mailboxID]
        if let search, !search.isEmpty { filter["text"] = search }
        let queryData = try await invoke("Email/query", args: [
            "accountId": try accountID(session),
            "filter": filter,
            "sort": [["property": "receivedAt", "isAscending": false]],
            "limit": 50
        ], session: session)
        let ids = try JSONDecoder().decode(EmailQueryResult.self, from: queryData).ids
        guard !ids.isEmpty else { return [] }
        let result = try await invoke("Email/get", args: [
            "accountId": try accountID(session),
            "ids": ids,
            "properties": ["id", "subject", "preview", "from", "to", "receivedAt", "keywords"]
        ], session: session)
        let list = try JSONDecoder().decode(JMAPList<MailMessage>.self, from: result).list
        let order = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        return list.sorted { (order[$0.id] ?? Int.max) < (order[$1.id] ?? Int.max) }
    }

    public func message(in session: JMAPSession, id: String) async throws -> MailMessage {
        let data = try await invoke("Email/get", args: [
            "accountId": try accountID(session),
            "ids": [id],
            "properties": ["id", "subject", "preview", "from", "to", "receivedAt", "keywords", "textBody", "bodyValues"],
            "fetchTextBodyValues": true,
            "maxBodyValueBytes": 500_000
        ], session: session)
        guard let mail = try JSONDecoder().decode(JMAPList<MailMessage>.self, from: data).list.first
        else { throw MailError.badResponse }
        return mail
    }

    public func setSeen(in session: JMAPSession, id: String, seen: Bool) async throws {
        let data = try await invoke("Email/set", args: [
            "accountId": try accountID(session),
            "update": [id: ["keywords/$seen": seen]]
        ], session: session)
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rejected = json["notUpdated"] as? [String: Any], rejected[id] != nil {
            throw MailError.methodError("Gelesen-Markierung fehlgeschlagen")
        }
    }

    /// Legt zunächst einen Entwurf an und gibt ihn danach zur Einlieferung frei.
    /// Bei fehlender Antwort keinen automatischen Neuversand starten.
    public func send(in session: JMAPSession, from sender: String, to recipient: String,
                     subject: String, text: String) async throws {
        let identities = try await identities(in: session)
        guard let identity = identities.first(where: { $0.email.caseInsensitiveCompare(sender) == .orderedSame }),
              !recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw MailError.noSenderIdentity }

        guard let physicalMailboxID = identity.id.split(separator: "~", maxSplits: 1).first
        else { throw MailError.noSenderIdentity }
        let draftsID = "\(physicalMailboxID)~drafts"
        let available = try await mailboxes(in: session)
        guard available.contains(where: { $0.id == draftsID && $0.role == "drafts" })
        else { throw MailError.missingDraftMailbox }

        let draft: [String: Any] = [
            "mailboxIds": [draftsID: true],
            "from": [["email": identity.email]],
            "to": [["email": recipient.trimmingCharacters(in: .whitespacesAndNewlines)]],
            "subject": subject,
            "textBody": [["partId": "1", "type": "text/plain"]],
            "bodyValues": ["1": ["value": text]]
        ]

        let createdData = try await invoke("Email/set", args: [
            "accountId": try accountID(session),
            "create": ["nativeDraft": draft]
        ], session: session)
        let created = try JSONDecoder().decode(DraftSetResult.self, from: createdData)
        guard let draftID = created.created?["nativeDraft"]?.id else {
            throw MailError.failedToCreateDraft(created.notCreated?["nativeDraft"]?.description ?? "Unbekannt")
        }

        let sentData = try await invoke("EmailSubmission/set", args: [
            "accountId": try accountID(session),
            "create": ["nativeSubmission": ["emailId": draftID, "identityId": identity.id]]
        ], session: session)
        let sent = try JSONDecoder().decode(SubmissionSetResult.self, from: sentData)
        guard sent.created?["nativeSubmission"] != nil else {
            throw MailError.failedToSend(sent.notCreated?["nativeSubmission"]?.description ?? "Unbekannt")
        }
    }

    private func accountID(_ session: JMAPSession) throws -> String {
        guard let id = session.mailAccountID else { throw MailError.missingMailAccount }
        return id
    }

    private func validateOrigin(_ url: URL) throws {
        guard url.host?.lowercased() == server.baseURL.host?.lowercased(),
              url.scheme?.lowercased() == server.baseURL.scheme?.lowercased(),
              url.port == server.baseURL.port,
              url.user == nil, url.password == nil
        else { throw MailError.untrustedSessionEndpoint }
    }

    private func invoke(_ method: String, args: [String: Any], session: JMAPSession) async throws -> Data {
        try validateOrigin(session.apiUrl)
        let body: [String: Any] = [
            "using": [Self.core, Self.mail, Self.submission],
            "methodCalls": [[method, args, "call0"]]
        ]
        let requestBody = try JSONSerialization.data(withJSONObject: body)
        let responseBody = try await request(session.apiUrl, method: "POST", body: requestBody)
        guard let json = try JSONSerialization.jsonObject(with: responseBody) as? [String: Any],
              let responses = json["methodResponses"] as? [[Any]],
              let first = responses.first,
              first.count >= 3,
              let name = first[0] as? String,
              let value = first[1] as? [String: Any]
        else { throw MailError.badResponse }
        if name == "error" {
            throw MailError.methodError(value["type"] as? String ?? "Unbekannt")
        }
        guard name == method else { throw MailError.badResponse }
        return try JSONSerialization.data(withJSONObject: value)
    }

    private func request(_ url: URL, method: String, body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(server.appPassword)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw MailError.badResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw MailError.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw MailError.httpStatus(http.statusCode) }
        return data
    }
}
