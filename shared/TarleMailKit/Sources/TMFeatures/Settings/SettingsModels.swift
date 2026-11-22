import Foundation
import TMServerAPI

// The models behind the settings screens (`/api/v1/settings`, scope `settings`; templates are `mail:extras`). Each
// wraps one ``Loadable`` that a screen shows, and saves a change at once. Every change returns whether it worked;
// why it failed is in `loadable.saveFailure`.

// MARK: Account

public struct TimeZoneChoice: Equatable, Sendable {
    /// An IANA identifier, nil to follow the device.
    public var identifier: String?

    public init(identifier: String?) {
        self.identifier = identifier
    }
}

@MainActor
public final class TimeZoneSettingsModel {
    public let loadable: Loadable<TimeZoneChoice>
    private let session: AccountSession

    public init(session: AccountSession) {
        self.session = session
        loadable = Loadable { TimeZoneChoice(identifier: try await session.services.api.me.profile().timeZone) }
    }

    @discardableResult
    public func set(_ zone: String?) async -> Bool {
        await loadable.save { TimeZoneChoice(identifier: try await session.services.api.settings.setTimeZone(zone)) }
    }
}

public struct RemoteContentState: Equatable, Sendable {
    public var mode: RemoteContentMode
    public var senders: [String]

    public init(mode: RemoteContentMode, senders: [String]) {
        self.mode = mode
        self.senders = senders
    }
}

@MainActor
public final class RemoteContentSettingsModel {
    public let loadable: Loadable<RemoteContentState>
    private let session: AccountSession

    public init(session: AccountSession) {
        self.session = session
        loadable = Loadable {
            let setting = try await session.services.api.settings.remoteContentSenders()
            return RemoteContentState(mode: setting.mode, senders: setting.senders ?? [])
        }
    }

    @discardableResult
    public func setMode(_ mode: RemoteContentMode) async -> Bool {
        let senders = loadable.value?.senders ?? []
        return await loadable.save {
            RemoteContentState(mode: try await session.services.api.settings.setRemoteContentMode(mode), senders: senders)
        }
    }

    /// Stops loading remote content from `sender` without asking.
    @discardableResult
    public func forget(_ sender: String) async -> Bool {
        let current = loadable.value
        return await loadable.save {
            try await session.services.api.settings.forgetRemoteContent(from: sender)
            return RemoteContentState(mode: current?.mode ?? .ask, senders: (current?.senders ?? []).filter { $0 != sender })
        }
    }
}

@MainActor
public final class ComposeSettingsModel {
    public let loadable: Loadable<ComposeSettings>
    private let session: AccountSession

    public init(session: AccountSession) {
        self.session = session
        loadable = Loadable { try await session.services.api.settings.compose() }
    }

    /// 0 turns Undo Send off; the server takes 5, 10, 15 and 30.
    @discardableResult
    public func setUndoSend(seconds: Int) async -> Bool {
        await update(ComposeSettingsUpdate(undoSendSeconds: seconds))
    }

    @discardableResult
    public func setTrackOpensDefault(_ enabled: Bool) async -> Bool {
        await update(ComposeSettingsUpdate(trackOpensDefault: enabled))
    }

    private func update(_ update: ComposeSettingsUpdate) async -> Bool {
        await loadable.save { try await session.services.api.settings.updateCompose(update) }
    }
}

@MainActor
public final class ForwardingSettingsModel {
    public let loadable: Loadable<UserProfile>
    private let session: AccountSession

    public init(session: AccountSession) {
        self.session = session
        loadable = Loadable { try await session.services.api.settings.profile() }
    }

    /// Sets the address a copy of every message goes to; an empty address stops forwarding.
    @discardableResult
    public func save(address: String) async -> Bool {
        let value = address.trimmingCharacters(in: .whitespaces)
        guard let profile = loadable.value else { return false }
        return await loadable.save {
            var changed = profile
            changed.forwardingEmail = try await session.services.api.settings.setForwarding(email: value)
            return changed
        }
    }
}

@MainActor
public final class SpamSettingsModel {
    public let loadable: Loadable<Bool>
    private let session: AccountSession

    public init(session: AccountSession) {
        self.session = session
        loadable = Loadable { try await session.services.api.settings.spamProtection() }
    }

    @discardableResult
    public func set(_ enabled: Bool) async -> Bool {
        await loadable.save { try await session.services.api.settings.setSpamProtection(enabled) }
    }
}

public struct TrashRetention: Equatable, Sendable {
    /// Days until Trash empties, nil for never.
    public var days: Int?

    public init(days: Int?) {
        self.days = days
    }
}

@MainActor
public final class TrashSettingsModel {
    public let loadable: Loadable<TrashRetention>
    private let session: AccountSession

