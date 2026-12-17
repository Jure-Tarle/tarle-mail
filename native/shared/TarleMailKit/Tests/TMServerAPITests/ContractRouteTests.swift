import Foundation
import Testing

/// plans/03 S11: "Für jede Route ein Vertragstest mit Erfolg, 401, 403 und Validierungsfehler". The suites per route group
/// (ContractTests, ContractMailExtrasTests, ContractDriveTests, ContractAdminTests) cover success and most refusals through
/// the typed client. This suite walks every method of every native `/api/v1` route the apps use and checks the three
/// refusals the server gives before a route does any work:
///
/// - 401 for a key the server does not know,
/// - 403 for a key without the route's scope, and for the admin routes for an admin's key without an admin token,
/// - 400 for a malformed JSON body on every route that reads one, sent with full authorization and fixture ids.
///
/// The scope of each route is read from the server code (`authenticateNativeRequest(env, request, "<scope>")`,
/// `authenticateNativeAdmin`, `authenticateDomainAdmin`, `authorizeAdminSystem`, `authorizeNativeDrive`). The older
/// `/api/v1/accounts`, `/api/v1/mailboxes`, `/api/v1/domains` and `/api/v1/storage` routes take admin API keys, not device
/// keys; the apps do not call them, so they are not part of S11.
@Suite("Contract.routes", .tags(.contract), .serialized, .enabled(if: ContractEnvironment.isConfigured, ContractEnvironment.skipMessage))
struct ContractRouteTests {
    /// Who may call a route.
    enum Gate: Sendable {
        /// A device key; every key carries `jmap`, so no key is refused for scope.
        case anyKey
        /// A device key with this scope.
        case scope(String)
        /// A device key of an admin plus an admin token.
        case admin
    }

    struct Route: Sendable, CustomTestStringConvertible {
        var method: String
        var path: String
        var gate: Gate
        /// The status for a key without the scope. 403 everywhere but `POST /api/v1/send`: that route also serves the
        /// public API with API keys and answers every key without `send` or `mail:extras` with 401 (server
        /// `src/app/api/v1/send/route.ts:17`). Changing it would change the public API; the apps only call it for "Send
        /// Later", which they offer only with `mail:extras`.
        var missingScopeStatus = 403
        var testDescription: String { "\(method) \(path)" }
    }

