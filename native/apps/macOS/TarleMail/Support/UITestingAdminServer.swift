#if DEBUG
import Foundation
import Synchronization
import TMNetworking

/// Which administrator the fake server signs in (`-uiTestingAdmin`, `-uiTestingDelegatedAdmin`).
enum FakeAdminVariant: Sendable {
    /// The primary admin: users, domains and the system area.
    case primary
    /// An admin with user and domain rights who is not the primary admin: no system area, no admins, no roles.
    case delegated
}

/// The `/api/v1/me/admin-session`, `/api/v1/me/step-up` and `/api/v1/admin/**` routes of the fake server (plans/01
/// M9). The fake TOTP code is `123456`; the password `wrong` is refused. Admin routes need the token the admin session
/// issued, and a token that was revoked (``revokeTokens()``) is refused like the real server does.
///
/// Fixed data the tests rely on: accounts `ada` (the signed-in admin), `grace`, `linus` (a second admin) and the deleted
/// `old`; mailboxes of every account plus the shared `support@example.test`; domains `example.test`, `example.org` (with
/// another service's MX records, so setting Cloudflare sending asks first) and the pending `new.example.test`;
/// connecting `conflict.test` asks about MX records, too.
final class FakeAdminServer: Sendable {
    struct Person: Sendable {
        var id: String
        var email: String
        var name: String
        var role: String
        var isPrimary = false
        var disabled = false
        var canManageDomains = false
        var canManageUsers = false
        var driveEnabled = true
        var forwarding: String?
        var passwordSet = true
        var deletedAt: Date?
        var createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        var lastSignInAt: Date?
        var storageUsedBytes = 0
    }

    struct Box: Sendable {
        var id: String
        var ownerID: String
        var localPart: String
        var domainID: String
        var displayName: String?
        var shared = false
        var isPrimary = false
        var storageLimitGb: Double?
        var dailySendLimit: Int?
    }

    struct Domain: Sendable {
        var id: String
        var hostname: String
        var status = "active"
        var sendingProvider = "cloudflare"
        var receivingProvider = "cloudflare"
        var sendingEnabled = true
        var dnsSkipped = false
        var foreignMX = false
        var fallback: [String] = []
        var tracking: String?
        var hasLogo = false
    }

    struct Rule: Sendable {
        var id: String
        var domainID: String
        var name: String?
        var enabled: Bool
        var field: String
        var op: String
        var value: String
        var action: String
        var mailboxID: String?
        var forwardTo: String?
        var keepCopy: Bool
        var rejectReason: String?
        var priority: Int
    }

    struct Hook: Sendable {
        var id: String
        var url: String
        var description: String?
        var events: [String]
        var enabled = true
        var maxAttempts = 5
        var secret: String
    }

    struct Delivery: Sendable {
        var id: String
        var hookID: String
        var status: String
    }

    struct Backup: Sendable {
        var id: String
        var status: String
        var trigger: String
        var createdAt: Date
    }

