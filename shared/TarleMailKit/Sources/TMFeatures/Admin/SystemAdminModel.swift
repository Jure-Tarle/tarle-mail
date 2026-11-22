import Foundation
import Observation
import TMServerAPI

/// The system area, for the primary administrator only: general limits, providers, usage and AI usage, audit log and
/// activity, webhooks and backups (plans/01 M9.4, plans/02 I9). Provider credentials, branding changes and backup
/// restore and download are web only (``WebOnlyAction``).
@MainActor
@Observable
public final class SystemAdminModel {
    /// A growing, newest-first log read in pages of ``SystemAdminModel/logPageSize``.
    public struct Log<Entry: Sendable & Equatable>: Equatable, Sendable {
        public var entries: [Entry] = []
        public var state: AdminLoadState = .idle
        /// The last page was full, so there may be more.
        public var hasMore = false
        public var isLoadingMore = false
    }

    /// A signing secret the server shows exactly once. It lives here until ``SystemAdminModel/dismissSecret()``.
    public struct RevealedSecret: Equatable, Sendable {
        public var webhookID: String
        public var url: String?
        public var secret: String
    }

    public static let logPageSize = 100
    public static let maxAttachmentMb = 1...25
    public static let billingDays = 1...28
    public static let webhookEventCounts = 1...3
    public static let webhookAttempts = 1...10

    public let context: AdminContext

    /// Only the primary admin has the system area; others get `forbidden` without a request.
    public var isAvailable: Bool { context.isPrimaryAdmin && (context.adminSession?.allows(.system) ?? false) }

    public private(set) var general: GeneralSettings?
    public private(set) var generalState: AdminLoadState = .idle
    public private(set) var providers: [ProviderStatus] = []
    public private(set) var providersState: AdminLoadState = .idle
    public private(set) var usage: UsageOverview?
    public private(set) var usageState: AdminLoadState = .idle
    public private(set) var aiUsage: AIUsagePage?
    public private(set) var aiUsageState: AdminLoadState = .idle
    public private(set) var audit = Log<AuditLogEntry>()
    public private(set) var activity = Log<ActivityEntry>()
    public private(set) var webhooks: [Webhook] = []
    public private(set) var webhooksState: AdminLoadState = .idle
    public private(set) var deliveries: [WebhookDelivery] = []
    public private(set) var deliveriesState: AdminLoadState = .idle
    public private(set) var lastTest: WebhookTestResult?
    public private(set) var revealedSecret: RevealedSecret?
    public private(set) var backups: BackupOverview?
    public private(set) var backupsState: AdminLoadState = .idle

    public private(set) var isWorking = false
    public private(set) var problem: AdminFailure?

    public init(context: AdminContext) {
        self.context = context
    }

    private var api: AdminSystemAPI { context.api.adminSystem }

    // MARK: General

    public func loadGeneral() async {
        generalState = await fetch({ try await api.general() }) { general = $0 }
    }

    /// Saves limits; `.clear` removes a limit. The attachment size is 1 to 25 MB.
    @discardableResult
    public func updateGeneral(_ update: GeneralSettingsUpdate) async -> Bool {
        if let megabytes = update.outboundAttachmentMaxMb, !Self.maxAttachmentMb.contains(megabytes) {
            problem = .invalid("The attachment size is 1 to 25 MB.")
            return false
        }
        for field in [update.driveStorageLimitGb, update.defaultMailboxStorageLimitGb] {
            if case .set(let gb) = field, gb < 0 || !gb.isFinite {
                problem = .invalid("A storage limit must be 0 or more.")
                return false
            }
        }
        if case .set(let count) = update.defaultMailboxDailySendLimit, count < 0 {
            problem = .invalid("The send limit must be 0 or more.")
            return false
        }
        guard let saved = await perform({ try await api.updateGeneral(update) }) else { return false }
        general = saved
        return true
    }

    // MARK: Providers and usage

    public func loadProviders() async {
        providersState = await fetch({ try await api.providers() }) { providers = $0 }
    }

    /// Sets a provider's daily and monthly sending caps (nil is no cap). Credentials are web only.
    @discardableResult
    public func setProviderLimit(_ provider: DomainSendingProvider, daily: Int?, monthly: Int?) async -> Bool {
        guard (daily ?? 0) >= 0, (monthly ?? 0) >= 0 else {
            problem = .invalid("A cap must be 0 or more.")
            return false
        }
        guard await perform({ try await api.setProviderLimit(provider: provider, ProviderLimit(daily: daily, monthly: monthly)) })
            != nil
        else { return false }
        await loadProviders()
        return true
    }