    public init(session: AccountSession) {
        self.session = session
        loadable = Loadable { TrashRetention(days: try await session.services.api.settings.trashRetentionDays()) }
    }

    @discardableResult
    public func set(days: Int?) async -> Bool {
        await loadable.save { TrashRetention(days: try await session.services.api.settings.setTrashRetentionDays(days)) }
    }
}

@MainActor
public final class DevicesSettingsModel {
    public let loadable: Loadable<[DeviceKey]>
    private let session: AccountSession

    public init(session: AccountSession) {
        self.session = session
        loadable = Loadable { try await session.services.api.settings.devices() }
    }

    /// Signs the device out and reloads the list.
    @discardableResult
    public func revoke(_ device: DeviceKey) async -> Bool {
        await loadable.save {
            try await session.services.api.settings.revokeDevice(id: device.id)
            return try await session.services.api.settings.devices()
        }
    }
}

// MARK: Mailbox

/// The signature and the auto-reply of one mailbox. Both screens use it; each changes only its own fields.
@MainActor
public final class MailboxSettingsModel {
    public let loadable: Loadable<MailboxSettings>
    public let mailboxID: String
    private let session: AccountSession

    public init(session: AccountSession, mailboxID: String) {
        self.session = session
        self.mailboxID = mailboxID
        loadable = Loadable { try await session.services.api.settings.mailbox(id: mailboxID) }
    }

    /// An empty signature clears it.
    @discardableResult
    public func saveSignature(html: String) async -> Bool {
        await save(MailboxSettingsUpdate(signature: html.isEmpty ? .clear : .set(html)))
    }

    @discardableResult
    public func saveAutoReply(enabled: Bool, subject: String, message: String) async -> Bool {
        await save(MailboxSettingsUpdate(autoReplyEnabled: enabled, autoReplySubject: subject, autoReplyBody: message))
    }

    private func save(_ update: MailboxSettingsUpdate) async -> Bool {
        await loadable.save { try await session.services.api.settings.updateMailbox(id: mailboxID, update) }
    }
}

@MainActor
public final class RoutingRulesModel {
    public let loadable: Loadable<[RoutingRule]>
    public let mailboxID: String
    private let session: AccountSession

    public init(session: AccountSession, mailboxID: String) {
        self.session = session
        self.mailboxID = mailboxID
        loadable = Loadable { try await session.services.api.settings.routingRules(mailboxID: mailboxID) }
    }

    /// Updates `existing`, or creates a rule when there is none, and reloads the list.
    @discardableResult
    public func save(_ input: RoutingRuleInput, replacing existing: RoutingRule?) async -> Bool {
        await loadable.save {
            let settings = session.services.api.settings
            if let existing {
                try await settings.updateRoutingRule(id: existing.id, input)
            } else {
                _ = try await settings.createRoutingRule(input)
            }
            return try await settings.routingRules(mailboxID: mailboxID)
        }
    }

    @discardableResult
    public func delete(_ rule: RoutingRule) async -> Bool {
        await loadable.save {
            let settings = session.services.api.settings
            try await settings.deleteRoutingRule(id: rule.id)
            return try await settings.routingRules(mailboxID: mailboxID)
        }
    }
}

// MARK: Templates

/// The message templates (`mail:extras`): create, edit and delete. The composer inserts them from its menu.
@MainActor
public final class TemplatesModel {
    public let loadable: Loadable<[MessageTemplate]>
    private let session: AccountSession

    public init(session: AccountSession) {
        self.session = session
        loadable = Loadable { try await session.services.api.mailExtras.templates() }
    }

    /// New templates belong to the primary mailbox and use its address as the sender.
    public var home: MeProfile.Mailbox? {
        session.profile?.mailboxes.first { $0.isPrimary } ?? session.profile?.mailboxes.first
    }

    /// Without a mailbox to put it in, the save fails with `.forbidden`.
    @discardableResult
    public func create(title: String, html: String, text: String) async -> Bool {
        let home = home
        return await loadable.save {
            guard let home else { throw LoadFailure.forbidden }
            let api = session.services.api.mailExtras
            _ = try await api.createTemplate(NewTemplate(mailboxID: home.id, from: home.address, title: title, html: html, text: text))
            return try await api.templates()
        }
    }

    @discardableResult
    public func update(_ template: MessageTemplate, title: String, html: String, text: String) async -> Bool {
        await loadable.save {
            let api = session.services.api.mailExtras
            _ = try await api.updateTemplate(id: template.id, TemplateUpdate(title: title, html: html, text: text))
            return try await api.templates()
        }
    }

    @discardableResult
    public func delete(_ template: MessageTemplate) async -> Bool {
        await loadable.save {
            let api = session.services.api.mailExtras
            try await api.deleteTemplate(id: template.id)
            return try await api.templates()
        }
    }
}