    /// Every method of every native route (server tree `src/app/api/v1`, 29.11.2026). Ids are placeholders: the refusals
    /// come before the route looks anything up.
    static let routes: [Route] = {
        func r(_ methods: String, _ path: String, _ gate: Gate) -> [Route] {
            methods.split(separator: " ").map { Route(method: String($0), path: path, gate: gate) }
        }
        let extras = Gate.scope("mail:extras"), settings = Gate.scope("settings"), contacts = Gate.scope("contacts")
        let drive = Gate.scope("drive"), admin = Gate.admin
        return [
            r("GET", "api/v1/me", .anyKey),
            r("POST DELETE", "api/v1/me/admin-session", .anyKey),
            r("POST", "api/v1/me/step-up", admin),
            r("GET", "api/v1/remote-images", .anyKey),
            // Mail extras (B3)
            // Without `view` this is the older API-key route; the apps call the native list views.
            r("GET", "api/v1/messages?view=snoozed", extras),
            r("GET", "api/v1/messages/counts", extras),
            r("GET", "api/v1/scheduled", extras),
            [Route(method: "POST", path: "api/v1/send", gate: extras, missingScopeStatus: 401)],
            r("POST DELETE", "api/v1/messages/m-1/snooze", extras),
            r("POST", "api/v1/messages/m-1/cancel-schedule", extras),
            r("POST", "api/v1/messages/m-1/reschedule", extras),
            r("POST", "api/v1/messages/m-1/send-now", extras),
            r("POST", "api/v1/messages/m-1/follow-up", extras),
            r("GET POST", "api/v1/messages/m-1/notes", extras),
            r("PATCH DELETE", "api/v1/messages/m-1/notes/n-1", extras),
            r("GET", "api/v1/messages/m-1/opens", extras),
            r("GET", "api/v1/messages/m-1/authentication", extras),
            r("GET", "api/v1/messages/m-1/bimi-logo", extras),
            r("POST", "api/v1/messages/m-1/unsubscribe", extras),
            r("POST", "api/v1/messages/m-1/attachments/a-1/save-to-drive", extras),
            r("GET POST", "api/v1/follow-ups", extras),
            r("PATCH DELETE", "api/v1/follow-ups/f-1", extras),
            r("GET POST", "api/v1/templates", extras),
            r("PATCH DELETE", "api/v1/templates/t-1", extras),
            // Settings (B4)
            r("GET", "api/v1/settings/attachment-policy", settings),
            r("GET PATCH", "api/v1/settings/compose", settings),
            r("GET", "api/v1/settings/devices", settings),
            r("DELETE", "api/v1/settings/devices/d-1", settings),
            r("PATCH", "api/v1/settings/forwarding", settings),
            r("GET PATCH", "api/v1/settings/mailboxes/mb-1", settings),
            r("PUT", "api/v1/settings/mailboxes/colors", settings),
            r("PUT", "api/v1/settings/mailboxes/order", settings),
            r("GET", "api/v1/settings/mailboxes/preferences", settings),
            r("GET", "api/v1/settings/profile/avatar", settings),
            r("GET PATCH", "api/v1/settings/profile", settings),
            r("GET PATCH", "api/v1/settings/recipient-addresses", settings),
            r("GET PATCH POST DELETE", "api/v1/settings/remote-content", settings),
            r("GET POST", "api/v1/settings/routing-rules", settings),
            r("PATCH DELETE", "api/v1/settings/routing-rules/r-1", settings),
            r("GET PATCH", "api/v1/settings/shortcuts", settings),
            r("GET PATCH", "api/v1/settings/spam", settings),
            r("PATCH", "api/v1/settings/time-zone", settings),
            r("GET PATCH", "api/v1/settings/trash-retention", settings),
            // Contacts (B5)
            r("GET POST PATCH DELETE", "api/v1/contacts", contacts),
            r("GET", "api/v1/contacts/search", contacts),
            r("POST DELETE", "api/v1/contacts/block", contacts),
            r("GET", "api/v1/contacts/avatar", contacts),
            // Drive (B6)
            r("GET POST", "api/v1/drive/items", drive),
            r("PATCH DELETE", "api/v1/drive/items/i-1", drive),
            r("GET", "api/v1/drive/items/i-1/content", drive),
            r("POST", "api/v1/drive/items/i-1/link", drive),
            r("GET POST DELETE", "api/v1/drive/items/i-1/shares", drive),
            r("POST", "api/v1/drive/items/bulk", drive),
            r("GET", "api/v1/drive/folders", drive),
            r("POST", "api/v1/drive/attachments", drive),
            r("GET", "api/v1/drive/attachments/a-1/content", drive),
            r("POST", "api/v1/drive/upload", drive),
            r("PUT POST DELETE", "api/v1/drive/upload/u-1", drive),
            // Administration (B7–B9)
            r("GET POST DELETE", "api/v1/admin/accounts", admin),
            r("GET PATCH", "api/v1/admin/accounts/u-1", admin),
            r("GET", "api/v1/admin/accounts/u-1/mailboxes", admin),
            r("POST", "api/v1/admin/accounts/u-1/recovery", admin),
            r("POST", "api/v1/admin/accounts/u-1/restore", admin),
            r("POST", "api/v1/admin/mailboxes", admin),
            r("GET PATCH DELETE", "api/v1/admin/mailboxes/mb-1", admin),
            r("GET POST DELETE", "api/v1/admin/mailboxes/mb-1/access", admin),
            r("GET POST DELETE", "api/v1/admin/mailboxes/mb-1/aliases", admin),
            r("GET POST", "api/v1/admin/mailboxes/mb-1/ownership", admin),
            r("GET", "api/v1/admin/mailboxes/mb-1/storage", admin),
            r("GET POST", "api/v1/admin/domains", admin),
            r("POST", "api/v1/admin/domains/check", admin),
            r("GET PATCH DELETE", "api/v1/admin/domains/d-1", admin),
            r("GET PUT DELETE", "api/v1/admin/domains/d-1/bimi", admin),
            r("GET", "api/v1/admin/domains/d-1/dns", admin),
            r("GET PUT", "api/v1/admin/domains/d-1/fallback", admin),
            r("GET POST", "api/v1/admin/domains/d-1/health", admin),
            r("GET PUT DELETE", "api/v1/admin/domains/d-1/receiving", admin),
            r("GET POST", "api/v1/admin/domains/d-1/receiving/cloudflare", admin),
            r("GET PUT DELETE", "api/v1/admin/domains/d-1/sending", admin),
            r("GET PUT", "api/v1/admin/domains/d-1/tracking", admin),
            r("GET POST", "api/v1/admin/routing-rules", admin),
            r("PATCH DELETE", "api/v1/admin/routing-rules/r-1", admin),
            r("GET", "api/v1/admin/system/activity", admin),
            r("GET", "api/v1/admin/system/ai-usage", admin),
            r("GET", "api/v1/admin/system/audit-logs", admin),
            r("GET POST", "api/v1/admin/system/backups", admin),
            r("DELETE", "api/v1/admin/system/backups/b-1", admin),
            r("GET", "api/v1/admin/system/branding", admin),
            r("GET PUT", "api/v1/admin/system/general", admin),
            r("GET", "api/v1/admin/system/providers", admin),
            r("PUT", "api/v1/admin/system/providers/cloudflare", admin),
            r("GET PUT", "api/v1/admin/system/usage", admin),
            r("GET POST", "api/v1/admin/system/webhooks", admin),
            r("GET PATCH DELETE", "api/v1/admin/system/webhooks/w-1", admin),
            r("POST", "api/v1/admin/system/webhooks/w-1/test", admin),
            r("GET", "api/v1/admin/system/webhooks/w-1/deliveries", admin),
            r("POST", "api/v1/admin/system/webhooks/w-1/deliveries/x-1/retry", admin),
        ].flatMap { $0 }
    }()

