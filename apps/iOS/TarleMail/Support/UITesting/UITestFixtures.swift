#if DEBUG
import Foundation
import TMAuth
import TMFeatures
import TMModel
import TMNetworking
import TMServerAPI
import TMStore
import TMSync

/// The in-app fake environment for the UI tests (`-uiTesting`): a fake server for the sign-in and `/api/v1` calls, an
/// in-memory mail server behind the sync engine, and a fresh container per launch. Nothing here talks to the network.
///
/// Accounts the fake sign-in knows:
/// - `ada@example.com` / `correct-horse`: signs in with a device key;
/// - `mfa@example.com` / any password: asks for a code, which is `123456`;
/// - `passkey@example.com`: 403, the account has passkeys only;
/// - `limited@example.com`: 429 with `Retry-After: 3`;
/// - app password `tm-app-password-ok`: signs in with a mail-only key (no Drive tab).
///
/// The account may use Drive (the Drive tab shows; `-uiDrive` is accepted and changes nothing). `-uiDriveUploadFile`: "Upload from Files" of Drive sends a small fixture file instead of opening the document picker,
/// which a UI test cannot drive.
enum UITestFixtures {
    static let serverURL = URL(string: "https://mail.example.com")!
    static let sessionURL = URL(string: "https://mail.example.com/jmap/session")!
    static let deviceKey = "tm_fake_device_key"
    static let appPassword = "tm-app-password-ok"
    static let accountID = "acct-ada"
    /// `-uiAdmin`: the account is the primary administrator; `-uiDelegatedAdmin`: an admin with user and domain rights only
    /// (plans/01 M9). The fake TOTP code of the unlock is `123456`.
    static var adminVariant: FakeAdminVariant? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiAdmin") { return .primary }
        return arguments.contains("-uiDelegatedAdmin") ? .delegated : nil
    }
    /// `-uiUndoDelay <seconds>`: the undo-send delay of the account. The composer reads it from the compose settings, so the
    /// app's own `undoDelay` does not decide a send.
    static var undoSeconds: Int? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-uiUndoDelay"), arguments.indices.contains(index + 1) else { return nil }
        return Int(arguments[index + 1])
    }
    /// `-uiAgent`: the key also has the `agent` scope and the fake server answers the assistant routes.
    static var hasAgent: Bool { ProcessInfo.processInfo.arguments.contains("-uiAgent") }
    static var scopes: [String] { ["jmap", "mail:extras", "settings", "contacts", "drive"] + (hasAgent ? ["agent"] : []) }

    static var deviceCredential: AccountCredential {
        AccountCredential(
            key: deviceKey, keyId: "key-1", keyKind: .device, email: "ada@example.com", scopes: Set(scopes),
            sessionURL: sessionURL)
    }

    /// The small file that "Upload from Files" sends under `-uiDriveUploadFile`; nil without the switch.
    static func driveUploadFixture() -> URL? {
        guard ProcessInfo.processInfo.arguments.contains("-uiDriveUploadFile") else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "tm-uitest-upload-\(UUID().uuidString)", directoryHint: .isDirectory)
        let url = folder.appending(path: "uploaded-by-ui-test.txt")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("uploaded".utf8).write(to: url)
        return url
    }

    /// `dueFollowUp` starts the account with a reminder that came due (`-uiDueFollowUp`).
    static func configuration(
        dueFollowUp: Bool = false, admin: FakeAdminVariant? = adminVariant, mail: FakeMailData = FakeMailData()
    ) -> AppEnvironmentConfiguration {
        let container = FileManager.default.temporaryDirectory.appending(path: "tm-uitest-\(UUID().uuidString)", directoryHint: .isDirectory)
        UITestNetwork.use(mail)
        let http = FakeHTTPClient(
            extras: FakeExtrasServer(mail: mail, dueFollowUp: dueFollowUp, undoSeconds: undoSeconds), saves: FakeAttachmentSaves(mail: mail), admin: admin.map(FakeAdminServer.init))
        return AppEnvironmentConfiguration(
            container: container, http: http, authTransport: FakeAuthTransport(), credentials: InMemoryCredentialStore(),
            undoSendDelay: .zero,
            makeServices: { _, credential, directory in
                let store = try AccountStore(directory: directory)
                let service = FakeMailService(mail)
                let engine = SyncEngine(store: store, service: service)
                let permissions = PermissionBook()
                let outbox = OutboxProcessor(
                    store: store, service: service, reconciler: engine, configuration: OutboxConfiguration(undoDelay: .zero),
                    permissions: permissions)
                return AccountServices(
                    store: store, engine: engine, outbox: outbox, backend: FakeMailBackend(mail),
                    api: ServerAPIClient(baseURL: credential.serverURL, credential: credential.bearer, http: http), http: http,
                    permissions: permissions)
            })
    }
}

// MARK: Sign-in transport

