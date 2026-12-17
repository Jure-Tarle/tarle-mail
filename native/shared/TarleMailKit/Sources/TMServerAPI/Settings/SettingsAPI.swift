import Foundation

/// B4 routes under `/api/v1/settings/**`. Scope `settings`. A key without it gets 403.
public struct SettingsAPI: Sendable {
    let client: ServerAPIClient

    private static func path(_ rest: String...) -> [String] { ["api", "v1", "settings"] + rest }

    // MARK: Profile

    public func profile() async throws -> UserProfile {
        let envelope: ProfileEnvelope = try await client.get(Self.path("profile"))
        return envelope.user
    }

    public func updateProfile(_ update: ProfileUpdate) async throws -> UserProfile {
        let envelope: ProfileEnvelope = try await client.send(.patch, Self.path("profile"), body: update, idempotent: true)
        return envelope.user
    }

    /// The avatar image bytes, or nil when the account has none.
    public func avatar() async throws -> Data? {
        do {
            return try await client.perform(.get, Self.path("profile", "avatar")).body
        } catch APIError.notFound {
            return nil
        }
    }

    /// Sets the IANA time zone, or `nil` to follow the device.
    @discardableResult
    public func setTimeZone(_ timeZone: String?) async throws -> String? {
        let result: TimeZoneBody = try await client.send(
            .patch, Self.path("time-zone"), body: TimeZoneBody(timeZone: timeZone), idempotent: true)
        return result.timeZone
    }

    /// Needs a Pro or Team licence (403 without). An empty string clears the address.
    @discardableResult
    public func setForwarding(email: String) async throws -> String? {
        let result: ForwardingBody = try await client.send(
            .patch, Self.path("forwarding"), body: ForwardingBody(forwardingEmail: email), idempotent: true)
        return result.forwardingEmail
    }

    // MARK: Preferences

    public func compose() async throws -> ComposeSettings {
        try await client.get(Self.path("compose"))
    }

    public func updateCompose(_ update: ComposeSettingsUpdate) async throws -> ComposeSettings {
        try await client.send(.patch, Self.path("compose"), body: update, idempotent: true)
    }

    public func spamProtection() async throws -> Bool {
        try await enabled(Self.path("spam"))
    }

    public func setSpamProtection(_ enabled: Bool) async throws -> Bool {
        try await setEnabled(Self.path("spam"), enabled)
    }

    /// Whether the full recipient addresses are shown.
    public func recipientAddresses() async throws -> Bool {
        try await enabled(Self.path("recipient-addresses"))
    }

    public func setRecipientAddresses(_ enabled: Bool) async throws -> Bool {
        try await setEnabled(Self.path("recipient-addresses"), enabled)
    }

    /// One on/off switch; the app owns the key map.
    public func shortcuts() async throws -> Bool {
        try await enabled(Self.path("shortcuts"))
    }

    public func setShortcuts(_ enabled: Bool) async throws -> Bool {
        try await setEnabled(Self.path("shortcuts"), enabled)
    }

    /// Days until Trash empties (1 to 365), or nil for never.
    public func trashRetentionDays() async throws -> Int? {
        let result: TrashRetentionBody = try await client.get(Self.path("trash-retention"))
        return result.days
    }

    @discardableResult
    public func setTrashRetentionDays(_ days: Int?) async throws -> Int? {
        let result: TrashRetentionBody = try await client.send(
            .patch, Self.path("trash-retention"), body: TrashRetentionBody(days: days), idempotent: true)
        return result.days
    }

    // MARK: Remote content

    /// The mode; with `sender` also whether that address is already allowed (mode `new_sender` only).
    public func remoteContent(sender: String? = nil) async throws -> RemoteContentSetting {
        try await client.get(Self.path("remote-content"), query: sender.map { [URLQueryItem(name: "sender", value: $0)] } ?? [])
    }

    /// The mode and the senders whose remote content the user allowed.
    public func remoteContentSenders() async throws -> RemoteContentSetting {
        try await client.get(Self.path("remote-content"), query: [URLQueryItem(name: "senders", value: "1")])
    }

    @discardableResult
    public func setRemoteContentMode(_ mode: RemoteContentMode) async throws -> RemoteContentMode {
        let result: ModeBody = try await client.send(
            .patch, Self.path("remote-content"), body: ModeBody(mode: mode), idempotent: true)
        return result.mode
    }

    public func allowRemoteContent(from sender: String) async throws {
        _ = try await client.perform(.post, Self.path("remote-content"), body: SenderBody(sender: sender), idempotent: true)
    }

    public func forgetRemoteContent(from sender: String) async throws {
        _ = try await client.perform(.delete, Self.path("remote-content"), body: SenderBody(sender: sender))
    }

