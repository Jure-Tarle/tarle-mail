import Foundation

// MARK: General settings

public struct GeneralSettings: Hashable, Codable, Sendable {
    public var outboundAttachmentMaxMb: Int
    /// Per-user Drive limit in GB; nil is unlimited.
    public var driveStorageLimitGb: Double?
    /// Default storage per mailbox in GB; nil is unlimited.
    public var defaultMailboxStorageLimitGb: Double?
    /// Default messages per UTC day per mailbox; nil is unlimited.
    public var defaultMailboxDailySendLimit: Int?
}

/// Body of `PUT /api/v1/admin/system/general`: any subset; `.clear` removes a limit. An empty update is a 400.
public struct GeneralSettingsUpdate: Hashable, Encodable, Sendable {
    /// 1 to 25.
    public var outboundAttachmentMaxMb: Int?
    public var driveStorageLimitGb: FieldUpdate<Double>
    public var defaultMailboxStorageLimitGb: FieldUpdate<Double>
    public var defaultMailboxDailySendLimit: FieldUpdate<Int>

    public init(
        outboundAttachmentMaxMb: Int? = nil, driveStorageLimitGb: FieldUpdate<Double> = .unchanged,
        defaultMailboxStorageLimitGb: FieldUpdate<Double> = .unchanged,
        defaultMailboxDailySendLimit: FieldUpdate<Int> = .unchanged
    ) {
        self.outboundAttachmentMaxMb = outboundAttachmentMaxMb
        self.driveStorageLimitGb = driveStorageLimitGb
        self.defaultMailboxStorageLimitGb = defaultMailboxStorageLimitGb
        self.defaultMailboxDailySendLimit = defaultMailboxDailySendLimit
    }

    private enum Keys: String, CodingKey {
        case outboundAttachmentMaxMb, driveStorageLimitGb, defaultMailboxStorageLimitGb, defaultMailboxDailySendLimit
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encodeIfPresent(outboundAttachmentMaxMb, forKey: .outboundAttachmentMaxMb)
        try Self.encode(driveStorageLimitGb, forKey: .driveStorageLimitGb, in: &container)
        try Self.encode(defaultMailboxStorageLimitGb, forKey: .defaultMailboxStorageLimitGb, in: &container)
        try Self.encode(defaultMailboxDailySendLimit, forKey: .defaultMailboxDailySendLimit, in: &container)
    }

    private static func encode<Value: Encodable>(
        _ field: FieldUpdate<Value>, forKey key: Keys, in container: inout KeyedEncodingContainer<Keys>
    ) throws {
        switch field {
        case .unchanged: break
        case .set(let value): try container.encode(value, forKey: key)
        case .clear: try container.encodeNil(forKey: key)
        }
    }
}

// MARK: Providers

/// A sending provider's state. The summary is masked; there are never secrets.
public struct ProviderStatus: Hashable, Decodable, Sendable, Identifiable {
    public var provider: DomainSendingProvider
    public var configured: Bool
    /// Masked identifiers such as an SES region and key hint, or `user@host:587`.
    public var summary: String?
    public var limit: ProviderLimit
    public var usage: Usage

    public var id: DomainSendingProvider { provider }

    public struct Usage: Hashable, Decodable, Sendable {
        public var today: Int
        public var month: Int
    }
}

/// Sending caps of a provider; nil is no cap. Both keys are always sent (`null` removes a cap).
public struct ProviderLimit: Hashable, Codable, Sendable {
    public var daily: Int?
    public var monthly: Int?

    public init(daily: Int?, monthly: Int?) {
        self.daily = daily
        self.monthly = monthly
    }

    private enum Keys: String, CodingKey { case daily, monthly }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(daily, forKey: .daily)
        try container.encode(monthly, forKey: .monthly)
    }
}

// MARK: Usage

/// What `GET /api/v1/admin/system/usage` returns: the last 30 days, the billing period, meters and forecasts.
public struct UsageOverview: Hashable, Decodable, Sendable {
    public struct Billing: Hashable, Decodable, Sendable {
        public var day: Int
        public var start: Date
        public var end: Date
        public var days: Int
        /// Fractional days since `start`, between 1 and `days`.
        public var elapsedDays: Double
    }

