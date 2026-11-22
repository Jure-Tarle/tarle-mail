import Foundation

// MARK: Domains

public enum DomainSendingProvider: String, Hashable, Codable, Sendable, CaseIterable {
    case none, cloudflare, resend, ses, brevo, mailjet, smtp
}

public enum DomainReceivingProvider: String, Hashable, Codable, Sendable, CaseIterable {
    case none, cloudflare, resend, ses
}

/// A domain row as the admin routes return it.
public struct ManagedDomain: Hashable, Codable, Sendable, Identifiable {
    public enum Status: String, Hashable, Codable, Sendable {
        case pending, active, error
    }

    public var id: String
    public var userId: String
    public var hostname: String
    public var zoneId: String
    public var status: Status
    public var routingStatus: String?
    public var sendingSubdomainTag: String?
    public var sendingProvider: DomainSendingProvider
    public var receivingProvider: DomainReceivingProvider
    public var sendingRequested: Bool
    public var sendingEnabled: Bool
    public var routingEnabled: Bool
    /// The operator skipped DNS: set until they confirm the records exist.
    public var dnsSkipped: Bool
    public var createdAt: Date
}

public struct DomainList: Hashable, Decodable, Sendable {
    public var domains: [ManagedDomain]
    /// Per domain id; only with `includeDNS`.
    public var dns: [String: DomainDNSSummary]?
}

public enum DNSAuthStatus: String, Hashable, Codable, Sendable {
    case ok, missing, unknown
}

/// The compact per-domain status of the list.
public struct DomainDNSSummary: Hashable, Decodable, Sendable {
    public struct Routing: Hashable, Decodable, Sendable {
        public var configured: Bool
        public var missing: [String]
    }

    public struct Sending: Hashable, Decodable, Sendable {
        public var configured: Bool
        public var records: [String]
    }

    public var routing: Routing
    public var sending: Sending
    /// `mx`, `spf`, `dkim`, `dmarc`.
    public var auth: [String: DNSAuthStatus]?
}

/// A DNS record as Cloudflare lists it; every field is optional there.
public struct DNSRecord: Hashable, Codable, Sendable {
    public var id: String?
    public var type: String?
    public var name: String?
    public var content: String?
    public var priority: Int?
    public var ttl: Int?
    public var proxied: Bool?
    public var comment: String?
    public var tags: [String]?
}

/// One public-DNS check of the DNS audit.
public struct DNSAuthCheck: Hashable, Decodable, Sendable {
    public var record: String
    public var label: String
    public var name: String
    public var status: DNSAuthStatus
    public var found: [String]
}

/// The records a domain needs and their state. `audit` (an independent public-DNS check) is missing right after connecting.
public struct DomainDNS: Hashable, Decodable, Sendable {
    public struct Routing: Hashable, Decodable, Sendable {
        public var records: [DNSRecord]
        public var missing: [DNSRecord]
        public var status: String?
    }

    public struct SendingSubdomain: Hashable, Decodable, Sendable {
        public var name: String
        public var tag: String
    }

    public struct Audit: Hashable, Decodable, Sendable {
        public var mx: DNSAuthCheck
        public var spf: DNSAuthCheck
        public var dkim: DNSAuthCheck
        public var dmarc: DNSAuthCheck
    }

    public var routing: Routing
    public var sending: [DNSRecord]
    public var sendingEnabled: Bool
    public var dkimSelector: String?
    public var sendingSubdomain: SendingSubdomain?
    public var audit: Audit?
}

/// `GET /api/v1/admin/domains/{id}/dns`.
public struct DomainDNSView: Hashable, Decodable, Sendable {
    public var domain: ManagedDomain
    public var dns: DomainDNS
}

/// Body of `POST /api/v1/admin/domains`.
public struct DomainConnect: Hashable, Encodable, Sendable {
    public var hostname: String
    public var enableRouting: Bool?
    public var enableSending: Bool?
    /// Repeat the request with `true` after the admin confirmed `MXConflictError` (`MX_RECORDS_CONFLICT`).
    public var replaceMxRecords: Bool?
    public var skipDns: Bool?
    public var receivingProvider: DomainReceivingProvider?
    /// Connecting takes `none`, `cloudflare`, `resend` or `ses`.
    public var sendingProvider: DomainSendingProvider?