    /// A route that reads a JSON body, called with full authorization. `{id}` placeholders name keys of `.contract.env`,
    /// so the route reaches its body instead of stopping at an unknown id.
    struct BodyRoute: Sendable, CustomTestStringConvertible {
        var method: String
        var path: String
        var caller: Caller
        var testDescription: String { "\(method) \(path)" }
    }

    enum Caller: Sendable {
        case user, drive, admin
    }

    /// Not here, because their body is optional by design and an unreadable one counts as empty, like on the web:
    /// `POST /api/v1/messages/{id}/unsubscribe` (`{ action?, previewOnly? }`). Routes without a body (DELETE, `restore`,
    /// `cancel-schedule`, `send-now`, the Drive upload part) have nothing to validate.
    static let bodyRoutes: [BodyRoute] = {
        func b(_ methods: String, _ path: String, _ caller: Caller = .user) -> [BodyRoute] {
            methods.split(separator: " ").map { BodyRoute(method: String($0), path: path, caller: caller) }
        }
        return [
            b("POST", "api/v1/me/admin-session", .admin),
            b("POST", "api/v1/send"),
            b("POST", "api/v1/messages/{TM_SNOOZED_MESSAGE_ID}/snooze"),
            b("POST", "api/v1/messages/{TM_SCHEDULED_MESSAGE_ID}/reschedule"),
            b("POST", "api/v1/messages/{TM_SNOOZED_MESSAGE_ID}/follow-up"),
            b("POST", "api/v1/messages/{TM_SNOOZED_MESSAGE_ID}/notes"),
            b("POST", "api/v1/follow-ups"),
            b("POST", "api/v1/templates"),
            b("PATCH", "api/v1/settings/compose"),
            b("PATCH", "api/v1/settings/forwarding"),
            b("PATCH", "api/v1/settings/mailboxes/{TM_USER_MAILBOX_ID}"),
            b("PUT", "api/v1/settings/mailboxes/colors"),
            b("PUT", "api/v1/settings/mailboxes/order"),
            b("PATCH", "api/v1/settings/profile"),
            b("PATCH", "api/v1/settings/recipient-addresses"),
            b("PATCH POST", "api/v1/settings/remote-content"),
            b("POST", "api/v1/settings/routing-rules"),
            b("PATCH", "api/v1/settings/shortcuts"),
            b("PATCH", "api/v1/settings/spam"),
            b("PATCH", "api/v1/settings/time-zone"),
            b("PATCH", "api/v1/settings/trash-retention"),
            b("POST PATCH", "api/v1/contacts"),
            b("POST", "api/v1/contacts/block"),
            b("POST", "api/v1/drive/items", .drive),
            b("PATCH", "api/v1/drive/items/{TM_DRIVE_PUBLIC_ITEM_ID}", .drive),
            b("POST", "api/v1/drive/items/{TM_DRIVE_PUBLIC_ITEM_ID}/link", .drive),
            b("POST", "api/v1/drive/items/{TM_DRIVE_PUBLIC_ITEM_ID}/shares", .drive),
            b("POST", "api/v1/drive/items/bulk", .drive),
            b("POST", "api/v1/drive/attachments", .drive),
            b("POST", "api/v1/drive/upload", .drive),
            b("POST", "api/v1/admin/accounts", .admin),
            b("PATCH", "api/v1/admin/accounts/{TM_USER_ID}", .admin),
            b("POST", "api/v1/admin/mailboxes", .admin),
            b("PATCH", "api/v1/admin/mailboxes/{TM_USER_MAILBOX_ID}", .admin),
            b("POST", "api/v1/admin/mailboxes/{TM_USER_MAILBOX_ID}/access", .admin),
            b("POST", "api/v1/admin/mailboxes/{TM_USER_MAILBOX_ID}/aliases", .admin),
            b("POST", "api/v1/admin/mailboxes/{TM_USER_MAILBOX_ID}/ownership", .admin),
            b("POST", "api/v1/admin/domains", .admin),
            b("POST", "api/v1/admin/domains/check", .admin),
            b("PATCH", "api/v1/admin/domains/{TM_DOMAIN_MAIN_ID}", .admin),
            b("PUT", "api/v1/admin/domains/{TM_DOMAIN_MAIN_ID}/fallback", .admin),
            b("POST", "api/v1/admin/domains/{TM_DOMAIN_MAIN_ID}/health", .admin),
            b("PUT", "api/v1/admin/domains/{TM_DOMAIN_MAIN_ID}/receiving", .admin),
            b("PUT", "api/v1/admin/domains/{TM_DOMAIN_MAIN_ID}/sending", .admin),
            b("PUT", "api/v1/admin/domains/{TM_DOMAIN_MAIN_ID}/tracking", .admin),
            b("POST", "api/v1/admin/routing-rules", .admin),
            b("PATCH", "api/v1/admin/routing-rules/{TM_ROUTING_CATCHALL_RULE_ID}", .admin),
            b("PUT", "api/v1/admin/system/general", .admin),
            b("PUT", "api/v1/admin/system/usage", .admin),
            b("POST", "api/v1/admin/system/webhooks", .admin),
        ].flatMap { $0 }
    }()

