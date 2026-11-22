import Foundation

/// B8 routes under `/api/v1/admin/domains/**` and `/api/v1/admin/routing-rules/**` (docs/native-api-b8.md). They need the
/// admin token for `admin:domains` (see ``AdminUsersAPI`` for how a missing or expired token behaves). Provider
/// credentials (Resend key, AWS keys, SMTP login) are web only: the server refuses them with `400` and
/// `credentials_web_only`, so no method here takes any. Calls that would shadow another mail service's MX records throw
/// ``MXConflictError``; repeat them with `replaceMx` after the admin confirmed.
public struct AdminDomainsAPI: Sendable {
    let client: ServerAPIClient

    private static let path = ["api", "v1", "admin", "domains"]
    private static let rulesPath = ["api", "v1", "admin", "routing-rules"]

    // MARK: Domains

    /// `includeDNS` adds a per-domain DNS status summary (slower: it reads DNS for every domain).
    public func domains(includeDNS: Bool = false) async throws -> DomainList {
        try await client.adminGet(Self.path, query: includeDNS ? [URLQueryItem(name: "includeDns", value: "true")] : [])
    }

    /// Looks for the Cloudflare zone of `hostname` (502 when there is none).
    public func check(hostname: String) async throws -> DomainPreflight {
        let envelope: PreflightEnvelope = try await client.adminSend(
            .post, Self.path + ["check"], body: HostnameBody(hostname: hostname), idempotent: true)
        return envelope.domain
    }

    /// Connects a domain. `MXConflictError` (`MX_RECORDS_CONFLICT`) when other MX records exist: repeat with
    /// `replaceMxRecords: true` after confirmation.
    public func connect(_ domain: DomainConnect) async throws -> ConnectedDomain {
        try await client.adminSend(.post, Self.path, body: domain)
    }

    public func domain(id: String) async throws -> ManagedDomain {
        let envelope: DomainEnvelope = try await client.adminGet(Self.path + [id])
        return envelope.domain
    }

    /// Clears or sets the "DNS skipped" warning.
    public func setDNSSkipped(domainID: String, _ skipped: Bool) async throws -> ManagedDomain {
        let envelope: DomainEnvelope = try await client.adminSend(
            .patch, Self.path + [domainID], body: DNSSkippedBody(dnsSkipped: skipped), idempotent: true)
        return envelope.domain
    }

    /// Not retried: a repeat after success would be a 404.
    public func deleteDomain(id: String) async throws {
        _ = try await client.adminRequest(.delete, Self.path + [id], idempotent: false)
    }

    public func dns(domainID: String) async throws -> DomainDNSView {
        try await client.adminGet(Self.path + [domainID, "dns"])
    }

    // MARK: Health

    /// Compares DNS with what the providers need and lists the repairs on offer (`plan`).
    public func health(domainID: String) async throws -> DomainHealth {
        let envelope: HealthEnvelope = try await client.adminGet(Self.path + [domainID, "health"])
        return envelope.health
    }

    /// Applies the repairs the admin picked from `plan` (1 to 50 keys of ``DomainHealth/PlanItem``).
    public func repairHealth(domainID: String, keys: [String]) async throws -> DomainRepairResult {
        try await client.adminSend(.post, Self.path + [domainID, "health"], body: RepairBody(keys: keys))
    }

    // MARK: Fallback, tracking, BIMI

    /// The ordered sending providers tried when the main one is over its limit or down.
    public func fallback(domainID: String) async throws -> [DomainSendingProvider] {
        let envelope: FallbackEnvelope = try await client.adminGet(Self.path + [domainID, "fallback"])
        return envelope.fallback
    }

    public func setFallback(domainID: String, _ providers: [DomainSendingProvider]) async throws -> [DomainSendingProvider] {
        let envelope: FallbackEnvelope = try await client.adminSend(
            .put, Self.path + [domainID, "fallback"], body: FallbackEnvelope(fallback: providers), idempotent: true)
        return envelope.fallback
    }

    public func tracking(domainID: String) async throws -> DomainTracking {
        try await client.adminGet(Self.path + [domainID, "tracking"])
    }

    /// The host serving read-receipt pixels: the domain or a subdomain (400), not one of another domain (409); nil removes it.
    public func setTracking(domainID: String, hostname: String?) async throws -> DomainTracking {
        try await client.adminSend(
            .put, Self.path + [domainID, "tracking"], body: TrackingBody(hostname: hostname), idempotent: true)
    }

    public func bimi(domainID: String) async throws -> DomainBIMI {
        try await client.adminGet(Self.path + [domainID, "bimi"])
    }

    /// Saves the logo (SVG Tiny PS, at most 32 KB: larger is `400`, a request over 64 KB `413`) and publishes the record.
    public func setBIMILogo(domainID: String, svg: String) async throws -> DomainBIMI {
        try await client.adminSend(.put, Self.path + [domainID, "bimi"], body: SVGBody(svg: svg), idempotent: true)
    }