    public init(
        hostname: String, enableRouting: Bool? = nil, enableSending: Bool? = nil, replaceMxRecords: Bool? = nil,
        skipDns: Bool? = nil, receivingProvider: DomainReceivingProvider? = nil, sendingProvider: DomainSendingProvider? = nil
    ) {
        self.hostname = hostname
        self.enableRouting = enableRouting
        self.enableSending = enableSending
        self.replaceMxRecords = replaceMxRecords
        self.skipDns = skipDns
        self.receivingProvider = receivingProvider
        self.sendingProvider = sendingProvider
    }
}

/// What connecting a domain set up.
public struct ConnectedDomain: Hashable, Decodable, Sendable {
    public var domain: ManagedDomain
    public var dns: DomainDNS
}

/// The Cloudflare zone `POST /api/v1/admin/domains/check` found.
public struct DomainPreflight: Hashable, Decodable, Sendable {
    public struct Zone: Hashable, Decodable, Sendable {
        public var id: String
        public var name: String
    }

    public var hostname: String
    public var zone: Zone
}

// MARK: Health

public struct DomainHealth: Hashable, Decodable, Sendable {
    public enum Status: String, Hashable, Decodable, Sendable {
        case ok, missing, wrong, unknown, skipped
    }

    public struct Check: Hashable, Decodable, Sendable, Identifiable {
        /// `mx`, `spf`, `dkim`, `dmarc`, `routing`, `catchAll`.
        public var id: String
        public var label: String
        public var status: Status
        public var message: String
        public var found: [String]
        public var expected: [String]
    }

    /// One repair the admin may pick; `key` goes into ``AdminDomainsAPI/repairHealth(domainID:keys:)``.
    public struct PlanItem: Hashable, Decodable, Sendable {
        public var key: String
        public var checkId: String
        public var summary: String
    }

    public var hostname: String
    /// DNS is managed by hand, so there is nothing to compare against or repair.
    public var manual: Bool
    public var checkedAt: Date
    public var checks: [Check]
    public var plan: [PlanItem]
}

public struct DomainRepairResult: Hashable, Decodable, Sendable {
    public struct Item: Hashable, Decodable, Sendable {
        public var key: String
        public var summary: String
        public var ok: Bool
        public var error: String?
    }

    public var results: [Item]
    public var health: DomainHealth
}

// MARK: Fallback, tracking, BIMI

public struct DomainTracking: Hashable, Decodable, Sendable {
    /// The host serving read-receipt pixels; nil for none.
    public var hostname: String?
    /// False until the database migration for tracking hosts has run.
    public var available: Bool
}

/// The own BIMI logo of a domain and the DNS record that publishes it.
public struct DomainBIMI: Hashable, Decodable, Sendable {
    public enum RecordState: String, Hashable, Decodable, Sendable {
        case ok, missing, different, unchecked
    }

    public struct Record: Hashable, Decodable, Sendable {
        public var name: String
        /// What the TXT record should say; the admin adds it by hand when `managed` is false.
        public var expected: String
        /// What DNS has now; nil for none or when it could not be read.
        public var current: String?
        public var state: RecordState
    }

    public struct DMARC: Hashable, Decodable, Sendable {
        public var record: String?
        public var enforced: Bool
    }

    public var hasLogo: Bool
    public var logoUrl: URL
    /// Mail apps fetch logos over https only.
    public var https: Bool
    public var record: Record
    public var dmarc: DMARC
    /// Whether the server can write the record through the Cloudflare API.
    public var managed: Bool
    /// The logo was saved but the DNS record could not be written.
    public var dnsError: String?
}

// MARK: Providers

/// Which sending providers still have configuration for a domain. Nil means the server could not tell.
public struct DomainSendingPresence: Hashable, Decodable, Sendable {
    public var cloudflare: Bool
    public var resend: Bool?
    public var resendStatus: String?
    public var ses: Bool?
    public var sesVerified: Bool?
}

/// Which receiving providers have configuration for a domain. Nil means the server could not tell.
public struct DomainReceivingPresence: Hashable, Decodable, Sendable {
    public var cloudflare: Bool
    public var resend: Bool?
    public var ses: Bool?
}

