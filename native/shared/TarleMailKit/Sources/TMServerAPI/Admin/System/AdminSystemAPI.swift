import Foundation

/// B9 routes under `/api/v1/admin/system/**` (docs/native-api-b9.md). They need the admin token for `admin:system`,
/// which only the primary administrator can hold (see ``AdminUsersAPI`` for how a missing or expired token behaves).
/// Not available natively: backup restore and download, backup settings, provider credentials, branding changes.
public struct AdminSystemAPI: Sendable {
    let client: ServerAPIClient

    private static let path = ["api", "v1", "admin", "system"]

    // MARK: General

    public func general() async throws -> GeneralSettings {
        try await client.adminGet(Self.path + ["general"])
    }

    /// Saves any subset and answers the settings as stored. An update without a change is a 400.
    public func updateGeneral(_ update: GeneralSettingsUpdate) async throws -> GeneralSettings {
        try await client.adminSend(.put, Self.path + ["general"], body: update, idempotent: true)
    }

    // MARK: Providers

    public func providers() async throws -> [ProviderStatus] {
        let envelope: ProvidersEnvelope = try await client.adminGet(Self.path + ["providers"])
        return envelope.providers
    }

    /// Sets a provider's sending caps; credentials stay web only. An unknown provider is `APIError.notFound`.
    public func setProviderLimit(provider: DomainSendingProvider, _ limit: ProviderLimit) async throws -> ProviderStatus? {
        let envelope: ProviderStatusEnvelope = try await client.adminSend(
            .put, Self.path + ["providers", provider.rawValue], body: ProviderLimitBody(limit: limit), idempotent: true)
        return envelope.status
    }

    // MARK: Usage

    /// The last 30 days and the billing period. The server uses the account's own time zone; `timeZone` (an IANA name) is
    /// only the fallback for an account without one.
    public func usage(timeZone: String? = nil) async throws -> UsageOverview {
        try await client.adminGet(Self.path + ["usage"], query: timeZone.map { [URLQueryItem(name: "timeZone", value: $0)] } ?? [])
    }

    /// The day of the month (1 to 28) the Cloudflare subscription renews. Returns the saved day.
    @discardableResult
    public func setBillingDay(_ day: Int) async throws -> Int {
        let result: BillingDayBody = try await client.adminSend(
            .put, Self.path + ["usage"], body: BillingDayBody(billingDay: day), idempotent: true)
        return result.billingDay
    }

    /// 20 rows per page, starting at 1.
    public func aiUsage(page: Int = 1, timeZone: String? = nil) async throws -> AIUsagePage {
        var query = [URLQueryItem(name: "page", value: String(page))]
        if let timeZone { query.append(URLQueryItem(name: "timeZone", value: timeZone)) }
        return try await client.adminGet(Self.path + ["ai-usage"], query: query)
    }

    // MARK: Audit

    /// Sign-in and sign-out entries, newest first. The server's `limit` defaults to 100 and is capped at 200.
    public func auditLogs(limit: Int? = nil, offset: Int? = nil) async throws -> [AuditLogEntry] {
        let envelope: AuditLogsEnvelope = try await client.adminGet(Self.path + ["audit-logs"], query: Self.paging(limit, offset))
        return envelope.auditLogs
    }

    public func activity(limit: Int? = nil, offset: Int? = nil) async throws -> [ActivityEntry] {
        let envelope: ActivitiesEnvelope = try await client.adminGet(Self.path + ["activity"], query: Self.paging(limit, offset))
        return envelope.activities
    }

    // MARK: Webhooks

    public func webhooks() async throws -> [Webhook] {
        let envelope: WebhooksEnvelope = try await client.adminGet(Self.path + ["webhooks"])
        return envelope.webhooks
    }

    /// The signing secret comes back exactly once, in the answer. Not retried.
    public func createWebhook(_ webhook: WebhookCreate) async throws -> CreatedWebhook {
        try await client.adminSend(.post, Self.path + ["webhooks"], body: webhook)
    }