    public struct DailyFlow: Hashable, Decodable, Sendable {
        /// `YYYY-MM-DD` in ``UsageOverview/timeZone``.
        public var date: String
        public var received: Int
        public var spam: Int
        public var sent: Int
        public var failed: Int
    }

    public struct Totals: Hashable, Decodable, Sendable {
        public var received: Int
        public var spam: Int
        public var sent: Int
        public var failed: Int
    }

    public struct CostPoint: Hashable, Decodable, Sendable {
        /// Days since the period start; the point for today is fractional (17.62).
        public var day: Double
        public var cost: Double
    }

    public struct Forecast: Hashable, Decodable, Sendable {
        public struct Line: Hashable, Decodable, Sendable {
            public var id: String
            public var cost: Double
        }

        public var base: Double
        public var overage: Double
        public var total: Double
        public var lines: [Line]
        public var curve: [CostPoint]
    }

    public enum MeterLevel: String, Hashable, Decodable, Sendable {
        case ok, warn, over
    }

    /// One bar. Unavailable meters carry a `reason` and no figures.
    public struct Meter: Hashable, Decodable, Sendable, Identifiable {
        public struct Figures: Hashable, Decodable, Sendable {
            public struct Provider: Hashable, Decodable, Sendable {
                public var label: String
                public var today: Int
                public var perDay: Int?
            }

            /// So far this period (storage: its size now). Bytes for storage, a count otherwise.
            public var used: Double
            /// Expected at the end of the period.
            public var projected: Double
            /// The allowance the figures are measured against; nil when none is known.
            public var included: Double?
            public var level: MeterLevel?
            /// Overage cost expected for the period, in dollars.
            public var cost: Double
            public var provider: Provider?
        }

        /// A metric (`d1Read`, `r2Storage`, ...) or `provider:<name>`.
        public var id: String
        /// `d1`, `r2`, `sending` or `worker`.
        public var group: String
        /// `storage` or `flow`.
        public var kind: String
        /// `bytes` or `count`.
        public var unit: String
        public var available: Bool
        public var reason: String?
        public var figures: Figures?

        private enum Keys: String, CodingKey { case id, group, kind, unit, available, reason }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            id = try container.decode(String.self, forKey: .id)
            group = try container.decode(String.self, forKey: .group)
            kind = try container.decode(String.self, forKey: .kind)
            unit = try container.decode(String.self, forKey: .unit)
            available = try container.decode(Bool.self, forKey: .available)
            reason = try container.decodeIfPresent(String.self, forKey: .reason)
            figures = available ? try Figures(from: decoder) : nil
        }
    }

    public struct Service: Hashable, Decodable, Sendable, Identifiable {
        public enum Status: Hashable, Sendable {
            case within
            /// The allowance was used up on this day of the period.
            case exceeded(day: Int)
            /// The allowance is expected to run out on this day.
            case expected(day: Int)
        }

        public struct Item: Hashable, Decodable, Sendable {
            public var id: String
            public var ratio: Double
            public var cost: Double
        }

        public var id: String
        public var available: Bool
        public var cost: Double
        public var soFar: Double
        public var curve: [CostPoint]
        public var status: Status
        public var items: [Item]

        private enum Keys: String, CodingKey { case id, available, cost, soFar, curve, status, items }
        private enum StatusKeys: String, CodingKey { case kind, day }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            id = try container.decode(String.self, forKey: .id)
            available = try container.decode(Bool.self, forKey: .available)
            cost = try container.decode(Double.self, forKey: .cost)
            soFar = try container.decode(Double.self, forKey: .soFar)
            curve = try container.decode([CostPoint].self, forKey: .curve)
            items = try container.decode([Item].self, forKey: .items)
            let status = try container.nestedContainer(keyedBy: StatusKeys.self, forKey: .status)
            switch try status.decode(String.self, forKey: .kind) {
            case "exceeded": self.status = .exceeded(day: try status.decode(Int.self, forKey: .day))
            case "expected": self.status = .expected(day: try status.decode(Int.self, forKey: .day))
            default: self.status = .within
            }
        }
    }

    public struct UserUsage: Hashable, Decodable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var email: String
        public var role: String
        public var mailboxes: Int
        public var sharedMailboxes: Int
        public var received: Int
        public var sent: Int
        public var spam: Int
        public var failed: Int
        public var storageBytes: Double
        /// Fraction of all sent mail, 0 to 1.
        public var sendShare: Double
        /// Dollars of sending and storage overage attributed to the user.
        public var cost: Double
    }

    public struct FlowEvent: Hashable, Decodable, Sendable, Identifiable {
        public var id: String
        public var createdAt: Date
        /// `inbound` or `outbound`.
        public var direction: String
        /// `delivered`, `spam`, `sent`, `queued`, `failed`, `rejected` or `bounced`.
        public var status: String
        public var from: String
        public var to: String
        public var detail: String?
    }

    public var timeZone: String
    public var billing: Billing
    public var daily: [DailyFlow]
    public var totals: Totals
    public var meters: [Meter]
    public var forecast: Forecast
    public var services: [Service]
    public var users: [UserUsage]
    public var flow: [FlowEvent]
}