    public func loadUsage() async {
        usageState = await fetch({ try await api.usage(timeZone: context.session.profile?.timeZone) }) { usage = $0 }
    }

    /// The day of the month (1 to 28) the Cloudflare subscription renews.
    @discardableResult
    public func setBillingDay(_ day: Int) async -> Bool {
        guard Self.billingDays.contains(day) else {
            problem = .invalid("The billing day is 1 to 28.")
            return false
        }
        guard await perform({ try await api.setBillingDay(day) }) != nil else { return false }
        await loadUsage()
        return true
    }

    /// One page of AI usage, 20 rows each, starting at 1.
    public func loadAIUsage(page: Int = 1) async {
        guard page >= 1 else { return }
        aiUsageState = await fetch({ try await api.aiUsage(page: page, timeZone: context.session.profile?.timeZone) }) {
            aiUsage = $0
        }
    }

    public var hasNextAIUsagePage: Bool { aiUsage.map { $0.page < $0.totalPages } ?? false }
    public var hasPreviousAIUsagePage: Bool { aiUsage.map { $0.page > 1 } ?? false }

    public func nextAIUsagePage() async {
        guard let aiUsage, hasNextAIUsagePage else { return }
        await loadAIUsage(page: aiUsage.page + 1)
    }

    public func previousAIUsagePage() async {
        guard let aiUsage, hasPreviousAIUsagePage else { return }
        await loadAIUsage(page: aiUsage.page - 1)
    }

    // MARK: Audit and activity

    /// Starts the audit log over with its newest 100 entries.
    public func loadAudit() async {
        audit = Log()
        await loadMoreAudit()
    }

    /// Appends the next page, 100 entries after those already shown.
    public func loadMoreAudit() async {
        guard !audit.isLoadingMore, audit.entries.isEmpty || audit.hasMore else { return }
        let offset = audit.entries.count
        audit.isLoadingMore = true
        audit.state = offset == 0 ? .loading : audit.state
        switch await attempt({ try await api.auditLogs(limit: Self.logPageSize, offset: offset) }) {
        case .success(let page):
            audit.entries += page
            audit.hasMore = page.count >= Self.logPageSize
            audit.state = .loaded
        case .failure(let failure):
            audit.state = offset == 0 ? .failed(failure) : .loaded
            if offset > 0 { problem = failure }
        }
        audit.isLoadingMore = false
    }

    public func loadActivity() async {
        activity = Log()
        await loadMoreActivity()
    }

    public func loadMoreActivity() async {
        guard !activity.isLoadingMore, activity.entries.isEmpty || activity.hasMore else { return }
        let offset = activity.entries.count
        activity.isLoadingMore = true
        activity.state = offset == 0 ? .loading : activity.state
        switch await attempt({ try await api.activity(limit: Self.logPageSize, offset: offset) }) {
        case .success(let page):
            activity.entries += page
            activity.hasMore = page.count >= Self.logPageSize
            activity.state = .loaded
        case .failure(let failure):
            activity.state = offset == 0 ? .failed(failure) : .loaded
            if offset > 0 { problem = failure }
        }
        activity.isLoadingMore = false
    }

    // MARK: Webhooks

    public func loadWebhooks() async {
        webhooksState = await fetch({ try await api.webhooks() }) { webhooks = $0 }
    }

    /// Creates a webhook. Its signing secret comes back once: it lands in ``revealedSecret`` and nowhere else.
    @discardableResult
    public func createWebhook(
        url: String, events: [WebhookEvent], description: String? = nil, maxAttempts: Int? = nil
    ) async -> Bool {
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let invalid = Self.invalidWebhook(url: url, events: events, maxAttempts: maxAttempts) {
            problem = .invalid(invalid)
            return false
        }
        let create = WebhookCreate(
            url: url, events: events, description: text?.isEmpty == false ? text : nil, maxAttempts: maxAttempts)
        guard let created = await perform({ try await api.createWebhook(create) }) else { return false }
        revealedSecret = RevealedSecret(webhookID: created.id, url: created.url, secret: created.secret)
        await loadWebhooks()
        return true
    }

