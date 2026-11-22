import Foundation
import Observation
import TMServerAPI

/// Domains and their routing: the list with a DNS status light, connect and check, DNS records, health check and
/// repair, sending and receiving provider, fallback, tracking host, BIMI logo and the routing rules with the catch-all
/// (plans/01 M9.3, plans/02 I9). Provider credentials are web only (``WebOnlyAction/providerCredentials``).
@MainActor
@Observable
public final class DomainsAdminModel {
    /// The traffic light of a domain in the list.
    public enum Light: Equatable, Sendable {
        case ok, warning, problem
        /// DNS was not read (list loaded without it) or the status is not known.
        case unknown
    }

    /// A change that would shadow another mail service's MX records, waiting for the admin's answer. Nothing was
    /// deleted; ``DomainsAdminModel/confirmReplaceMX()`` repeats it with `replaceMx`.
    public struct MXPrompt: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case connect(DomainConnect)
            case setSending(domainID: String, provider: DomainSendingProvider)
            case receivingSetup(domainID: String, provider: DomainProviderTarget)
        }

        public var action: Action
        public var conflict: MXConflictError
    }

    public struct Detail: Equatable, Sendable {
        public var domain: ManagedDomain
        public var dns: DomainDNS
        /// The sections below are nil when the server did not answer them.
        public var health: DomainHealth?
        public var fallback: [DomainSendingProvider]?
        public var tracking: DomainTracking?
        public var bimi: DomainBIMI?
        public var sending: DomainSendingPresence?
        public var receiving: DomainReceivingPresence?

        /// The DNS records of the domain as text the admin can paste into a DNS panel, one record per line.
        public var copyableDNS: String {
            DomainsAdminModel.copyableText(dns.routing.records + dns.sending)
        }
    }

    /// The fields of a routing rule in the editor. A catch-all has `matchValue == "*"`.
    public struct RuleDraft: Equatable, Sendable {
        public var name = ""
        public var enabled = true
        public var matchField: DomainRoutingRuleInput.MatchField? = .recipient
        public var matchOperator: DomainRoutingRuleInput.MatchOperator? = .contains
        public var matchValue = ""
        public var action: DomainRoutingRuleInput.Action = .store
        public var mailboxID: String?
        public var forwardTo = ""
        public var keepCopy = false
        public var rejectReason = ""
        public var priority = 0

        public init() {}

        public init(_ rule: DomainRoutingRule) {
            name = rule.name ?? ""
            enabled = rule.enabled
            matchField = rule.matchField
            matchOperator = rule.matchOperator
            matchValue = rule.matchValue
            action = DomainRoutingRuleInput.Action(rawValue: rule.action.rawValue) ?? .store
            mailboxID = rule.mailboxId
            forwardTo = rule.forwardTo ?? ""
            keepCopy = rule.keepCopy
            rejectReason = rule.rejectReason ?? ""
            priority = rule.priority
        }

        /// A catch-all with this action: everything no other rule took.
        public static func catchAll(
            action: DomainRoutingRuleInput.Action, mailboxID: String? = nil, forwardTo: String = "",
            keepCopy: Bool = false, rejectReason: String = ""
        ) -> RuleDraft {
            var draft = RuleDraft()
            draft.matchField = nil
            draft.matchOperator = nil
            draft.matchValue = DomainsAdminModel.catchAllValue
            draft.action = action
            draft.mailboxID = mailboxID
            draft.forwardTo = forwardTo
            draft.keepCopy = keepCopy
            draft.rejectReason = rejectReason
            return draft
        }
    }

    public nonisolated static let catchAllValue = "*"
    /// The server refuses a larger BIMI logo (400).
    public static let bimiMaxBytes = 32 * 1024
    public static let priorities = 0...1000

    public let context: AdminContext
    public private(set) var state: AdminLoadState = .idle
    public private(set) var domains: [ManagedDomain] = []
    public private(set) var dnsSummaries: [String: DomainDNSSummary] = [:]

    public private(set) var detailState: AdminLoadState = .idle
    public private(set) var detail: Detail?
    public private(set) var receivingSetup: DomainReceivingSetup?

    public private(set) var preflight: DomainPreflight?
    public private(set) var lastConnected: ConnectedDomain?
    public private(set) var repairResult: DomainRepairResult?
    public private(set) var mxPrompt: MXPrompt?

    public private(set) var rulesState: AdminLoadState = .idle
    public private(set) var routingDomains: [ManagedDomain] = []
    public private(set) var rules: DomainRoutingRules?

    public private(set) var isWorking = false
    public private(set) var problem: AdminFailure?

    public init(context: AdminContext) {
        self.context = context
    }

    private var api: AdminDomainsAPI { context.api.adminDomains }

    // MARK: List

    /// Loads the domains with their DNS status (slower: the server reads DNS for each).
    public func load(includeDNS: Bool = true) async {
        state = .loading
        switch await context.attempt({ try await api.domains(includeDNS: includeDNS) }) {
        case .success(let list):
            domains = list.domains
            dnsSummaries = list.dns ?? [:]
            state = .loaded
        case .failure(let failure):
            state = .failed(failure)
        }
    }

    public func light(for domain: ManagedDomain) -> Light {
        if domain.status == .error { return .problem }
        guard let summary = dnsSummaries[domain.id] else { return domain.status == .pending ? .warning : .unknown }
        if summary.auth?["mx"] == .missing || (domain.routingEnabled && !summary.routing.configured) { return .problem }
        let auth = summary.auth ?? [:]
        let sendingGap = domain.sendingEnabled && !summary.sending.configured
        if domain.status == .pending || domain.dnsSkipped || !summary.routing.missing.isEmpty || sendingGap
            || auth.values.contains(.missing)
        {
            return .warning
        }
        return auth.isEmpty || auth.values.contains(.unknown) ? .unknown : .ok
    }

    // MARK: Connect

    /// Looks for the Cloudflare zone of the hostname before connecting it.
    @discardableResult
    public func check(hostname: String) async -> DomainPreflight? {
        guard let hostname = Self.cleaned(hostname) else {
            problem = .invalid("Enter a domain such as example.com.")
            return nil
        }
        preflight = nil
        guard let found = await perform({ try await api.check(hostname: hostname) }) else { return nil }
        preflight = found
        return found
    }

    /// Connects a domain. Other MX records pause it in ``mxPrompt`` until ``confirmReplaceMX()`` or ``cancelMXConflict()``.
    @discardableResult
    public func connect(_ domain: DomainConnect) async -> ConnectedDomain? {
        guard let hostname = Self.cleaned(domain.hostname) else {
            problem = .invalid("Enter a domain such as example.com.")
            return nil
        }
        var request = domain
        request.hostname = hostname
        guard let connected = await perform({ try await api.connect(request) }, mx: .connect(request)) else { return nil }
        lastConnected = connected
        await load()
        return connected
    }

    public func setDNSSkipped(domainID: String, _ skipped: Bool) async -> Bool {
        guard await perform({ try await api.setDNSSkipped(domainID: domainID, skipped) }) != nil else { return false }
        await load()
        return true
    }

    /// The name an admin types to confirm disconnecting a domain: its hostname.
    public func confirmationName(for domain: ManagedDomain) -> String {
        domain.hostname
    }

    @discardableResult
    public func delete(_ domain: ManagedDomain, confirmation: String) async -> Bool {
        guard confirmation.trimmingCharacters(in: .whitespacesAndNewlines) == confirmationName(for: domain) else {
            problem = .confirmationMismatch
            return false
        }
        guard await perform({ try await api.deleteDomain(id: domain.id) }) != nil else { return false }
        domains.removeAll { $0.id == domain.id }
        if detail?.domain.id == domain.id { detail = nil }
        return true
    }

    // MARK: MX conflict

    /// Repeats the paused change with `replaceMx` after the admin confirmed it.
    @discardableResult
    public func confirmReplaceMX() async -> Bool {
        guard let prompt = mxPrompt else { return false }
        mxPrompt = nil
        switch prompt.action {
        case .connect(var request):
            request.replaceMxRecords = true
            guard let connected = await perform({ try await api.connect(request) }) else { return false }
            lastConnected = connected
            await load()
        case .setSending(let domainID, let provider):
            guard await perform({ try await api.setSending(domainID: domainID, provider: provider, replaceMx: true) }) != nil
            else { return false }
            await loadDetail(id: domainID)
        case .receivingSetup(let domainID, let provider):
            guard await perform({ try await api.runReceivingSetup(domainID: domainID, provider: provider, replaceMx: true) })
                != nil
            else { return false }
            await loadDetail(id: domainID)
        }
        return true
    }

    public func cancelMXConflict() {
        mxPrompt = nil
    }

    // MARK: Detail

    public func loadDetail(id: String) async {
        detailState = .loading
        let result = await context.attempt { () -> Detail in
            let view = try await api.dns(domainID: id)
            return Detail(
                domain: view.domain, dns: view.dns, health: try await optional { try await api.health(domainID: id) },
                fallback: try await optional { try await api.fallback(domainID: id) },
                tracking: try await optional { try await api.tracking(domainID: id) },
                bimi: try await optional { try await api.bimi(domainID: id) },
                sending: try await optional { try await api.sending(domainID: id) },
                receiving: try await optional { try await api.receiving(domainID: id) })
        }
        switch result {
        case .success(let loaded):
            detail = loaded
            detailState = .loaded
        case .failure(let failure):
            detail = nil
            detailState = .failed(failure)
        }
    }

    /// One section of the detail: nil when the server refused or could not answer it; a lost token still fails the load.
    private func optional<T>(_ call: () async throws -> T) async throws -> T? {
        do {
            return try await call()
        } catch let error as AdminAccessError {
            throw error
        } catch {
            return nil
        }
    }

    /// Records as lines of `TYPE NAME [PRIORITY ]CONTENT`, separated by tabs, for a DNS panel.
    public nonisolated static func copyableText(_ records: [DNSRecord]) -> String {
        records.compactMap { record in
            guard let type = record.type, let name = record.name, let content = record.content else { return nil }
            let value = record.priority.map { "\($0) \(content)" } ?? content
            return [type, name, value].joined(separator: "\t")
        }.joined(separator: "\n")
    }

    // MARK: Health

    /// Applies the repairs picked from the health plan (`DomainHealth.PlanItem.key`, 1 to 50 of them).
    @discardableResult
    public func repairHealth(keys: [String]) async -> Bool {
        guard let id = detail?.domain.id else { return false }
        guard (1...50).contains(keys.count) else {
            problem = .invalid("Pick 1 to 50 repairs.")
            return false
        }
        guard let result = await perform({ try await api.repairHealth(domainID: id, keys: keys) }) else { return false }
        repairResult = result
        detail?.health = result.health
        return true
    }

    // MARK: Sending and receiving

    /// Chooses the sending provider. `cloudflare` may pause in ``mxPrompt``; the choice itself is already saved then.
    @discardableResult
    public func setSending(_ provider: DomainSendingProvider) async -> Bool {
        guard let id = detail?.domain.id else { return false }
        guard
            let change = await perform(
                { try await api.setSending(domainID: id, provider: provider) },
                mx: .setSending(domainID: id, provider: provider))
        else { return false }
        detail?.domain = change.domain
        if let warning = change.warning { problem = .rejected(warning) }
        return true
    }

    @discardableResult
    public func setReceiving(_ provider: DomainReceivingProvider) async -> Bool {
        guard let id = detail?.domain.id else { return false }
        guard let domain = await perform({ try await api.setReceiving(domainID: id, provider: provider) }) else { return false }
        detail?.domain = domain
        return true
    }

    /// Removes the configuration of a provider that is not in use.
    @discardableResult
    public func removeSending(_ target: DomainProviderTarget) async -> Bool {
        guard let id = detail?.domain.id else { return false }
        guard await perform({ try await api.removeSending(domainID: id, target: target) }) != nil else { return false }
        await loadDetail(id: id)
        return true
    }

    @discardableResult
    public func removeReceiving(_ target: DomainProviderTarget) async -> Bool {
        guard let id = detail?.domain.id else { return false }
        guard await perform({ try await api.removeReceiving(domainID: id, target: target) }) != nil else { return false }
        await loadDetail(id: id)
        return true
    }

    public func loadReceivingSetup(_ provider: DomainProviderTarget) async {
        guard let id = detail?.domain.id else { return }
        receivingSetup = await perform({ try await api.receivingSetup(domainID: id, provider: provider) })
    }

    /// Runs the setup of a receiving provider; other MX records pause it in ``mxPrompt``.
    @discardableResult
    public func runReceivingSetup(_ provider: DomainProviderTarget) async -> Bool {
        guard let id = detail?.domain.id else { return false }
        guard
            await perform(
                { try await api.runReceivingSetup(domainID: id, provider: provider) },
                mx: .receivingSetup(domainID: id, provider: provider)) != nil
        else { return false }
        await loadDetail(id: id)
        await loadReceivingSetup(provider)
        return true
    }

    // MARK: Fallback, tracking, BIMI

    /// Sets the ordered fallback providers; no provider twice, `none` is no fallback.
    @discardableResult
    public func setFallback(_ providers: [DomainSendingProvider]) async -> Bool {
        guard let id = detail?.domain.id else { return false }
        guard Set(providers).count == providers.count, !providers.contains(.none) else {
            problem = .invalid("Each provider can appear once.")
            return false
        }
        guard let saved = await perform({ try await api.setFallback(domainID: id, providers) }) else { return false }
        detail?.fallback = saved
        return true
    }

    /// The host serving read-receipt pixels: the domain or one of its subdomains. Empty removes it.
    @discardableResult
    public func setTracking(hostname: String) async -> Bool {
        guard let id = detail?.domain.id else { return false }
        let host = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let tracking = await perform({ try await api.setTracking(domainID: id, hostname: host.isEmpty ? nil : host) })
        else { return false }
        detail?.tracking = tracking
        return true
    }

    /// Uploads the BIMI logo (SVG Tiny PS). Larger than 32 KB is refused here, before the upload.
    @discardableResult
    public func setBIMILogo(svg: String) async -> Bool {
        guard let id = detail?.domain.id else { return false }
        guard !svg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            problem = .invalid("The logo is empty.")
            return false
        }
        guard svg.utf8.count <= Self.bimiMaxBytes else {
            problem = .invalid("The logo is larger than 32 KB.")
            return false
        }
        guard let bimi = await perform({ try await api.setBIMILogo(domainID: id, svg: svg) }) else { return false }
        detail?.bimi = bimi
        return true
    }

    @discardableResult
    public func removeBIMILogo() async -> Bool {
        guard let id = detail?.domain.id else { return false }
        guard let bimi = await perform({ try await api.removeBIMILogo(domainID: id) }) else { return false }
        detail?.bimi = bimi
        return true
    }

    // MARK: Routing rules

    public func loadRoutingDomains() async {
        rulesState = .loading
        switch await context.attempt({ try await api.routingDomains() }) {
        case .success(let list):
            routingDomains = list
            rulesState = .loaded
        case .failure(let failure):
            rulesState = .failed(failure)
        }
    }

    public func loadRules(domainID: String) async {
        rulesState = .loading
        switch await context.attempt({ try await api.routingRules(domainID: domainID) }) {
        case .success(let loaded):
            rules = loaded
            rulesState = .loaded
        case .failure(let failure):
            rules = nil
            rulesState = .failed(failure)
        }
    }

    /// The rules by priority, highest first, without the catch-all.
    public var orderedRules: [DomainRoutingRule] {
        (rules?.rules ?? []).filter { $0.matchValue != Self.catchAllValue }.sorted { $0.priority > $1.priority }
    }

    public var catchAll: DomainRoutingRule? {
        rules?.rules.first { $0.matchValue == Self.catchAllValue }
    }

    /// Rules with a spam or trash action come from the web app and are only shown, not edited.
    public func isEditable(_ rule: DomainRoutingRule) -> Bool {
        DomainRoutingRuleInput.Action(rawValue: rule.action.rawValue) != nil
    }

    @discardableResult
    public func createRule(domainID: String, _ draft: RuleDraft) async -> Bool {
        guard let input = makeInput(domainID: domainID, draft) else { return false }
        guard await perform({ try await api.createRoutingRule(input) }) != nil else { return false }
        await loadRules(domainID: domainID)
        return true
    }

    @discardableResult
    public func updateRule(_ rule: DomainRoutingRule, _ draft: RuleDraft) async -> Bool {
        guard isEditable(rule) else {
            problem = .forbidden
            return false
        }
        guard let input = makeInput(domainID: rule.domainId, draft) else { return false }
        guard await perform({ try await api.updateRoutingRule(id: rule.id, input) }) != nil else { return false }
        await loadRules(domainID: rule.domainId)
        return true
    }

    @discardableResult
    public func setRule(_ rule: DomainRoutingRule, enabled: Bool) async -> Bool {
        var draft = RuleDraft(rule)
        draft.enabled = enabled
        return await updateRule(rule, draft)
    }

    @discardableResult
    public func deleteRule(_ rule: DomainRoutingRule) async -> Bool {
        guard await perform({ try await api.deleteRoutingRule(id: rule.id) }) != nil else { return false }
        rules?.rules.removeAll { $0.id == rule.id }
        return true
    }

    /// Creates the catch-all of a domain or changes the one it has.
    @discardableResult
    public func setCatchAll(domainID: String, _ draft: RuleDraft) async -> Bool {
        var draft = draft
        draft.matchValue = Self.catchAllValue
        if let existing = rules?.rules.first(where: { $0.domainId == domainID && $0.matchValue == Self.catchAllValue }) {
            draft.priority = existing.priority
            return await updateRule(existing, draft)
        }
        return await createRule(domainID: domainID, draft)
    }

    private func makeInput(domainID: String, _ draft: RuleDraft) -> DomainRoutingRuleInput? {
        let value = draft.matchValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let forwardTo = draft.forwardTo.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = draft.rejectReason.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid: String? =
            if value.isEmpty {
                "Enter what the rule matches."
            } else if draft.matchOperator == .regex, value != Self.catchAllValue,
                (try? NSRegularExpression(pattern: value)) == nil
            {
                "The pattern is not a valid regular expression."
            } else if !Self.priorities.contains(draft.priority) {
                "The priority is 0 to 1000."
            } else if draft.action == .store, draft.mailboxID == nil {
                "Pick the mailbox that receives the mail."
            } else if draft.action == .forward, !forwardTo.contains("@") || forwardTo.contains(where: \.isWhitespace) {
                "Enter the address to forward to."
            } else {
                nil
            }
        if let invalid {
            problem = .invalid(invalid)
            return nil
        }
        return DomainRoutingRuleInput(
            domainID: domainID, name: name.isEmpty ? nil : name, enabled: draft.enabled, matchField: draft.matchField,
            matchOperator: draft.matchOperator, matchValue: value, action: draft.action,
            mailboxID: draft.action == .store ? draft.mailboxID : nil,
            forwardTo: draft.action == .forward ? forwardTo : nil, keepCopy: draft.action == .forward ? draft.keepCopy : nil,
            rejectReason: draft.action == .reject && !reason.isEmpty ? reason : nil, priority: draft.priority)
    }

    public func clearProblem() {
        problem = nil
    }

    // MARK: Helpers

    private static func cleaned(_ hostname: String) -> String? {
        let host = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard host.contains("."), !host.contains(where: \.isWhitespace), !host.contains("@"), !host.contains("/") else {
            return nil
        }
        return host
    }

    /// Runs one change. A ``MXConflictError`` pauses it in ``mxPrompt`` when `mx` says how to repeat it.
    private func perform<T>(_ call: () async throws -> T, mx action: MXPrompt.Action? = nil) async -> T? {
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        problem = nil
        mxPrompt = nil
        switch await context.attempt(call) {
        case .success(let value):
            return value
        case .failure(.mxConflict(let conflict)) where action != nil:
            mxPrompt = MXPrompt(action: action!, conflict: conflict)
            return nil
        case .failure(let failure):
            problem = failure
            return nil
        }
    }
}