    public func attachmentPolicy() async throws -> MeProfile.AttachmentPolicy {
        try await client.get(Self.path("attachment-policy"))
    }

    // MARK: Devices

    public func devices() async throws -> [DeviceKey] {
        let envelope: DevicesEnvelope = try await client.get(Self.path("devices"))
        return envelope.devices
    }

    /// Revokes one of the account's own devices, the calling one included.
    public func revokeDevice(id: String) async throws {
        _ = try await client.perform(.delete, Self.path("devices", id))
    }

    // MARK: Mailboxes

    /// Needs read access to the mailbox.
    public func mailbox(id: String) async throws -> MailboxSettings {
        let envelope: MailboxEnvelope = try await client.get(Self.path("mailboxes", id))
        return envelope.mailbox
    }

    /// Needs manage access (404 otherwise).
    public func updateMailbox(id: String, _ update: MailboxSettingsUpdate) async throws -> MailboxSettings {
        let envelope: MailboxEnvelope = try await client.send(
            .patch, Self.path("mailboxes", id), body: update, idempotent: true)
        return envelope.mailbox
    }

    public func mailboxPreferences() async throws -> MailboxPreferences {
        try await client.get(Self.path("mailboxes", "preferences"))
    }

    /// Saves the order and returns the ids the server kept (ones the user cannot access are dropped).
    @discardableResult
    public func setMailboxOrder(_ mailboxIDs: [String]) async throws -> [String] {
        let result: OrderBody = try await client.send(
            .put, Self.path("mailboxes", "order"), body: OrderBody(mailboxIds: mailboxIDs))
        return result.mailboxIds
    }

    /// Sets the colour (`#rrggbb`) of one mailbox, or `nil` to go back to the automatic one. Returns all colours.
    @discardableResult
    public func setMailboxColor(mailboxID: String, color: String?) async throws -> [String: String] {
        let result: ColorsResult = try await client.send(
            .put, Self.path("mailboxes", "colors"), body: ColorBody(mailboxId: mailboxID, color: color))
        return result.colors
    }

    // MARK: Routing rules

    /// The mailbox's own rules (never domain rules). Needs manage access.
    public func routingRules(mailboxID: String) async throws -> [RoutingRule] {
        let envelope: RulesEnvelope = try await client.get(
            Self.path("routing-rules"), query: [URLQueryItem(name: "mailboxId", value: mailboxID)])
        return envelope.rules
    }

    /// Returns the id of the new rule.
    public func createRoutingRule(_ rule: RoutingRuleInput) async throws -> String {
        let created: CreatedRule = try await client.send(.post, Self.path("routing-rules"), body: rule)
        return created.id
    }

    public func updateRoutingRule(id: String, _ rule: RoutingRuleInput) async throws {
        _ = try await client.perform(.patch, Self.path("routing-rules", id), body: rule, idempotent: true)
    }

    public func deleteRoutingRule(id: String) async throws {
        _ = try await client.perform(.delete, Self.path("routing-rules", id))
    }

    // MARK: Helpers

    private func enabled(_ path: [String]) async throws -> Bool {
        let result: EnabledBody = try await client.get(path)
        return result.enabled
    }

    private func setEnabled(_ path: [String], _ value: Bool) async throws -> Bool {
        let result: EnabledBody = try await client.send(.patch, path, body: EnabledBody(enabled: value), idempotent: true)
        return result.enabled
    }
}

private struct ProfileEnvelope: Decodable { let user: UserProfile }
private struct EnabledBody: Codable { let enabled: Bool }
private struct ModeBody: Codable { let mode: RemoteContentMode }
private struct SenderBody: Encodable { let sender: String }
private struct DevicesEnvelope: Decodable { let devices: [DeviceKey] }
private struct MailboxEnvelope: Decodable { let mailbox: MailboxSettings }
private struct OrderBody: Codable { let mailboxIds: [String] }
private struct ColorsResult: Decodable { let colors: [String: String] }
private struct RulesEnvelope: Decodable { let rules: [RoutingRule] }
private struct CreatedRule: Decodable { let id: String }

/// `null` must reach the server, so these encode their optional explicitly.
private struct TimeZoneBody: Codable {
    let timeZone: String?
    private enum Keys: String, CodingKey { case timeZone }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(timeZone, forKey: .timeZone)
    }
}

private struct TrashRetentionBody: Codable {
    let days: Int?
    private enum Keys: String, CodingKey { case days }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(days, forKey: .days)
    }
}

private struct ColorBody: Encodable {
    let mailboxId: String
    let color: String?
    private enum Keys: String, CodingKey { case mailboxId, color }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(mailboxId, forKey: .mailboxId)
        try container.encode(color, forKey: .color)
    }
}

private struct ForwardingBody: Codable {
    let forwardingEmail: String?
}
