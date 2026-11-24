#if DEBUG
import Foundation
import Synchronization
import TMAuth
import TMFeatures
import TMJMAP
import TMModel
import TMNetworking
import TMServerAPI
import TMStore
import TMSync

/// A fake Tarle Mail for the UI tests: `-uiTesting` swaps the environment of the app for this one, `-uiTestingSignedIn`
/// also starts with an account. Debug builds only; a release build has no way to talk to it.
///
/// Sign-in outcomes follow the e-mail address: `mfa@` asks for a code (`123456` works), `passkey@` and `disabled@`
/// are refused with 403, `limited@` is rate limited for three seconds, and the password `wrong` is refused with 401.
/// Mail comes from a fake `MailService`, so the real sync engine, store and outbox run on top of it.
enum UITesting {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-uiTesting") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
    static var startsSignedIn: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestingSignedIn") }

    /// With `-uiTestingUploadFile`, the Upload button of Drive sends this small file instead of opening the Open panel,
    /// which a UI test cannot drive.
    static func uploadFixture() -> URL? {
        guard ProcessInfo.processInfo.arguments.contains("-uiTestingUploadFile") else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "TarleMailUITestUpload-\(UUID().uuidString)")
        let url = folder.appending(path: "uploaded-by-ui-test.txt")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("uploaded".utf8).write(to: url)
        return url
    }

    static let serverHost = "mail.example.test"
    static let signedInEmail = "ada@example.test"

    /// With `-uiTestingDueFollowUp`, a reminder for the sent message `m5` is due, so All Inboxes shows its section.
    static var hasDueFollowUp: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestingDueFollowUp") }

    /// With `-uiTestingAdmin` the signed-in account is the primary administrator, with `-uiTestingDelegatedAdmin` an
    /// admin with user and domain rights only (plans/01 M9).
    static var adminVariant: FakeAdminVariant? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiTestingAdmin") { return .primary }
        return arguments.contains("-uiTestingDelegatedAdmin") ? .delegated : nil
    }

    @MainActor
    static func configuration(
        signedIn: Bool = startsSignedIn, dueFollowUp: Bool = hasDueFollowUp, admin: FakeAdminVariant? = adminVariant,
        server: FakeServer? = nil
    ) -> AppEnvironmentConfiguration {
        let server = server ?? FakeServer(dueFollowUp: dueFollowUp, admin: admin)
        let credentials = InMemoryCredentialStore()
        let registry = InMemoryAccountRegistry()
        if signedIn {
            let credential = server.credential(email: signedInEmail, keyKind: .device)
            let account = Account(
                id: AccountID(rawValue: "u-\(signedInEmail)"), serverURL: credential.serverURL, email: signedInEmail,
                displayName: "Ada", keyKind: .device, scopes: credential.scopes)
            try? credentials.save(credential, for: account.id)
            try? registry.save([account])
        }
        let container = FileManager.default.temporaryDirectory.appending(path: "TarleMailUITests-\(UUID().uuidString)")
        let http = FakeServerHTTP(server: server)
        return AppEnvironmentConfiguration(
            container: container, http: http, authTransport: FakeServerAuth(server: server), credentials: credentials,
            registry: registry, undoSendDelay: .seconds(10),
            makeServices: { _, credential, _ in try FakeServices.make(credential: credential, http: http) })
    }
}

// MARK: Server

final class FakeServer: Sendable {
    let drive = FakeDrive()
    let extras: FakeExtrasServer
    /// The Drive items `save-to-drive` made, by attachment id: saving twice answers with the same item and `alreadySaved`.
    private let savedToDrive = Mutex<[String: Data]>([:])
    /// Set by a test to see the connection lost: every request then fails like a missing network.
    let isOffline = Mutex(false)
    /// Nil for an ordinary account: the administration routes then answer like the real server does to a plain user.
    let admin: FakeAdminServer?

    init(dueFollowUp: Bool = false, admin: FakeAdminVariant? = nil) {
        extras = FakeExtrasServer(dueFollowUp: dueFollowUp)
        self.admin = admin.map(FakeAdminServer.init)
    }

    func credential(email: String, keyKind: KeyKind) -> AccountCredential {
        AccountCredential(
            key: "ep_fake_\(email)", keyId: keyKind == .device ? "key_1" : nil, keyKind: keyKind, email: email,
            scopes: keyKind == .device ? ["jmap", "mail:extras", "settings", "contacts", "drive"] : ["jmap"],
            sessionURL: URL(string: "https://\(UITesting.serverHost)/jmap/session")!)
    }