/// `PUT /api/v1/admin/domains/{id}/sending`: the domain after the choice, and a warning when enabling the provider
/// failed after the choice was saved.
public struct DomainSendingChange: Hashable, Decodable, Sendable {
    public var domain: ManagedDomain
    public var warning: String?
}

/// A provider whose configuration can be removed (never the one in use).
public enum DomainProviderTarget: String, Hashable, Codable, Sendable {
    case cloudflare, resend, ses
}

/// The setup checklist of the Resend or SES receiving provider.
public struct DomainReceivingSetup: Hashable, Decodable, Sendable {
    public struct Step: Hashable, Decodable, Sendable {
        public var key: String
        public var label: String
        public var ok: Bool
        public var detail: String?
    }

    public struct View: Hashable, Decodable, Sendable {
        public var steps: [Step]
        public var ready: Bool
        /// SES only.
        public var region: String?
        /// The MX the domain must point at.
        public var mx: String?
        public var dnsManaged: Bool
        /// Resend only: the key cannot manage domains or webhooks, so setup happens in the Resend dashboard.
        public var restrictedKey: Bool?
    }

    /// False when the instance has no AWS keys (SES); `view` is then nil.
    public var credentials: Bool
    public var view: View?
}

// MARK: Routing rules

/// A domain routing rule. A catch-all is an ordinary rule with `matchValue == "*"`.
public struct DomainRoutingRule: Hashable, Codable, Sendable, Identifiable {
    public enum Action: String, Hashable, Codable, Sendable {
        case store, forward, reject, spam, trash
    }

    public var id: String
    public var userId: String
    public var domainId: String
    public var name: String?
    public var enabled: Bool
    public var matchField: DomainRoutingRuleInput.MatchField
    public var matchOperator: DomainRoutingRuleInput.MatchOperator
    public var matchValue: String
    public var action: Action
    public var mailboxId: String?
    public var forwardTo: String?
    public var keepCopy: Bool
    public var rejectReason: String?
    public var priority: Int
    public var lastMatchedAt: Date?
    public var matchCount: Int
    public var createdAt: Date
}

/// Body of `POST` and `PATCH /api/v1/admin/routing-rules`. A `PATCH` repeats the full rule; the rule's own domain wins.
public struct DomainRoutingRuleInput: Hashable, Encodable, Sendable {
    public enum MatchField: String, Hashable, Codable, Sendable {
        case recipient, sender, title, content
    }

    public enum MatchOperator: String, Hashable, Codable, Sendable {
        case contains, exact
        case startsWith = "starts_with"
        case endsWith = "ends_with"
        case regex
    }

    public enum Action: String, Hashable, Encodable, Sendable {
        case store, forward, reject
    }

    public var domainId: String
    public var name: String?
    public var enabled: Bool?
    public var matchField: MatchField?
    public var matchOperator: MatchOperator?
    public var matchValue: String
    public var action: Action
    /// Required for `store`.
    public var mailboxId: String?
    public var forwardTo: String?
    public var keepCopy: Bool?
    public var rejectReason: String?
    /// 0 to 1000.
    public var priority: Int?

    public init(
        domainID: String, name: String? = nil, enabled: Bool? = nil, matchField: MatchField? = nil,
        matchOperator: MatchOperator? = nil, matchValue: String, action: Action, mailboxID: String? = nil,
        forwardTo: String? = nil, keepCopy: Bool? = nil, rejectReason: String? = nil, priority: Int? = nil
    ) {
        self.domainId = domainID
        self.name = name
        self.enabled = enabled
        self.matchField = matchField
        self.matchOperator = matchOperator
        self.matchValue = matchValue
        self.action = action
        self.mailboxId = mailboxID
        self.forwardTo = forwardTo
        self.keepCopy = keepCopy
        self.rejectReason = rejectReason
        self.priority = priority
    }
}

/// A mailbox a domain rule may deliver to.
public struct DomainRuleMailbox: Hashable, Decodable, Sendable, Identifiable {
    public var id: String
    public var localPart: String
    public var displayName: String?
    public var disabled: Bool
}

public struct DomainRoutingRules: Hashable, Decodable, Sendable {
    /// By priority, highest first.
    public var rules: [DomainRoutingRule]
    public var mailboxes: [DomainRuleMailbox]
}