    public func webhook(id: String) async throws -> Webhook {
        let envelope: WebhookEnvelope = try await client.adminGet(Self.path + ["webhooks", id])
        return envelope.webhook
    }

    /// Returns the new signing secret when `rotateSecret` was set, otherwise nil. A rotation is not retried.
    @discardableResult
    public func updateWebhook(id: String, _ update: WebhookUpdate) async throws -> String? {
        let result: WebhookUpdateResult = try await client.adminSend(
            .patch, Self.path + ["webhooks", id], body: update, idempotent: !update.rotateSecret)
        return result.secret
    }

    /// Not retried: a repeat after success would be a 404.
    public func deleteWebhook(id: String) async throws {
        _ = try await client.adminRequest(.delete, Self.path + ["webhooks", id], idempotent: false)
    }

    /// Sends a synthetic event. Not retried.
    public func testWebhook(id: String) async throws -> WebhookTestResult {
        try client.decode(try await client.adminRequest(.post, Self.path + ["webhooks", id, "test"]))
    }

    /// At most 100 (the server's default is 25); `status` filters.
    public func webhookDeliveries(
        id: String, limit: Int? = nil, status: WebhookDeliveryStatus? = nil
    ) async throws -> [WebhookDelivery] {
        var query: [URLQueryItem] = []
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let status { query.append(URLQueryItem(name: "status", value: status.rawValue)) }
        let envelope: DeliveriesEnvelope = try await client.adminGet(Self.path + ["webhooks", id, "deliveries"], query: query)
        return envelope.deliveries
    }

    /// Delivers once more and answers the new status. Not retried.
    public func retryWebhookDelivery(webhookID: String, deliveryID: String) async throws -> WebhookDeliveryStatus {
        let response = try await client.adminRequest(
            .post, Self.path + ["webhooks", webhookID, "deliveries", deliveryID, "retry"])
        let result: StatusBody = try client.decode(response)
        return result.status
    }

    // MARK: Backups

    public func backups() async throws -> BackupOverview {
        try await client.adminGet(Self.path + ["backups"])
    }

    /// Runs a manual backup and answers its id (`400` with the server's text when it fails). Not retried.
    public func createBackup() async throws -> String {
        let result: BackupCreated = try client.decode(try await client.adminRequest(.post, Self.path + ["backups"]))
        return result.backupId
    }

    /// `APIError.conflict` while the backup is queued or running. Not retried: a repeat after success would be a 404.
    public func deleteBackup(id: String) async throws {
        _ = try await client.adminRequest(.delete, Self.path + ["backups", id], idempotent: false)
    }

    // MARK: Branding

    public func branding() async throws -> Branding {
        try await client.adminGet(Self.path + ["branding"])
    }

    private static func paging(_ limit: Int?, _ offset: Int?) -> [URLQueryItem] {
        var query: [URLQueryItem] = []
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let offset { query.append(URLQueryItem(name: "offset", value: String(offset))) }
        return query
    }
}

private struct ProvidersEnvelope: Decodable { let providers: [ProviderStatus] }
private struct ProviderStatusEnvelope: Decodable { let status: ProviderStatus? }
private struct ProviderLimitBody: Encodable { let limit: ProviderLimit }
private struct BillingDayBody: Codable { let billingDay: Int }
private struct AuditLogsEnvelope: Decodable { let auditLogs: [AuditLogEntry] }
private struct ActivitiesEnvelope: Decodable { let activities: [ActivityEntry] }
private struct WebhooksEnvelope: Decodable { let webhooks: [Webhook] }
private struct WebhookEnvelope: Decodable { let webhook: Webhook }
private struct WebhookUpdateResult: Decodable { let secret: String? }
private struct DeliveriesEnvelope: Decodable { let deliveries: [WebhookDelivery] }
private struct StatusBody: Decodable { let status: WebhookDeliveryStatus }
private struct BackupCreated: Decodable { let backupId: String }