    private func json(_ status: Int, _ text: String, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers, body: Data(text.utf8))
    }

    /// `POST /api/v1/messages/<message>/attachments/<attachment>/save-to-drive`: the attachment becomes a file in the top
    /// level of My Files. An attachment whose id contains `quota` is refused with 413, an unknown one with 404.
    private func saveToDrive(_ request: HTTPRequest, isDeviceKey: Bool) -> HTTPResponse? {
        let parts = request.url.pathComponents.filter { $0 != "/" }
        guard request.method == .post, parts.count == 7, parts[2] == "messages", parts[4] == "attachments", parts[6] == "save-to-drive"
        else { return nil }
        guard isDeviceKey else { return json(403, #"{"error":"Forbidden"}"#) }
        let attachmentID = parts[5]
        if let item = savedToDrive.withLock({ $0[attachmentID] }) { return Self.saved(item, alreadySaved: true) }
        if attachmentID.contains("quota") { return json(413, #"{"error":"Storage quota exceeded"}"#) }
        let known = FakeMailbox.emails(owner: UITesting.signedInEmail)
            .flatMap { FakeMailbox.detail(of: $0).attachments }
            .first { $0.blobId.id == attachmentID }
        guard let known else { return json(404, #"{"error":"Attachment not found"}"#) }
        let upload: [String: Any] = ["name": known.name ?? attachmentID, "size": 0, "contentType": known.type]
        let created = drive.respond(
            HTTPRequest(
                method: .post, url: URL(string: "https://\(UITesting.serverHost)/api/v1/drive/upload")!,
                body: try? JSONSerialization.data(withJSONObject: upload)))
        guard created.status == 200 else { return created }
        savedToDrive.withLock { $0[attachmentID] = created.body }
        return Self.saved(created.body, alreadySaved: false)
    }

    /// `{ "item": … }` as the Drive route made it, with `alreadySaved` when the attachment was in Drive before.
    private static func saved(_ item: Data, alreadySaved: Bool) -> HTTPResponse {
        var body = (try? JSONSerialization.jsonObject(with: item)) as? [String: Any] ?? [:]
        if alreadySaved { body["alreadySaved"] = true }
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: data)
    }

    func respond(_ request: HTTPRequest) throws -> HTTPResponse {
        if isOffline.withLock({ $0 }) { throw HTTPError.transport(.notConnectedToInternet) }
        let host = request.url.host() ?? ""
        let path = request.url.path
        if path.hasPrefix("/api/v1/drive/") { return drive.respond(request) }
        let isDeviceKey = request.credential?.bearerKey.hasPrefix("ep_fake_") == true
        if let response = saveToDrive(request, isDeviceKey: isDeviceKey) { return response }
        if path.hasPrefix("/api/v1/admin/") || path == "/api/v1/me/admin-session" || path == "/api/v1/me/step-up" {
            let isDevice = request.credential?.bearerKey.hasPrefix("ep_fake_") == true
            if let admin, let response = admin.handle(request, isDeviceKey: isDevice) { return response }
            return json(403, #"{"error":"admin_required"}"#)
        }
        if path != "/api/v1/contacts/search",
            let response = extras.handle(request, isDeviceKey: request.credential?.bearerKey.hasPrefix("ep_fake_") == true)
        {
            return response
        }
        switch (request.method, path) {
        case (.get, "/.well-known/jmap"):
            switch host {
            case UITesting.serverHost:
                return HTTPResponse(status: 301, headers: ["Location": "https://\(host)/jmap/session"])
            case "other.example.test":
                return json(200, "{}")
            default:
                throw AuthError.transport(.cannotFindHost)
            }
        case (.post, "/api/auth/device"):
            return deviceLogin(request)
        case (.get, "/jmap/session"):
            let bearer = request.headers["Authorization"]?.replacingOccurrences(of: "Bearer ", with: "") ?? ""
            guard bearer == "app-password-ok" else { return json(401, #"{"error":"unauthorized"}"#) }
            return json(200, #"{"username":"passkey@example.test"}"#)
        case (.get, "/api/v1/me"):
            return profile(for: request)
        case (.delete, "/api/auth/device"):
            return json(200, "{}")
        case (.get, "/api/v1/contacts/search"):
            return contactSearch(request)
        case (.get, "/api/v1/remote-images"):
            return HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: Self.pixel)
        default:
            return json(404, #"{"error":"not found"}"#)
        }
    }

    private func deviceLogin(_ request: HTTPRequest) -> HTTPResponse {
        let body = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
        func key(_ email: String) -> HTTPResponse {
            let credential = credential(email: email, keyKind: .device)
            let scopes = credential.scopes.sorted().map { "\"\($0)\"" }.joined(separator: ",")
            return json(
                200,
                """
                {"key":"\(credential.key)","keyId":"key_1","email":"\(email)","scopes":[\(scopes)],"sessionUrl":"\(credential.sessionURL.absoluteString)"}
                """)
        }
        if let token = body["challengeToken"] as? String {
            guard token.hasPrefix("chal-") else { return json(401, #"{"error":"challenge expired"}"#) }
            let email = String(token.dropFirst("chal-".count))
            return (body["code"] as? String) == "123456" ? key(email) : json(401, #"{"error":"code did not match"}"#)
        }
        let email = (body["email"] as? String ?? "").lowercased()
        let password = body["password"] as? String ?? ""
        if password == "wrong" { return json(401, #"{"error":"Invalid credentials"}"#) }
        if email.hasPrefix("passkey@") { return json(403, #"{"error":"This account requires a passkey"}"#) }
        if email.hasPrefix("disabled@") { return json(403, #"{"error":"Account disabled"}"#) }
        if email.hasPrefix("limited@") { return json(429, #"{"error":"Too many attempts"}"#, headers: ["Retry-After": "3"]) }
        if email.hasPrefix("mfa@") { return json(200, #"{"mfaRequired":true,"challengeToken":"chal-\#(email)"}"#) }
        return key(email)
    }

    private func profile(for request: HTTPRequest) -> HTTPResponse {
        let key = request.credential?.bearerKey ?? ""
        let isDevice = key.hasPrefix("ep_fake_")
        let email = isDevice ? String(key.dropFirst("ep_fake_".count)) : "passkey@example.test"
        let scopes = isDevice ? #""jmap","mail:extras","settings","contacts","drive""# : #""jmap""#
        let rights = isDevice ? admin?.profileFields : nil
        return json(
            200,
            """
            {"id":"u-\(email)","email":"\(email)","name":"Ada",\(rights ?? #""role":"user","isPrimaryAdmin":false,"canManageUsers":false,"canManageDomains":false,"totpEnabled":false"#),
             "driveEnabled":\(isDevice),"requireSecondFactor":false,"timeZone":null,
             "scopes":[\(scopes)],"keyKind":"\(isDevice ? "device" : "legacy")",
             "attachmentPolicy":{"maxMb":25,"cloudThresholdBytes":3000000},
             "mailboxes":[
               {"id":"mb1","address":"\(email)","displayName":null,"type":"personal","permission":"full_access","isPrimary":true},
               {"id":"mb2","address":"support@example.test","displayName":"Support","type":"shared","permission":"read_only","isPrimary":false},
               {"id":"mb3","address":"sales@example.test","displayName":"Sales","type":"shared","permission":"send_on_behalf","isPrimary":false},
               {"id":"mb4","address":"billing@example.test","displayName":"Billing","type":"shared","permission":"send_as","isPrimary":false},
               {"id":"mb5","address":"ops@example.test","displayName":"Operations","type":"shared","permission":"full_access","isPrimary":false}]}
            """)
    }

    /// The address book of the fake account, for the recipient suggestions of the composer.
    private func contactSearch(_ request: HTTPRequest) -> HTTPResponse {
        let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "q" }?.value?.lowercased() ?? ""
        let book = [("Grace Hopper", "grace@example.test"), ("Grant Gee", "grant@example.test"), ("Billing Desk", "billing@example.test")]
        let found = book.filter { $0.0.lowercased().contains(query) || $0.1.hasPrefix(query) }.map {
            #"{"id":"c-\#($0.1)","email":"\#($0.1)","displayName":"\#($0.0)","source":"inbound","blocked":false,"remoteContentAllowed":false,"hasAvatar":false}"#
        }
        return json(200, #"{"contacts":[\#(found.joined(separator: ","))]}"#)
    }

    /// A 1x1 PNG.
    static let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
}

/// `HTTPClient` view of the fake server: like the real client, anything but 2xx is an error.
struct FakeServerHTTP: HTTPClient {
    let server: FakeServer

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let response = try server.respond(request)
        guard !(200..<300).contains(response.status) else { return response }
        switch response.status {
        case 401: throw HTTPError.unauthorized(body: response.body)
        case 403: throw HTTPError.forbidden(body: response.body)
        case 404: throw HTTPError.notFound(body: response.body)
        case 413: throw HTTPError.payloadTooLarge
        case 429:
            let retry = response.headers.first { $0.key.lowercased() == "retry-after" }.flatMap { Double($0.value) }
            throw HTTPError.rateLimited(retryAfter: retry.map { .seconds($0) })
        case 400..<500: throw HTTPError.client(status: response.status, body: response.body)
        default: throw HTTPError.server(status: response.status, body: response.body)
        }
    }
}

/// `AuthTransport` view: any status is a normal answer.
struct FakeServerAuth: AuthTransport {
    let server: FakeServer

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try server.respond(request)
    }
}

// MARK: Mail

enum FakeServices {
    static func make(credential: AccountCredential, http: any HTTPClient) throws -> AccountServices {
        let store = try AccountStore.inMemory()
        let service = FakeMailService(owner: credential.email)
        let engine = SyncEngine(store: store, service: service)
        let permissions = PermissionBook()
        let outbox = OutboxProcessor(
            store: store, service: service, reconciler: engine, configuration: OutboxConfiguration(undoDelay: .seconds(10)),
            permissions: permissions)
        let api = ServerAPIClient(baseURL: credential.serverURL, credential: credential.bearer, http: http)
        return AccountServices(
            store: store, engine: engine, outbox: outbox, backend: FakeBackend(owner: credential.email), api: api, http: http,
            permissions: permissions)
    }
}

/// The messages of the fake account. Ids are stable so the tests can address rows.
enum FakeMailbox {
    static let personal = "mb1"
    static let shared = ["mb2", "mb3", "mb4", "mb5"]

    static func rights(_ permission: MailboxPermission?) -> MailboxRights {
        let write = permission.map { $0 > .readOnly } ?? true
        return MailboxRights(
            mayReadItems: true, mayAddItems: write, mayRemoveItems: write, maySetSeen: write, maySetKeywords: write,
            mayCreateChild: write, mayRename: false, mayDelete: false, maySubmit: permission?.canSend ?? true)
    }

    static func mailboxes() -> [Mailbox] {
        func box(_ id: String, _ name: String, _ role: SystemRole? = nil, unread: Int = 0, total: Int = 0, permission: MailboxPermission? = nil) -> Mailbox {
            let owner = String(id.prefix { $0 != "~" })
            return Mailbox(
                id: id, name: name, parentId: id == owner ? nil : owner, role: role, sortOrder: 0, totalEmails: total,
                unreadEmails: unread, myRights: rights(permission))
        }
        var result = [
            box("mb1", "personal"),
            box("mb1~inbox", "Inbox", .inbox, unread: 2, total: 4),
            box("mb1~drafts", "Drafts", .drafts),
            box("mb1~sent", "Sent", .sent, total: 1),
            box("mb1~archive", "Archive", .archive),
            box("mb1~junk", "Spam", .junk),
            box("mb1~trash", "Trash", .trash),
            box("mb1~f~projects", "Projects"),
            box("mb1~f~projects2024", "Projects/2024"),
        ]
        let permissions: [String: MailboxPermission] = [
            "mb2": .readOnly, "mb3": .sendOnBehalf, "mb4": .sendAs, "mb5": .fullAccess,
        ]
        for id in shared {
            let permission = permissions[id]
            result.append(box(id, id))
            result.append(box("\(id)~inbox", "Inbox", .inbox, unread: id == "mb2" ? 1 : 0, total: id == "mb2" ? 1 : 0, permission: permission))
        }
        return result
    }

    static func emails(owner: String) -> [EmailSummary] {
        let now = Date.now
        func mail(
            _ id: String, _ subject: String, from: (String, String), minutesAgo: Double, unread: Bool = false, flagged: Bool = false,
            attachment: Bool = false, box: String = "mb1~inbox", to: (String, String)? = nil, thread: String? = nil,
            preview: String
        ) -> EmailSummary {
            var keywords: Set<Keyword> = []
            if !unread { keywords.insert(.seen) }
            if flagged { keywords.insert(.flagged) }
            return EmailSummary(
                id: id, threadId: thread ?? "t-\(id)", mailboxIds: [box], keywords: keywords,
                from: [EmailAddress(name: from.0, email: from.1)], to: [EmailAddress(name: to?.0 ?? "Ada", email: to?.1 ?? owner)], subject: subject,
                receivedAt: now.addingTimeInterval(-minutesAgo * 60), preview: preview, hasAttachment: attachment, size: 2048)
        }
        return [
            mail("m1", "Welcome to Tarle Mail", from: ("Tarle Team", "team@example.test"), minutesAgo: 5, unread: true,
                 preview: "Your account is ready. Here is how to get started with your new mailbox."),
            mail("m2", "Weekly digest", from: ("Newsletter", "news@example.net"), minutesAgo: 40, unread: true,
                 preview: "This week: three stories with pictures from our shop."),
            mail("m3", "Invoice 2026-11", from: ("Billing Desk", "billing@example.test"), minutesAgo: 600, attachment: true,
                 preview: "Please find the invoice for November attached."),
            mail("m4", "Project plan", from: ("Grace Hopper", "grace@example.test"), minutesAgo: 2000, flagged: true,
                 preview: "The plan for the next quarter, with the milestones we discussed."),
            mail("m5", "Sent hello", from: ("Ada", owner), minutesAgo: 3000, box: "mb1~sent", to: ("Grace Hopper", "grace@example.test"),
                 preview: "Hello Grace, are you free to talk about the plan?"),
            // One conversation of three messages in Archive, for the conversation reader.
            mail("c1", "Trip planning", from: ("Grace Hopper", "grace@example.test"), minutesAgo: 4000, box: "mb1~archive",
                 thread: "t-trip", preview: "Which day works for the trip to the lab?"),
            mail("c2", "Re: Trip planning", from: ("Ada", owner), minutesAgo: 3900, box: "mb1~archive",
                 to: ("Grace Hopper", "grace@example.test"), thread: "t-trip", preview: "Thursday works for me."),
            mail("c3", "Re: Trip planning", from: ("Grace Hopper", "grace@example.test"), minutesAgo: 3800, box: "mb1~archive",
                 thread: "t-trip", preview: "Thursday it is. I will book the train."),
            mail("s1", "Support request 1", from: ("Customer", "customer@example.net"), minutesAgo: 90, unread: true,
                 box: "mb2~inbox", preview: "My order has not arrived yet."),
        ]
    }

    /// The message as the server stores it: headers, a blank line, the text.
    static func source(of summary: EmailSummary) -> String {
        let from = summary.from.first.map { "\($0.name ?? "") <\($0.email)>" } ?? ""
        return [
            "Return-Path: <\(summary.from.first?.email ?? "")>", "From: \(from)",
            "To: \(summary.to.first?.email ?? "")", "Subject: \(summary.subject ?? "")",
            "Message-ID: <\(summary.id)@\(UITesting.serverHost)>", "Content-Type: text/plain; charset=utf-8", "",
            "<b>Not rendered</b> \(summary.preview)", "",
        ].joined(separator: "\r\n")
    }

    static func detail(of summary: EmailSummary) -> EmailDetail {
        switch summary.id {
        case "m2":
            EmailDetail(
                summary: summary,
                htmlBody: """
                    <p>Hello, here is the digest.</p>
                    <p><img src="https://images.example.net/hero.png" width="120" height="60" alt="Hero image"></p>
                    <p><a href="https://example.com/offer">Open the offer</a> or <a href="javascript:alert(1)">click here</a>.</p>
                    """)
        case "m3":
            EmailDetail(
                summary: summary, textBody: "Hello,\n\nthe invoice for November is attached.\n\nBest regards\nBilling Desk",
                attachments: [Attachment(blobId: BlobRef(kind: .attachment, id: "inv1"), name: "invoice-2026-11.pdf", type: "application/pdf", size: 48_211)])
        default:
            EmailDetail(summary: summary, textBody: "Hello Ada,\n\n\(summary.preview)\n\nBest regards\n\(summary.from.first?.name ?? "")")
        }
    }
}

final class FakeMailService: MailService, Sendable {
    private struct State {
        var mailboxes = FakeMailbox.mailboxes()
        var emails: [String: EmailSummary]
    }

    private let state: Mutex<State>
    private let owner: String

    init(owner: String) {
        self.owner = owner
        state = Mutex(State(emails: Dictionary(FakeMailbox.emails(owner: owner).map { ($0.id, $0) }) { first, _ in first }))
    }

    func snapshot() async throws -> ServerSnapshot {
        let identities = [
            Identity(id: IdentityID(mailboxId: "mb1", address: owner), name: "Ada", email: owner, textSignature: "Ada\nTarle Mail", htmlSignature: ""),
            Identity(id: IdentityID(mailboxId: "mb2", address: "support@example.test"), name: "Support", email: "support@example.test"),
            Identity(id: IdentityID(mailboxId: "mb3", address: "sales@example.test"), name: "Sales", email: "sales@example.test"),
            Identity(id: IdentityID(mailboxId: "mb4", address: "billing@example.test"), name: "Billing", email: "billing@example.test"),
        ]
        return state.withLock {
            ServerSnapshot(mailboxes: $0.mailboxes, mailboxState: "m1", identities: identities, emailState: "e1", threadState: "t1")
        }
    }

    func changes(_ request: ChangesRequest) async throws -> ChangesResponse {
        func unchanged(_ since: String?) -> ChangeResult? {
            since.map { .changes(ChangeSet(oldState: $0, newState: $0, hasMoreChanges: false, created: [], updated: [], destroyed: [])) }
        }
        return ChangesResponse(
            mailbox: unchanged(request.mailboxSince), email: unchanged(request.emailSince), thread: unchanged(request.threadSince))
    }

    func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        state.withLock { state in
            FetchResponse(
                mailboxes: state.mailboxes.filter { request.mailboxIds.contains($0.id) },
                emails: request.emailIds.compactMap { state.emails[$0] },
                missingEmailIds: request.emailIds.filter { state.emails[$0] == nil },
                threads: request.threadIds.map { thread in
                    ServerThread(id: thread, emailIds: state.emails.values.filter { $0.threadId == thread }.map(\.id))
                })
        }
    }

    func queryEmailIds(_ queries: [EmailListQuery]) async throws -> [[String]] {
        state.withLock { state in
            queries.map { query in
                let ids = state.emails.values.filter { $0.mailboxIds.contains(query.mailboxId) }
                    .sorted { ($0.receivedAt, $0.id) > ($1.receivedAt, $1.id) }.map(\.id)
                let start = query.anchor.map { (ids.firstIndex(of: $0) ?? -1) + query.anchorOffset } ?? query.position
                return Array(ids.dropFirst(max(start, 0)).prefix(query.limit))
            }
        }
    }

    func update(emailId: String, _ change: EmailChange) async throws -> SetOutcome {
        state.withLock { state in
            switch change {
            case .keywords(let add, let remove):
                state.emails[emailId]?.keywords.formUnion(add)
                state.emails[emailId]?.keywords.subtract(remove)
            case .move(let target):
                state.emails[emailId]?.mailboxIds = [target]
            }
            return .done
        }
    }

    func destroy(emailId: String) async throws -> SetOutcome {
        state.withLock { $0.emails[emailId] = nil }
        return .done
    }

    /// Drafts and submissions succeed; the fake server keeps neither, a send only has to leave the outbox.
    func createDraft(_ draft: EmailDraft, messageId: String, destroying: [String]) async throws -> CreateOutcome {
        .created(id: "draft-\(messageId.prefix(8))")
    }

    func submit(identityId: IdentityID, emailId: String) async throws -> CreateOutcome {
        .created(id: "submission-\(emailId)")
    }

    func lookupSend(messageId: String, draftEmailId: String?) async throws -> SendLookup {
        SendLookup(draftExists: nil, messages: [], submittedEmailIds: [])
    }

    func stateChanges(onFatalError: @escaping @Sendable (JMAPError) -> Void) -> AsyncStream<Void> {
        AsyncStream { _ in }
    }
}

struct FakeBackend: MailBackend {
    let owner: String

    func detail(emailId: String) async throws -> EmailDetail {
        guard let summary = FakeMailbox.emails(owner: owner).first(where: { $0.id == emailId }) else { throw LoadFailure.notFound }
        return FakeMailbox.detail(of: summary)
    }

    func search(filter: EmailFilter, limit: Int) async throws -> [EmailSummary] { [] }

    func upload(_ data: Data, type: String, name: String) async throws -> BlobRef {
        BlobRef(kind: .upload, id: "up-\(data.count)")
    }

    /// The raw source of a message (`msg~<id>`), or the bytes `attachment:<blob id>` for an attachment.
    func downloadAttachment(blobId: BlobRef, name: String, type: String, to destination: URL) async throws {
        if blobId.kind == .message {
            guard let summary = FakeMailbox.emails(owner: owner).first(where: { $0.id == blobId.id }) else { throw LoadFailure.notFound }
            try Data(FakeMailbox.source(of: summary).utf8).write(to: destination)
        } else {
            try Data("attachment:\(blobId.encoded)".utf8).write(to: destination)
        }
    }
}
#endif