    struct State: Sendable {
        let me = "u-ada@example.test"
        var people = [
            Person(
                id: "u-ada@example.test", email: "ada@example.test", name: "Ada", role: "admin", isPrimary: true,
                canManageDomains: true, canManageUsers: true, lastSignInAt: Date(), storageUsedBytes: 150_000_000),
            Person(
                id: "u-grace", email: "grace@example.test", name: "Grace Hopper", role: "user",
                lastSignInAt: Date().addingTimeInterval(-86400), storageUsedBytes: 25_000_000),
            Person(id: "u-linus", email: "linus@example.test", name: "Linus Torvalds", role: "admin", canManageUsers: true),
            Person(id: "u-old", email: "old@example.test", name: "Old Account", role: "user", deletedAt: Date().addingTimeInterval(-86400 * 3)),
        ]
        var boxes = [
            Box(id: "ab-ada", ownerID: "u-ada@example.test", localPart: "ada", domainID: "d1", displayName: "Ada", isPrimary: true),
            Box(id: "ab-grace", ownerID: "u-grace", localPart: "grace", domainID: "d1", displayName: "Grace", isPrimary: true),
            Box(id: "ab-linus", ownerID: "u-linus", localPart: "linus", domainID: "d1", isPrimary: true),
            Box(id: "ab-support", ownerID: "u-ada@example.test", localPart: "support", domainID: "d1", displayName: "Support", shared: true),
        ]
        var access: [String: [String: String]] = ["ab-support": ["u-grace": "read_only"]]
        var aliases: [String: [(id: String, domainID: String, localPart: String)]] = ["ab-grace": [("al-1", "d1", "g")]]
        var domains = [
            Domain(id: "d1", hostname: "example.test"),
            Domain(id: "d2", hostname: "example.org", foreignMX: true),
            Domain(id: "d3", hostname: "new.example.test", status: "pending", sendingProvider: "none", sendingEnabled: false),
        ]
        var rules = [
            Rule(
                id: "r1", domainID: "d1", name: "Invoices", enabled: true, field: "sender", op: "contains", value: "billing",
                action: "store", mailboxID: "ab-grace", keepCopy: false, priority: 100),
            Rule(
                id: "r2", domainID: "d1", name: nil, enabled: true, field: "recipient", op: "contains", value: "*", action: "reject",
                keepCopy: false, rejectReason: "No such address", priority: 0),
        ]
        var hooks = [Hook(id: "wh1", url: "https://hooks.example.net/in", description: "Billing", events: ["message.inbound"], secret: "whsec_initial")]
        var deliveries = [Delivery(id: "dl1", hookID: "wh1", status: "failed")]
        var backups = [Backup(id: "bk1", status: "completed", trigger: "scheduled", createdAt: Date().addingTimeInterval(-86400))]
        var general = (attachmentMb: 20, drive: Double?.none, mailbox: Double?(5), send: Int?(500))
        var limits: [String: (daily: Int?, monthly: Int?)] = [:]
        var tokens: Set<String> = []
        var stepUps: [String: String] = [:]
        var counter = 0
        /// Every call that changed something, in order, for the tests ("step-up", "reset u-grace", ...).
        var log: [String] = []
    }

    let variant: FakeAdminVariant
    let state = Mutex(State())

    init(variant: FakeAdminVariant) {
        self.variant = variant
    }

    var calls: [String] { state.withLock { $0.log } }
    var isPrimary: Bool { variant == .primary }

    /// The server forgets every admin token, as after a new sign-in on another device.
    func revokeTokens() {
        state.withLock { $0.tokens = [] }
    }

    // MARK: Profile

    /// The fields of `/api/v1/me` that the administration reads.
    var profileFields: String {
        #""role":"admin","isPrimaryAdmin":\#(isPrimary),"canManageUsers":true,"canManageDomains":true,"totpEnabled":true"#
    }

    // MARK: Routing

    struct Call {
        var method: HTTPMethod
        var route: [String]
        var query: [URLQueryItem]
        var body: [String: Any]
        var headers: [String: String]

        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        func string(_ name: String) -> String? { body[name] as? String }
        func bool(_ name: String) -> Bool? { body[name] as? Bool }
        func int(_ name: String) -> Int? { body[name] as? Int }
    }

    /// The answer to an admin route, nil for any other.
    func handle(_ request: HTTPRequest, isDeviceKey: Bool) -> HTTPResponse? {
        let parts = request.url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3, parts[0] == "api", parts[1] == "v1" else { return nil }
        let route = Array(parts.dropFirst(2))
        let isSession = route == ["me", "admin-session"] || route == ["me", "step-up"]
        guard isSession || route.first == "admin" else { return nil }
        guard isDeviceKey else { return Self.json(403, ["error": "device_key_required"]) }
        let body = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let call = Call(
            method: request.method, route: route, query: URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? [],
            body: body, headers: request.headers)
        if route == ["me", "admin-session"] { return session(call) }
        if route == ["me", "step-up"] { return stepUp(call) }
        let token = request.headers.first { $0.key.lowercased() == "x-tarle-admin-token" }?.value
        guard let token, state.withLock({ $0.tokens.contains(token) }) else {
            return Self.json(403, ["error": token == nil ? "Admin token required" : "Invalid admin token"])
        }
        switch route.dropFirst().first {
        case "accounts": return accounts(call)
        case "mailboxes": return mailboxes(call)
        case "domains": return domains(call)
        case "routing-rules": return routingRules(call)
        case "system":
            guard isPrimary else { return Self.json(403, ["error": "Forbidden"]) }
            return system(call)
        default: return nil
        }
    }

    // MARK: Admin session and step-up