    @Test(arguments: bodyRoutes)
    func aMalformedBodyIsRejected(_ route: BodyRoute) async throws {
        let environment = try ContractEnvironment.required()
        var path = route.path
        while let open = path.firstIndex(of: "{"), let close = path[open...].firstIndex(of: "}") {
            let key = String(path[path.index(after: open)..<close])
            path.replaceSubrange(open...close, with: try environment.value(key))
        }
        let answer: RawAnswer
        switch route.caller {
        case .user:
            answer = try await raw(route.method, path, key: try await ContractSession.shared.key(.user), body: "{")
        case .drive:
            answer = try await raw(route.method, path, key: try await ContractSession.shared.key(.drive), body: "{")
        case .admin:
            answer = try await raw(
                route.method, path, key: try await ContractSession.shared.key(.admin, scopes: []), body: "{",
                adminToken: try await ContractSession.shared.adminToken(.admin))
        }
        #expect(answer.status == 400, "\(route.testDescription) answered \(answer.status): \(answer.error ?? "")")
    }

    @Test(arguments: routes)
    func anUnknownKeyIsUnauthorized(_ route: Route) async throws {
        let answer = try await raw(route.method, route.path, key: unknownKey, body: route.method == "GET" || route.method == "DELETE" ? nil : "{}")
        #expect(answer.status == 401, "\(route.testDescription) answered \(answer.status)")
    }

    @Test(arguments: routes.filter { if case .anyKey = $0.gate { false } else { true } })
    func aKeyWithoutTheScopeIsForbidden(_ route: Route) async throws {
        let key: String
        switch route.gate {
        case .scope:
            // Every native scope but the route's own one: the refusal is about that scope, not about the key.
            let others = ContractSession.appScopes.filter { if case .scope(let scope) = route.gate { $0 != scope } else { true } }
            key = try await ContractSession.shared.key(.user, scopes: others)
        case .admin:
            // An admin's device key without an admin token: role and key are right, the token is missing.
            key = try await ContractSession.shared.key(.admin, scopes: [])
        case .anyKey:
            return
        }
        let answer = try await raw(route.method, route.path, key: key, body: route.method == "GET" || route.method == "DELETE" ? nil : "{}")
        #expect(answer.status == route.missingScopeStatus, "\(route.testDescription) answered \(answer.status): \(answer.error ?? "")")
    }
}