/// One page of the AI usage log with its totals and the last 30 days.
public struct AIUsagePage: Hashable, Decodable, Sendable {
    public struct Totals: Hashable, Decodable, Sendable {
        public var requests: Int
        public var inputTokens: Int
        public var outputTokens: Int
        public var totalTokens: Int
        public var costUsdMicros: Int
        public var pricedRequests: Int
    }

    public struct Day: Hashable, Decodable, Sendable {
        public var date: String
        public var requests: Int
        public var inputTokens: Int
        public var outputTokens: Int
    }

    public struct Row: Hashable, Decodable, Sendable, Identifiable {
        public var id: String
        public var createdAt: Date
        public var provider: String
        public var model: String
        public var source: String
        public var inputTokens: Int?
        public var outputTokens: Int?
        public var costUsdMicros: Int?
    }

    public var totals: Totals
    public var daily: [Day]
    public var timeZone: String
    public var rows: [Row]
    public var page: Int
    public var pageSize: Int
    public var totalPages: Int
}

// MARK: Audit and activity

/// A sign-in or sign-out entry.
public struct AuditLogEntry: Hashable, Decodable, Sendable, Identifiable {
    public var id: String
    /// `auth.login` or `auth.logout`.
    public var action: String
    /// JSON text as stored.
    public var metadata: String?
    public var createdAt: Date
    public var actorEmail: String?
    public var targetEmail: String?
    public var mailboxLocalPart: String?
    public var mailboxHostname: String?
}

/// A sign-in or sign-out entry without target and mailbox.
public struct ActivityEntry: Hashable, Decodable, Sendable, Identifiable {
    public var id: String
    public var action: String
    public var metadata: String?
    public var createdAt: Date
    public var actorEmail: String?
}

// MARK: Webhooks

public enum WebhookEvent: String, Hashable, Codable, Sendable, CaseIterable {
    case messageInbound = "message.inbound"
    case messageOutbound = "message.outbound"
    case messageFailed = "message.failed"
}

public enum WebhookDeliveryStatus: String, Hashable, Codable, Sendable {
    case pending, delivered, failed, retrying, exhausted
}

public struct Webhook: Hashable, Decodable, Sendable, Identifiable {
    /// Delivery health, only in the list.
    public struct Stats: Hashable, Decodable, Sendable {
        public var total: Int
        public var delivered: Int
        public var failing: Int
        public var pending: Int
        public var lastAttemptAt: Date?

        private enum Keys: String, CodingKey { case total, delivered, failing, pending, lastAttemptAt }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            total = try container.decode(Int.self, forKey: .total)
            delivered = try container.decode(Int.self, forKey: .delivered)
            failing = try container.decode(Int.self, forKey: .failing)
            pending = try container.decode(Int.self, forKey: .pending)
            // Epoch milliseconds, unlike the ISO 8601 text everywhere else.
            lastAttemptAt = try container.decodeIfPresent(Double.self, forKey: .lastAttemptAt)
                .map { Date(timeIntervalSince1970: $0 / 1000) }
        }
    }

    public var id: String
    public var url: String
    public var description: String?
    public var events: [WebhookEvent]
    public var enabled: Bool
    public var maxAttempts: Int
    public var createdAt: Date
    public var stats: Stats?
}