    @discardableResult
    public func updateWebhook(_ webhook: Webhook, _ update: WebhookUpdate) async -> Bool {
        if let invalid = Self.invalidWebhook(url: update.url, events: update.events, maxAttempts: update.maxAttempts) {
            problem = .invalid(invalid)
            return false
        }
        guard let result = await perform({ try await api.updateWebhook(id: webhook.id, update) }) else { return false }
        if let secret = result {
            revealedSecret = RevealedSecret(webhookID: webhook.id, url: webhook.url, secret: secret)
        }
        await loadWebhooks()
        return true
    }

    /// Issues a new signing secret; the old one stops working. The new one is shown once in ``revealedSecret``.
    @discardableResult
    public func rotateSecret(of webhook: Webhook) async -> Bool {
        await updateWebhook(webhook, WebhookUpdate(rotateSecret: true))
    }

    /// The secret was shown and copied; it cannot be asked for again.
    public func dismissSecret() {
        revealedSecret = nil
    }

    @discardableResult
    public func deleteWebhook(_ webhook: Webhook) async -> Bool {
        guard await perform({ try await api.deleteWebhook(id: webhook.id) }) != nil else { return false }
        webhooks.removeAll { $0.id == webhook.id }
        return true
    }

    /// Sends a synthetic event to the webhook.
    @discardableResult
    public func test(_ webhook: Webhook) async -> WebhookTestResult? {
        lastTest = nil
        guard let result = await perform({ try await api.testWebhook(id: webhook.id) }) else { return nil }
        lastTest = result
        return result
    }

    public func loadDeliveries(of webhook: Webhook, status: WebhookDeliveryStatus? = nil) async {
        deliveriesState = await fetch({ try await api.webhookDeliveries(id: webhook.id, limit: 100, status: status) }) {
            deliveries = $0
        }
    }

    /// Delivers once more and answers the new status.
    @discardableResult
    public func retry(_ delivery: WebhookDelivery, of webhook: Webhook) async -> WebhookDeliveryStatus? {
        guard let status = await perform({ try await api.retryWebhookDelivery(webhookID: webhook.id, deliveryID: delivery.id) })
        else { return nil }
        if let index = deliveries.firstIndex(where: { $0.id == delivery.id }) { deliveries[index].status = status }
        return status
    }

    /// The first problem of the fields that are set; nil when there is none.
    private static func invalidWebhook(url: String?, events: [WebhookEvent]?, maxAttempts: Int?) -> String? {
        if let url {
            guard let components = URLComponents(string: url), components.scheme?.lowercased() == "https",
                components.host?.isEmpty == false
            else { return "The URL must be a public https address." }
        }
        if let events, !webhookEventCounts.contains(events.count) || Set(events).count != events.count {
            return "Pick 1 to 3 events."
        }
        if let maxAttempts, !webhookAttempts.contains(maxAttempts) { return "Attempts are 1 to 10." }
        return nil
    }

    // MARK: Backups

    public func loadBackups() async {
        backupsState = await fetch({ try await api.backups() }) { backups = $0 }
    }

    /// Runs a manual backup and answers its id.
    @discardableResult
    public func createBackup() async -> String? {
        guard let id = await perform({ try await api.createBackup() }) else { return nil }
        await loadBackups()
        return id
    }

    /// A queued or running backup is `conflict`. Restore and download are web only.
    @discardableResult
    public func deleteBackup(_ backup: Backup) async -> Bool {
        guard await perform({ try await api.deleteBackup(id: backup.id) }) != nil else { return false }
        backups?.backups.removeAll { $0.id == backup.id }
        return true
    }

    public func clearProblem() {
        problem = nil
    }

    // MARK: Helpers

    /// Runs a load of the system area; `store` receives the result. Without the primary admin nothing is sent.
    private func fetch<T>(_ call: () async throws -> T, store: (T) -> Void) async -> AdminLoadState {
        switch await attempt(call) {
        case .success(let value):
            store(value)
            return .loaded
        case .failure(let failure):
            return .failed(failure)
        }
    }

    private func attempt<T>(_ call: () async throws -> T) async -> Result<T, AdminFailure> {
        guard context.isPrimaryAdmin else { return .failure(.forbidden) }
        return await context.attempt(call)
    }

    private func perform<T>(_ call: () async throws -> T) async -> T? {
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        switch await attempt(call) {
        case .success(let value):
            return value
        case .failure(let failure):
            problem = failure
            return nil
        }
    }
}