struct FakeAuthTransport: AuthTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let host = request.url.host() ?? ""
        if host == "unreachable.example.com" { throw AuthError.transport(.cannotFindHost) }
        switch (request.method, request.url.path) {
        case (.get, "/.well-known/jmap"):
            if host == "notmail.example.com" { return HTTPResponse(status: 200, body: Data("<html></html>".utf8)) }
            return HTTPResponse(status: 301, headers: ["Location": "/jmap/session"])
        case (.get, "/jmap/session"):
            guard request.headers["Authorization"] == "Bearer \(UITestFixtures.appPassword)" else { return Self.json(401, ["error": "Unauthorized"]) }
            return Self.json(200, ["username": "ada@example.com"])
        case (.post, "/api/auth/device"):
            return Self.deviceLogin(request)
        default:
            return Self.json(404, ["error": "Not found"])
        }
    }

    private static func deviceLogin(_ request: HTTPRequest) -> HTTPResponse {
        let body = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        if body["challengeToken"] != nil {
            return (body["code"] as? String) == "123456" ? signedIn() : json(401, ["error": "Code did not match"])
        }
        let email = (body["email"] as? String)?.lowercased() ?? ""
        let password = body["password"] as? String ?? ""
        switch email {
        case "mfa@example.com": return json(200, ["mfaRequired": true, "challengeToken": "challenge-1"])
        case "passkey@example.com": return json(403, ["error": "This account requires a passkey"])
        case "limited@example.com": return json(429, ["error": "Too many attempts"], headers: ["Retry-After": "3"])
        case "ada@example.com" where password == "correct-horse": return signedIn()
        default: return json(401, ["error": "Invalid credentials"])
        }
    }

    private static func signedIn() -> HTTPResponse {
        json(
            200,
            [
                "key": UITestFixtures.deviceKey, "keyId": "key-1", "email": "ada@example.com",
                "scopes": UITestFixtures.scopes, "sessionUrl": UITestFixtures.sessionURL.absoluteString,
            ])
    }

    static func json(_ status: Int, _ object: [String: Any], headers: [String: String] = [:]) -> HTTPResponse {
        var headers = headers
        headers["Content-Type"] = "application/json"
        return HTTPResponse(status: status, headers: headers, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}

// MARK: Authenticated calls

struct FakeHTTPClient: HTTPClient {
    let extras: FakeExtrasServer
    let saves: FakeAttachmentSaves
    let drive = FakeDrive()
    let agent = FakeAgentServer()
    /// Nil for an ordinary account: the administration routes then answer like the real server does to a plain user.
    var admin: FakeAdminServer?

    /// A 1x1 PNG, what the image proxy answers.
    private static let pixel = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==") ?? Data()

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard request.credential?.bearerKey == UITestFixtures.deviceKey || request.credential?.bearerKey == UITestFixtures.appPassword else {
            throw HTTPError.unauthorized(body: Data())
        }
        let isDeviceKey = request.credential?.bearerKey == UITestFixtures.deviceKey
        if request.url.path.hasPrefix("/api/v1/drive/") {
            return try Self.checked(isDeviceKey ? drive.respond(request) : FakeAuthTransport.json(403, ["error": "Forbidden"]))
        }
        if let response = try saves.handle(request, isDeviceKey: isDeviceKey, drive: drive) {
            return try Self.checked(response)
        }
        let path = request.url.path
        if path.hasPrefix("/api/v1/agent/") {
            guard isDeviceKey, UITestFixtures.hasAgent, let response = agent.handle(request) else {
                return try Self.checked(FakeAuthTransport.json(403, ["error": "Forbidden"]))
            }
            return try Self.checked(response)
        }
        if path.hasPrefix("/api/v1/admin/") || path == "/api/v1/me/admin-session" || path == "/api/v1/me/step-up" {
            guard let admin, let response = admin.handle(request, isDeviceKey: isDeviceKey) else {
                return try Self.checked(FakeAuthTransport.json(403, ["error": "admin_required"]))
            }
            return try Self.checked(response)
        }
        if let response = extras.handle(request, isDeviceKey: isDeviceKey) {
            return try Self.checked(response)
        }
        switch (request.method, request.url.path) {
        case (.get, "/api/v1/me"):
            return FakeAuthTransport.json(
                200, Self.profile(legacy: request.credential?.bearerKey == UITestFixtures.appPassword, admin: admin))
        case (.get, "/api/v1/remote-images"):
            return HTTPResponse(status: 200, headers: ["Content-Type": "image/png"], body: Self.pixel)
        case (.delete, "/api/auth/device"), (.delete, "/api/mobile/push"):
            return FakeAuthTransport.json(200, ["ok": true])
        default:
            throw HTTPError.notFound(body: Data())
        }
    }

    /// The real client throws for every non-2xx answer.
    private static func checked(_ response: HTTPResponse) throws -> HTTPResponse {
        switch response.status {
        case 200..<300: return response
        case 401: throw HTTPError.unauthorized(body: response.body)
        case 403: throw HTTPError.forbidden(body: response.body)
        case 404: throw HTTPError.notFound(body: response.body)
        case 413: throw HTTPError.payloadTooLarge
        default: throw HTTPError.client(status: response.status, body: response.body)
        }
    }

    private static func profile(legacy: Bool, admin: FakeAdminServer?) -> [String: Any] {
        let isAdmin = !legacy && admin != nil
        return [
            "id": UITestFixtures.accountID, "email": "ada@example.com", "name": "Ada Lovelace", "role": isAdmin ? "admin" : "user",
            "isPrimaryAdmin": isAdmin && admin?.isPrimary == true, "canManageUsers": isAdmin, "canManageDomains": isAdmin,
            "driveEnabled": true, "requireSecondFactor": false, "totpEnabled": isAdmin,
            "scopes": legacy ? ["jmap"] : UITestFixtures.scopes, "keyKind": legacy ? "legacy" : "device",
            "attachmentPolicy": ["maxMb": 20, "cloudThresholdBytes": 10_485_760],
            "mailboxes": [
                [
                    "id": FakeMailData.personal, "address": "ada@example.com", "displayName": "Ada Lovelace",
                    "type": "personal", "permission": "full_access", "isPrimary": true,
                ],
                [
                    "id": FakeMailData.shared, "address": "team@example.com", "displayName": "Team Support",
                    "type": "shared", "permission": "read_only", "isPrimary": false,
                ],
            ],
        ]
    }
}
#endif