/// Body of `POST /api/v1/admin/system/webhooks`.
public struct WebhookCreate: Hashable, Encodable, Sendable {
    /// A public https URL.
    public var url: String
    /// 1 to 3 events.
    public var events: [WebhookEvent]
    public var description: String?
    /// 1 to 10; the server defaults to 5.
    public var maxAttempts: Int?

    public init(url: String, events: [WebhookEvent], description: String? = nil, maxAttempts: Int? = nil) {
        self.url = url
        self.events = events
        self.description = description
        self.maxAttempts = maxAttempts
    }
}

/// The new webhook; `secret` is shown this once.
public struct CreatedWebhook: Hashable, Decodable, Sendable, Identifiable {
    public var id: String
    public var url: String
    public var secret: String
    public var events: [WebhookEvent]
}

/// Body of `PATCH /api/v1/admin/system/webhooks/{id}`; an update that changes nothing is a 400.
public struct WebhookUpdate: Hashable, Encodable, Sendable {
    public var url: String?
    public var description: FieldUpdate<String>
    public var events: [WebhookEvent]?
    public var enabled: Bool?
    public var maxAttempts: Int?
    /// Issues a new signing secret, returned once.
    public var rotateSecret: Bool

    public init(
        url: String? = nil, description: FieldUpdate<String> = .unchanged, events: [WebhookEvent]? = nil,
        enabled: Bool? = nil, maxAttempts: Int? = nil, rotateSecret: Bool = false
    ) {
        self.url = url
        self.description = description
        self.events = events
        self.enabled = enabled
        self.maxAttempts = maxAttempts
        self.rotateSecret = rotateSecret
    }

    private enum Keys: String, CodingKey { case url, description, events, enabled, maxAttempts, rotateSecret }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encodeIfPresent(url, forKey: .url)
        switch description {
        case .unchanged: break
        case .set(let value): try container.encode(value, forKey: .description)
        case .clear: try container.encodeNil(forKey: .description)
        }
        try container.encodeIfPresent(events, forKey: .events)
        try container.encodeIfPresent(enabled, forKey: .enabled)
        try container.encodeIfPresent(maxAttempts, forKey: .maxAttempts)
        if rotateSecret { try container.encode(true, forKey: .rotateSecret) }
    }
}

public struct WebhookDelivery: Hashable, Decodable, Sendable, Identifiable {
    public var id: String
    public var eventType: String
    public var status: WebhookDeliveryStatus
    public var attempts: Int
    public var maxAttempts: Int
    public var responseStatus: Int?
    public var error: String?
    public var durationMs: Int?
    public var lastAttemptAt: Date?
    public var nextRetryAt: Date?
    public var createdAt: Date
    /// The first 2000 characters of the payload.
    public var payload: String
}

public struct WebhookTestResult: Hashable, Decodable, Sendable {
    public var deliveryId: String
    public var status: WebhookDeliveryStatus
}

// MARK: Backups

public struct BackupOverview: Hashable, Decodable, Sendable {
    public struct Settings: Hashable, Decodable, Sendable {
        public var enabled: Bool
        /// `daily`, `weekly` or `monthly`.
        public var scheduleType: String
        public var scheduleValue: Int?
        public var retentionEnabled: Bool
        public var retentionDays: Int
        public var excludedTableGroups: [String]
        public var updatedAt: Date
    }

    public struct Configuration: Hashable, Decodable, Sendable {
        public var configured: Bool
        public var missing: [String]
    }

    /// Nil until the settings were saved once on the web.
    public var settings: Settings?
    /// The latest 100, newest first.
    public var backups: [Backup]
    public var configuration: Configuration
}

public struct Backup: Hashable, Decodable, Sendable, Identifiable {
    public enum Status: String, Hashable, Decodable, Sendable {
        case queued, running, completed, failed
    }

    public enum Trigger: String, Hashable, Decodable, Sendable {
        case manual, scheduled
    }

    public var id: String
    public var status: Status
    public var trigger: Trigger
    public var filename: String?
    public var size: Int?
    public var error: String?
    public var createdByUserId: String?
    public var createdAt: Date
    public var startedAt: Date?
    public var completedAt: Date?
}

// MARK: Branding

public struct Branding: Hashable, Decodable, Sendable {
    public var appName: String
    public var hasCustomIcon: Bool
    public var canCustomizeBranding: Bool
}
