import Foundation
import Synchronization
import Testing
import TMAuth
import TMModel
import TMNetworking
import TMServerAPI
@testable import TMFeatures

let adminBase = "/api/v1/admin"
let adminSessionPath = "/api/v1/me/admin-session"
let stepUpPath = "/api/v1/me/step-up"
let adminToken = "adm_token_1"

/// A clock the test moves by hand; it drives the token's expiry.
final class AdminClock: Sendable {
    private let current = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { current.withLock { $0 } }
    var closure: @Sendable () -> Date { { [self] in now } }
    func advance(by seconds: TimeInterval) { current.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

/// `GET /api/v1/me` of an administrator. `primary: false` is a delegated admin with the given rights.
func adminProfileJSON(
    role: String = "admin", primary: Bool = true, canManageUsers: Bool = false, canManageDomains: Bool = false,
    totp: Bool = true, keyKind: String = "device"
) -> String {
    """
    {"id":"u1","email":"jure@example.com","name":"Jure","role":"\(role)","isPrimaryAdmin":\(primary),
     "canManageUsers":\(canManageUsers),"canManageDomains":\(canManageDomains),"driveEnabled":true,
     "requireSecondFactor":false,"totpEnabled":\(totp),"timeZone":"Europe/Zagreb","scopes":["jmap","settings"],
     "keyKind":"\(keyKind)","attachmentPolicy":{"maxMb":25,"cloudThresholdBytes":3000000},"mailboxes":[]}
    """
}

func adminSessionJSON(scopes: [String] = ["admin:users", "admin:domains", "admin:system"]) -> String {
    let list = scopes.map { "\"\($0)\"" }.joined(separator: ",")
    // 12 hours after the clock's start (2027-01-15T08:00:00Z).
    return #"{"adminToken":"\#(adminToken)","scopes":[\#(list)],"expiresAt":"2027-01-15T20:00:00.000Z"}"#
}

/// The admin context of one account around the fake server. Not unlocked.
@MainActor
struct AdminFixture {
    let context: AdminContext
    let session: AccountSession
    let http: FakeHTTP
    let clock: AdminClock

    static func make(
        profile: String? = adminProfileJSON(), keyKind: KeyKind = .device
    ) async throws -> AdminFixture {
        let f = try await Fixture.make(keyKind: keyKind, profile: profile)
        let clock = AdminClock()
        let context = AdminContext(session: f.session, now: clock.closure, sleep: instantSleep)
        return AdminFixture(context: context, session: f.session, http: f.http, clock: clock)
    }

    /// An admin fixture that went through the unlock sheet.
    static func unlocked(
        profile: String? = adminProfileJSON(), scopes: [String] = ["admin:users", "admin:domains", "admin:system"]
    ) async throws -> AdminFixture {
        let fixture = try await make(profile: profile)
        fixture.http.json("POST", adminSessionPath, adminSessionJSON(scopes: scopes))
        let unlock = AdminUnlockModel(context: fixture.context)
        #expect(await unlock.unlock(password: "pw", code: "123456"))
        return fixture
    }

    /// Requests to admin routes carry the admin token.
    func tokenOf(_ request: HTTPRequest) -> String? {
        request.headers["X-Tarle-Admin-Token"]
    }
}

// MARK: Samples

func accountJSON(
    _ id: String, name: String, role: String = "user", primary: Bool = false, disabled: Bool = false, deleted: Bool = false,
    storageUsedBytes: Int? = nil
) -> String {
    """
    {"id":"\(id)","email":"\(name.lowercased())@example.com","name":"\(name)","resetEmail":null,"role":"\(role)",
     "isPrimaryAdmin":\(primary),"disabled":\(disabled),"hasAvatar":false,"canManageMailboxes":true,
     "canManageDomains":false,"canManageUsers":false,"calendarEnabled":true,"driveEnabled":true,
     "createdAt":"2026-11-01T08:00:00.000Z","lastSignInAt":null,"deletedAt":\(deleted ? "\"2026-11-10T08:00:00.000Z\"" : "null")\(storageUsedBytes.map { #","storageUsedBytes":\#($0)"# } ?? "")}
    """
}

func accountListJSON(_ accounts: [String]) -> String {
    #"{"accounts":[\#(accounts.joined(separator: ","))],"seats":{"limit":10,"used":\#(accounts.count)}}"#
}

func accountDetailJSON(
    _ id: String, name: String, role: String = "user", editable: Bool = true, canChangeRole: Bool = true,
    passwordSet: Bool = true, forwarding: String? = nil
) -> String {
    """
    {"account":{"id":"\(id)","email":"\(name.lowercased())@example.com","name":"\(name)","role":"\(role)",
     "isPrimaryAdmin":false,"disabled":false,"canManageMailboxes":true,"canManageDomains":false,"canManageUsers":false,
     "calendarEnabled":true,"driveEnabled":false,"forwardingEmail":\(forwarding.map { "\"\($0)\"" } ?? "null"),
     "canForwardEmail":true,"hasAvatar":false,"passwordSet":\(passwordSet),"editable":\(editable),
     "canChangeRole":\(canChangeRole),"canTransferPrimary":false}}
    """
}

func domainJSON(
    _ id: String = "dom_1", host: String = "example.com", status: String = "active", routing: Bool = true,
    sending: Bool = true, skipped: Bool = false
) -> String {
    """
    {"id":"\(id)","userId":"u1","hostname":"\(host)","zoneId":"zone_1","status":"\(status)","routingStatus":"ready",
     "sendingSubdomainTag":null,"sendingProvider":"cloudflare","receivingProvider":"cloudflare","sendingRequested":true,
     "sendingEnabled":\(sending),"routingEnabled":\(routing),"dnsSkipped":\(skipped),"createdAt":"2026-10-01T08:00:00.000Z"}
    """
}

func ruleJSON(
    _ id: String, value: String, action: String = "store", priority: Int = 10, domain: String = "dom_1",
    mailbox: String? = "mb_1"
) -> String {
    """
    {"id":"\(id)","userId":"u1","domainId":"\(domain)","name":null,"enabled":true,"matchField":"recipient",
     "matchOperator":"contains","matchValue":"\(value)","action":"\(action)","mailboxId":\(mailbox.map { "\"\($0)\"" } ?? "null"),
     "forwardTo":null,"keepCopy":false,"rejectReason":null,"priority":\(priority),"lastMatchedAt":null,"matchCount":0,
     "createdAt":"2026-10-01T08:00:00.000Z"}
    """
}

func mxConflictBody(code: String = "MX_CONFLICT") -> Data {
    Data(#"{"error":"Other MX records exist","code":"\#(code)","records":[{"content":"mx.other.net","priority":10}]}"#.utf8)
}