    public func removeBIMILogo(domainID: String) async throws -> DomainBIMI {
        let response = try await client.adminRequest(.delete, Self.path + [domainID, "bimi"])
        return try client.decode(response)
    }

    // MARK: Sending and receiving provider

    public func sending(domainID: String) async throws -> DomainSendingPresence {
        try await client.adminGet(Self.path + [domainID, "sending"])
    }

    /// Chooses which already configured provider sends. `cloudflare` can throw ``MXConflictError`` (the choice is still saved).
    public func setSending(
        domainID: String, provider: DomainSendingProvider, replaceMx: Bool? = nil
    ) async throws -> DomainSendingChange {
        try await client.adminSend(
            .put, Self.path + [domainID, "sending"], body: ProviderBody(provider: provider, replaceMx: replaceMx),
            idempotent: true)
    }

    /// Removes a provider's configuration; not the one in use (400).
    public func removeSending(domainID: String, target: DomainProviderTarget) async throws {
        _ = try await client.adminRequest(.delete, Self.path + [domainID, "sending"], body: TargetBody(target: target))
    }

    public func receiving(domainID: String) async throws -> DomainReceivingPresence {
        try await client.adminGet(Self.path + [domainID, "receiving"])
    }

    public func setReceiving(domainID: String, provider: DomainReceivingProvider) async throws -> ManagedDomain {
        let envelope: DomainEnvelope = try await client.adminSend(
            .put, Self.path + [domainID, "receiving"], body: ProviderBody(provider: provider, replaceMx: nil), idempotent: true)
        return envelope.domain
    }

    /// Removes a provider's configuration; not the one in use (400).
    public func removeReceiving(domainID: String, target: DomainProviderTarget) async throws {
        _ = try await client.adminRequest(.delete, Self.path + [domainID, "receiving"], body: TargetBody(target: target))
    }

    /// The setup checklist of a receiving provider (`resend` or `ses`).
    public func receivingSetup(domainID: String, provider: DomainProviderTarget) async throws -> DomainReceivingSetup {
        try await client.adminGet(Self.path + [domainID, "receiving", provider.rawValue])
    }

    /// Runs the provider's setup. `MXConflictError` when other MX records exist: repeat with `replaceMx: true` after confirmation.
    public func runReceivingSetup(
        domainID: String, provider: DomainProviderTarget, replaceMx: Bool? = nil
    ) async throws {
        _ = try await client.adminRequest(
            .post, Self.path + [domainID, "receiving", provider.rawValue], body: ReplaceMXBody(replaceMx: replaceMx))
    }

    // MARK: Routing rules

    /// The domains the caller can administer.
    public func routingDomains() async throws -> [ManagedDomain] {
        let envelope: DomainsEnvelope = try await client.adminGet(Self.rulesPath, query: [URLQueryItem(name: "list", value: "true")])
        return envelope.domains
    }

    public func routingRules(domainID: String) async throws -> DomainRoutingRules {
        try await client.adminGet(Self.rulesPath, query: [URLQueryItem(name: "domainId", value: domainID)])
    }

    /// Answers the new rule's id.
    public func createRoutingRule(_ rule: DomainRoutingRuleInput) async throws -> String {
        let created: CreatedRule = try await client.adminSend(.post, Self.rulesPath, body: rule)
        return created.id
    }

    /// Repeats the full rule; it stays on its own domain.
    public func updateRoutingRule(id: String, _ rule: DomainRoutingRuleInput) async throws {
        _ = try await client.adminRequest(.patch, Self.rulesPath + [id], body: rule, idempotent: true)
    }

    /// Not retried: a repeat after success would be a 404.
    public func deleteRoutingRule(id: String) async throws {
        _ = try await client.adminRequest(.delete, Self.rulesPath + [id], idempotent: false)
    }
}

private struct DomainEnvelope: Decodable { let domain: ManagedDomain }
private struct DomainsEnvelope: Decodable { let domains: [ManagedDomain] }
private struct PreflightEnvelope: Decodable { let domain: DomainPreflight }
private struct HealthEnvelope: Decodable { let health: DomainHealth }
private struct FallbackEnvelope: Codable { let fallback: [DomainSendingProvider] }
private struct CreatedRule: Decodable { let id: String }
private struct HostnameBody: Encodable { let hostname: String }
private struct DNSSkippedBody: Encodable { let dnsSkipped: Bool }
private struct RepairBody: Encodable { let keys: [String] }
private struct SVGBody: Encodable { let svg: String }
private struct TargetBody: Encodable { let target: DomainProviderTarget }
private struct ReplaceMXBody: Encodable { let replaceMx: Bool? }
private struct ProviderBody<Provider: Encodable>: Encodable {
    let provider: Provider
    let replaceMx: Bool?
}

/// `{ "hostname": string | null }`: a nil hostname is sent as `null`.
private struct TrackingBody: Encodable {
    let hostname: String?

    private enum Keys: String, CodingKey { case hostname }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(hostname, forKey: .hostname)
    }
}