    private func session(_ call: Call) -> HTTPResponse {
        switch call.method {
        case .post:
            let password = call.string("password") ?? ""
            let code = call.string("code") ?? ""
            if password == "limit" { return Self.json(429, ["error": "rate_limited"], headers: ["Retry-After": "2"]) }
            if password == "wrong" { return Self.json(400, ["error": "password_incorrect"]) }
            guard code == "123456" else { return Self.json(401, ["error": "code_mismatch"]) }
            let token = state.withLock { state -> String in
                state.counter += 1
                let token = "adm-\(state.counter)"
                state.tokens = [token]
                return token
            }
            let scopes = isPrimary ? #""admin:users","admin:domains","admin:system""# : #""admin:users","admin:domains""#
            let expires = Date().addingTimeInterval(12 * 3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            return Self.raw(200, #"{"adminToken":"\#(token)","scopes":[\#(scopes)],"expiresAt":"\#(expires)"}"#)
        case .delete:
            state.withLock { $0.tokens = [] }
            return Self.json(200, [:])
        default:
            return Self.json(404, ["error": "not found"])
        }
    }

    private func stepUp(_ call: Call) -> HTTPResponse {
        let token = call.headers.first { $0.key.lowercased() == "x-tarle-admin-token" }?.value
        guard let token, state.withLock({ $0.tokens.contains(token) }) else {
            return Self.json(403, ["error": "Admin token required"])
        }
        guard let action = call.string("action"), let target = call.string("targetUserId") else {
            return Self.json(400, ["error": "invalid_request"])
        }
        if call.string("password") == "wrong" { return Self.json(400, ["error": "password_incorrect"]) }
        guard let code = call.string("code") else { return Self.json(401, ["error": "verification_required"]) }
        guard code == "123456" else { return Self.json(401, ["error": "code_mismatch"]) }
        let stepUp = state.withLock { state -> String in
            state.counter += 1
            let stepUp = "su-\(state.counter)"
            state.stepUps[stepUp] = "\(action)|\(target)"
            state.log.append("step-up \(action) \(target)")
            return stepUp
        }
        return Self.json(200, ["stepUpToken": stepUp])
    }

    // MARK: Accounts

    private func accountJSON(_ person: Person, detail: Bool = false) -> [String: Any] {
        var json: [String: Any] = [
            "id": person.id, "email": person.email, "name": person.name, "role": person.role, "isPrimaryAdmin": person.isPrimary,
            "disabled": person.disabled, "hasAvatar": false, "canManageMailboxes": true, "canManageDomains": person.canManageDomains,
            "canManageUsers": person.canManageUsers, "calendarEnabled": true, "driveEnabled": person.driveEnabled,
        ]
        if detail {
            json["forwardingEmail"] = person.forwarding ?? NSNull()
            json["canForwardEmail"] = true
            json["passwordSet"] = person.passwordSet
            json["editable"] = isPrimary || person.role != "admin"
            json["canChangeRole"] = isPrimary && !person.isPrimary
            json["canTransferPrimary"] = isPrimary && !person.isPrimary
        } else {
            json["createdAt"] = Self.iso(person.createdAt)
            json["lastSignInAt"] = person.lastSignInAt.map(Self.iso) ?? NSNull()
            json["storageUsedBytes"] = person.storageUsedBytes
            json["deletedAt"] = person.deletedAt.map(Self.iso) ?? NSNull()
        }
        return json
    }

    private func accounts(_ call: Call) -> HTTPResponse {
        let route = call.route
        if route.count == 2 {
            switch call.method {
            case .get:
                return state.withLock { state in
                    Self.json(200, ["accounts": state.people.map { accountJSON($0) }, "seats": ["limit": 10, "used": state.people.count]])
                }
            case .post:
                guard let username = call.string("username"), let domainID = call.string("domainId") else {
                    return Self.json(400, ["error": "username and domainId required"])
                }
                let role = call.string("role") ?? "user"
                if role == "admin", !isPrimary { return Self.json(403, ["error": "Only the primary admin creates admins"]) }
                return state.withLock { state in
                    guard let domain = state.domains.first(where: { $0.id == domainID }) else { return Self.json(404, ["error": "Domain not found"]) }
                    let email = "\(username)@\(domain.hostname)"
                    if state.people.contains(where: { $0.email == email }) { return Self.json(409, ["error": "Address already taken"]) }
                    let person = Person(
                        id: "u-\(username)", email: email, name: username, role: role, canManageDomains: false, canManageUsers: false)
                    state.people.append(person)
                    state.boxes.append(Box(id: "ab-\(username)", ownerID: person.id, localPart: username, domainID: domainID, isPrimary: true))
                    state.log.append("create \(email)")
                    return Self.json(200, ["account": accountJSON(person)])
                }
            case .delete:
                let ids = call.body["ids"] as? [String] ?? []
                let transfer = call.string("transferToId")
                return state.withLock { state in
                    if ids.contains(state.me) { return Self.json(400, ["error": "You cannot delete yourself"]) }
                    var deleted = 0
                    for id in ids {
                        guard let index = state.people.firstIndex(where: { $0.id == id }) else { continue }
                        if state.people[index].isPrimary { return Self.json(403, ["error": "The primary admin cannot be deleted"]) }
                        state.people[index].deletedAt = Date()
                        deleted += 1
                    }
                    state.log.append("delete \(ids.joined(separator: ",")) transfer \(transfer ?? "-")")
                    return Self.json(200, ["deleted": deleted])
                }
            default: break
            }
            return Self.json(404, ["error": "not found"])
        }
        let id = route[2]
        if route.count == 3 {
            switch call.method {
            case .get:
                return state.withLock { state in
                    state.people.first { $0.id == id }.map { Self.json(200, ["account": accountJSON($0, detail: true)]) }
                        ?? Self.json(404, ["error": "Not found"])
                }
            case .patch: return patchAccount(id: id, call)
            default: break
            }
        }
        if route.count == 4 {
            switch (route[3], call.method) {
            case ("mailboxes", .get):
                return state.withLock { state in
                    let rows = state.boxes.filter { $0.ownerID == id }.map { box -> [String: Any] in
                        let host = state.domains.first { $0.id == box.domainID }?.hostname ?? ""
                        return [
                            "id": box.id, "localPart": box.localPart, "displayName": box.displayName ?? NSNull(), "domainId": box.domainID,
                            "hostname": host, "type": box.shared ? "shared" : "personal", "storageUsedBytes": 150_000_000,
                            "storageLimitBytes": (box.storageLimitGb ?? state.general.mailbox).map { Int($0 * 1_073_741_824) } ?? NSNull(),
                            "dailySendLimit": (box.dailySendLimit ?? state.general.send).map { $0 as Any } ?? NSNull(),
                        ]
                    }
                    return Self.json(200, ["mailboxes": rows])
                }
            case ("restore", .post):
                return state.withLock { state in
                    guard let index = state.people.firstIndex(where: { $0.id == id }), state.people[index].deletedAt != nil else {
                        return Self.json(409, ["error": "The account is not deleted"])
                    }
                    state.people[index].deletedAt = nil
                    state.log.append("restore \(id)")
                    return Self.json(200, [:])
                }
            case ("recovery", .post):
                return state.withLock { state in
                    guard let token = call.string("stepUpToken"), state.stepUps[token] == "admin.recovery_link|\(id)" else {
                        return Self.json(401, ["error": "verification_required"])
                    }
                    state.stepUps[token] = nil
                    state.log.append("recovery \(id)")
                    return Self.json(200, ["link": "https://\(UITesting.serverHost)/passkeys/enrol?t=abc123", "expiresInMinutes": 30])
                }
            default: break
            }
        }
        return Self.json(404, ["error": "not found"])
    }

    private func patchAccount(id: String, _ call: Call) -> HTTPResponse {
        state.withLock { state in
            guard let index = state.people.firstIndex(where: { $0.id == id }) else { return Self.json(404, ["error": "Not found"]) }
            if !isPrimary, state.people[index].role == "admin" { return Self.json(403, ["error": "Forbidden"]) }
            if let password = call.string("password") {
                guard let token = call.string("stepUpToken"), state.stepUps[token] == "admin.password_reset|\(id)" else {
                    return Self.json(401, ["error": "verification_required"])
                }
                guard (8...128).contains(password.count) else { return Self.json(400, ["error": "Password must be 8 to 128 characters"]) }
                state.stepUps[token] = nil
                state.log.append("password \(id)")
                return Self.json(200, ["ok": true])
            }
            if let name = call.string("name") { state.people[index].name = name }
            if let role = call.string("role") {
                if role != state.people[index].role, !isPrimary { return Self.json(403, ["error": "Forbidden"]) }
                state.people[index].role = role
            }
            if let disabled = call.bool("disabled") { state.people[index].disabled = disabled }
            if let drive = call.bool("driveEnabled") { state.people[index].driveEnabled = drive }
            if let rights = call.bool("canManageDomains") { state.people[index].canManageDomains = rights }
            if let rights = call.bool("canManageUsers") { state.people[index].canManageUsers = rights }
            if call.body.keys.contains("forwardingEmail") {
                let address = call.string("forwardingEmail") ?? ""
                state.people[index].forwarding = address.isEmpty ? nil : address
            }
            state.log.append("update \(id)")
            return Self.json(200, ["ok": true])
        }
    }

    // MARK: Mailboxes

    private func mailboxes(_ call: Call) -> HTTPResponse {
        let route = call.route
        if route.count == 2, call.method == .post {
            guard let domainID = call.string("domainId"), let local = call.string("localPart") else {
                return Self.json(400, ["error": "domainId and localPart required"])
            }
            return state.withLock { state in
                guard let domain = state.domains.first(where: { $0.id == domainID }) else { return Self.json(404, ["error": "Domain not found"]) }
                if state.boxes.contains(where: { $0.localPart == local && $0.domainID == domainID }) {
                    return Self.json(409, ["error": "Address already taken"])
                }
                let shared = call.string("type") == "shared"
                let owner = call.string("ownerUserId") ?? state.me
                let box = Box(
                    id: "ab-\(local)", ownerID: owner, localPart: local, domainID: domainID, displayName: call.string("displayName"),
                    shared: shared)
                state.boxes.append(box)
                state.log.append("create-mailbox \(local)@\(domain.hostname)")
                return Self.json(200, ["id": box.id, "address": "\(local)@\(domain.hostname)", "type": shared ? "shared" : "personal"])
            }
        }
        guard route.count >= 3 else { return Self.json(404, ["error": "not found"]) }
        let id = route[2]
        return state.withLock { state in
            guard let index = state.boxes.firstIndex(where: { $0.id == id }) else { return Self.json(404, ["error": "Mailbox not found"]) }
            let box = state.boxes[index]
            let host = state.domains.first { $0.id == box.domainID }?.hostname ?? ""
            let owner = state.people.first { $0.id == box.ownerID }
            switch (route.count, route.count > 3 ? route[3] : "", call.method) {
            case (3, _, .get): return Self.json(200, ["mailbox": settings(box, host: host)])
            case (3, _, .patch):
                if call.body.keys.contains("storageLimitGb") { state.boxes[index].storageLimitGb = call.body["storageLimitGb"] as? Double }
                if call.body.keys.contains("dailySendLimit") { state.boxes[index].dailySendLimit = call.body["dailySendLimit"] as? Int }
                if let name = call.string("displayName") { state.boxes[index].displayName = name }
                state.log.append("update-mailbox \(id)")
                return Self.json(200, ["mailbox": settings(state.boxes[index], host: host)])
            case (3, _, .delete):
                state.boxes.remove(at: index)
                state.log.append("delete-mailbox \(box.localPart)@\(host)")
                return Self.json(200, [:])
            case (4, "storage", .get):
                let own: [String: Any] = [
                    "storageLimitBytes": box.storageLimitGb.map { Int($0 * 1_073_741_824) } ?? NSNull(),
                    "dailySendLimit": box.dailySendLimit ?? NSNull(),
                ]
                let storage: [String: Any] = [
                    "usedBytes": 150_000_000, "limitBytes": Int((box.storageLimitGb ?? state.general.mailbox ?? 0) * 1_073_741_824),
                    "dailySendLimit": (box.dailySendLimit ?? state.general.send).map { $0 as Any } ?? NSNull(), "sentToday": 12, "own": own,
                    "defaults": ["storageBytes": 5_368_709_120, "dailySend": 500], "canEditLimits": true,
                ]
                return Self.json(200, ["storage": storage])
            case (4, "ownership", .get):
                let candidates = state.people.filter { $0.deletedAt == nil }.map { ["id": $0.id, "name": $0.name, "email": $0.email] }
                return Self.json(
                    200,
                    [
                        "type": box.shared ? "shared" : "personal", "ownerUserId": box.ownerID, "ownerName": owner?.name ?? "",
                        "ownerEmail": owner?.email ?? "", "isPrimary": box.isPrimary, "canChange": !box.isPrimary, "accounts": candidates,
                    ])
            case (4, "ownership", .post):
                if box.isPrimary { return Self.json(409, ["error": "Primary mailbox"]) }
                if call.string("type") == "shared" {
                    state.boxes[index].shared = true
                } else if let ownerID = call.string("ownerUserId") {
                    state.boxes[index].shared = false
                    state.boxes[index].ownerID = ownerID
                    state.access[id] = nil
                }
                state.log.append("ownership \(id)")
                return Self.json(200, [:])
            case (4, "access", .get):
                guard box.shared else { return Self.json(404, ["error": "Not a shared mailbox"]) }
                let granted = state.access[id] ?? [:]
                let members = granted.sorted { $0.key < $1.key }.compactMap { userID, permission -> [String: Any]? in
                    guard let person = state.people.first(where: { $0.id == userID }) else { return nil }
                    return [
                        "id": "acc-\(userID)", "userId": userID, "userEmail": person.email, "userName": person.name,
                        "permission": permission, "createdAt": Self.iso(Date()),
                    ]
                }
                let available = state.people.filter { $0.deletedAt == nil && $0.id != state.me && granted[$0.id] == nil }
                    .map { ["id": $0.id, "email": $0.email, "name": $0.name, "role": $0.role] }
                return Self.json(200, ["members": members, "availableUsers": available])
            case (4, "access", .post):
                guard let userID = call.string("userId"), let permission = call.string("permission") else {
                    return Self.json(400, ["error": "userId and permission required"])
                }
                state.access[id, default: [:]][userID] = permission
                state.log.append("grant \(userID) \(permission)")
                return Self.json(200, [:])
            case (4, "access", .delete):
                if let userID = call.value("userId") { state.access[id]?[userID] = nil }
                state.log.append("revoke \(call.value("userId") ?? "")")
                return Self.json(200, [:])
            case (4, "aliases", .get):
                return Self.json(200, aliasList(id, state))
            case (4, "aliases", .post):
                guard let domainID = call.string("domainId"), let local = call.string("localPart") else {
                    return Self.json(400, ["error": "domainId and localPart required"])
                }
                state.counter += 1
                state.aliases[id, default: []].append(("al-\(state.counter + 1)", domainID, local))
                state.log.append("alias+ \(local)")
                return Self.json(200, ["aliases": aliasList(id, state)["aliases"] ?? []])
            case (4, "aliases", .delete):
                state.aliases[id]?.removeAll { $0.id == call.value("aliasId") }
                state.log.append("alias- \(call.value("aliasId") ?? "")")
                return Self.json(200, ["aliases": aliasList(id, state)["aliases"] ?? []])
            default:
                return Self.json(404, ["error": "not found"])
            }
        }
    }

    private func settings(_ box: Box, host: String) -> [String: Any] {
        [
            "id": box.id, "userId": box.ownerID, "domainId": box.domainID, "localPart": box.localPart, "hostname": host,
            "displayName": box.displayName ?? NSNull(), "signature": NSNull(), "autoReplyEnabled": false, "autoReplySubject": "",
            "autoReplyBody": "", "type": box.shared ? "shared" : "personal", "disabled": false, "hasAvatar": false,
            "canManageSharing": true, "isPrimary": box.isPrimary,
        ]
    }

    private func aliasList(_ id: String, _ state: State) -> [String: Any] {
        let rows = (state.aliases[id] ?? []).map { alias -> [String: Any] in
            let host = state.domains.first { $0.id == alias.domainID }?.hostname ?? ""
            return ["id": alias.id, "domainId": alias.domainID, "localPart": alias.localPart, "hostname": host, "createdAt": Self.iso(Date())]
        }
        return ["aliases": rows, "availableDomains": state.domains.map { ["id": $0.id, "hostname": $0.hostname] }]
    }

    // MARK: Encoding

    static func iso(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func json(_ status: Int, _ object: [String: Any], headers: [String: String] = [:]) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: headers, body: data)
    }

    static func raw(_ status: Int, _ text: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: [:], body: Data(text.utf8))
    }
}
#endif
