import Foundation
import Testing
import TMFeatures
import TMServerAPI
@testable import TarleMail

/// The Settings window of the Mac app (plans/01 M6.7): which tabs a key gets, the local preferences, and the server
/// settings on top of the fake server.
@MainActor
@Suite("Settings")
struct SettingsTests {
    // MARK: Tabs by scope

    @Test func anAppPasswordKeepsOnlyTheLocalTabs() {
        let expected: [SettingsTab] = [.accounts, .general, .notifications, .reading, .keyboard, .storage]
        #expect(SettingsTab.visible(for: .mailOnly) == expected)
        #expect(SettingsTab.visible(for: AccountFeatures(keyKind: .legacy, scopes: ["jmap", "settings", "mail:extras"])) == expected)
        #expect(SettingsTab.visible(for: nil) == expected)
    }

    @Test func aFullDeviceKeyGetsEveryTab() {
        let features = AccountFeatures(keyKind: .device, scopes: ["jmap", "mail:extras", "settings", "contacts", "drive", "agent"])
        #expect(SettingsTab.visible(for: features) == SettingsTab.allCases)
        // Without the assistant scope (a key from before the assistant) the Assistant tab is not offered.
        let older = AccountFeatures(keyKind: .device, scopes: ["jmap", "mail:extras", "settings", "contacts", "drive"])
        #expect(SettingsTab.visible(for: older) == SettingsTab.allCases.filter { $0 != .assistant })
    }

    @Test func tabsFollowTheScopesOfTheKey() {
        let extrasOnly = SettingsTab.visible(for: AccountFeatures(keyKind: .device, scopes: ["jmap", "mail:extras"]))
        #expect(extrasOnly == [.accounts, .general, .notifications, .reading, .compose, .security, .keyboard, .storage])

        let settingsOnly = SettingsTab.visible(for: AccountFeatures(keyKind: .device, scopes: ["jmap", "settings"]))
        #expect(settingsOnly.contains(.signatures))
        #expect(settingsOnly.contains(.autoReply))
        #expect(settingsOnly.contains(.rules))
        #expect(settingsOnly.contains(.forwarding))
        #expect(settingsOnly.contains(.spamAndTrash))
        #expect(settingsOnly.contains(.devices))

        let mailOnlyDevice = SettingsTab.visible(for: AccountFeatures(keyKind: .device, scopes: ["jmap"]))
        #expect(mailOnlyDevice == [.accounts, .general, .notifications, .reading, .keyboard, .storage])
    }

    @Test func theSignedInFakeAccountSeesTheServerTabs() async throws {
        let (_, session) = try await signedInApp()
        // The fake key has no `agent` scope.
        #expect(SettingsTab.visible(for: session.features) == SettingsTab.allCases.filter { $0 != .assistant })
    }

    // MARK: Local preferences

    @Test func theMarkReadSettingMapsToThePolicyOfTheReader() {
        #expect(MarkReadSetting.immediately.policy == .immediately)
        #expect(MarkReadSetting.afterOneSecond.policy == .after(.seconds(1)))
        #expect(MarkReadSetting.afterFiveSeconds.policy == .after(.seconds(5)))
        #expect(MarkReadSetting.never.policy == .never)
    }

    @Test func localPreferencesFallBackToTheirDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "SettingsTests-\(UUID().uuidString)"))
        #expect(LocalPreference.markRead(defaults) == .afterOneSecond)
        #expect(LocalPreference.composeFormat(defaults) == .rich)
        defaults.set(MarkReadSetting.never.rawValue, forKey: LocalPreference.markReadKey)
        defaults.set(ComposeFormatSetting.plain.rawValue, forKey: LocalPreference.composeFormatKey)
        #expect(LocalPreference.markRead(defaults) == .never)
        #expect(LocalPreference.composeFormat(defaults) == .plain)
        defaults.set("garbage", forKey: LocalPreference.markReadKey)
        #expect(LocalPreference.markRead(defaults) == .afterOneSecond)
    }

    @Test func aNewWindowReadsTheMarkReadPreferenceForItsReader() async throws {
        let before = UserDefaults.standard.string(forKey: LocalPreference.markReadKey)
        defer { UserDefaults.standard.set(before, forKey: LocalPreference.markReadKey) }
        UserDefaults.standard.set(MarkReadSetting.afterFiveSeconds.rawValue, forKey: LocalPreference.markReadKey)
        let (app, session) = try await signedInApp()
        let model = MailWindowModel(environment: app.environment)
        model.attach(to: session, restoring: .allInboxes)
        #expect(model.reader?.markReadPolicy == .after(.seconds(5)))
    }

    // MARK: Security links

    @Test func securityLinksOpenTheRealWebRoutes() throws {
        let server = try #require(URL(string: "https://mail.example.test"))
        #expect(SecurityLink.password.url(server: server).absoluteString == "https://mail.example.test/settings/security")
        #expect(SecurityLink.passkeys.url(server: server).absoluteString == "https://mail.example.test/settings/security")
        #expect(SecurityLink.totp.url(server: server).absoluteString == "https://mail.example.test/settings/security")
        #expect(SecurityLink.appPasswords.url(server: server).absoluteString == "https://mail.example.test/settings/app-passwords")
    }

    // MARK: Server settings on the fake server

    @Test func theSignatureOfAMailboxSavesAndComesBack() async throws {
        let (_, session) = try await signedInApp()
        let model = MailboxSettingsModel(session: session, mailboxID: "mb1")
        await model.loadable.load()
        #expect(model.loadable.value?.signature == "<p>Ada Lovelace</p>")

        #expect(await model.saveSignature(html: "<p><b>Ada</b> L.</p>"))
        #expect(model.loadable.value?.signature == "<p><b>Ada</b> L.</p>")

        let reloaded = MailboxSettingsModel(session: session, mailboxID: "mb1")
        await reloaded.loadable.load()
        #expect(reloaded.loadable.value?.signature == "<p><b>Ada</b> L.</p>")

        #expect(await reloaded.saveSignature(html: ""))
        #expect(reloaded.loadable.value?.signature == nil)
    }

    @Test func aMailboxWithoutFullAccessIsReadOnlyInTheSettings() async throws {
        let (_, session) = try await signedInApp()
        let infos = (session.profile?.mailboxes ?? []).map(MailboxInfo.init)
        #expect(infos.first { $0.id == "mb1" }?.canManage == true)
        #expect(infos.first { $0.id == "mb5" }?.canManage == true)
        #expect(infos.first { $0.id == "mb2" }?.canManage == false)

        let model = MailboxSettingsModel(session: session, mailboxID: "mb2")
        await model.loadable.load()
        #expect(model.loadable.state == .loaded)
        #expect(await model.saveSignature(html: "<p>x</p>") == false)
        #expect(model.loadable.saveFailure != nil)
    }

    @Test func autoReplySavesPerMailbox() async throws {
        let (_, session) = try await signedInApp()
        let model = MailboxSettingsModel(session: session, mailboxID: "mb5")
        await model.loadable.load()
        #expect(model.loadable.value?.autoReplyEnabled == false)
        #expect(await model.saveAutoReply(enabled: true, subject: "Away", message: "Back on Monday."))
        #expect(model.loadable.value?.autoReplyEnabled == true)
        #expect(model.loadable.value?.autoReplyBody == "Back on Monday.")

        let personal = MailboxSettingsModel(session: session, mailboxID: "mb1")
        await personal.loadable.load()
        #expect(personal.loadable.value?.autoReplyEnabled == false)
    }

    @Test func routingRulesAreCreatedEditedAndDeletedPerMailbox() async throws {
        let (_, session) = try await signedInApp()
        let model = RoutingRulesModel(session: session, mailboxID: "mb1")
        await model.loadable.load()
        #expect(model.loadable.value?.isEmpty == true)

        let input = RoutingRuleInput(
            mailboxID: "mb1", matchField: .email, matchOperator: .contains, matchValue: "newsletter", destination: .spam, priority: 0)
        #expect(await model.save(input, replacing: nil))
        let rule = try #require(model.loadable.value?.first)
        #expect(rule.action == "spam")
        #expect(rule.matchValue == "newsletter")

        var edited = input
        edited.matchValue = "offers"
        edited.destination = .trash
        #expect(await model.save(edited, replacing: rule))
        #expect(model.loadable.value?.first?.action == "trash")

        #expect(await model.delete(try #require(model.loadable.value?.first)))
        #expect(model.loadable.value?.isEmpty == true)
    }

    @Test func composeRemoteContentTimeZoneAndTrashSaveThroughTheServer() async throws {
        let (_, session) = try await signedInApp()

        let compose = ComposeSettingsModel(session: session)
        await compose.loadable.load()
        #expect(await compose.setUndoSend(seconds: 15))
        #expect(await compose.setTrackOpensDefault(true))
        #expect(compose.loadable.value?.undoSendSeconds == 15)
        #expect(compose.loadable.value?.trackOpensDefault == true)

        let remote = RemoteContentSettingsModel(session: session)
        await remote.loadable.load()
        #expect(remote.loadable.value?.senders == ["news@example.net"])
        #expect(await remote.setMode(.newSender))
        #expect(remote.loadable.value?.mode == .newSender)
        #expect(await remote.forget("news@example.net"))
        #expect(remote.loadable.value?.senders.isEmpty == true)

        let zone = TimeZoneSettingsModel(session: session)
        await zone.loadable.load()
        #expect(await zone.set("Europe/Zurich"))
        #expect(zone.loadable.value?.identifier == "Europe/Zurich")

        let trash = TrashSettingsModel(session: session)
        await trash.loadable.load()
        #expect(await trash.set(days: 90))
        #expect(trash.loadable.value?.days == 90)
    }

    @Test func forwardingSpamAndDevicesSaveThroughTheServer() async throws {
        let (_, session) = try await signedInApp()

        let forwarding = ForwardingSettingsModel(session: session)
        await forwarding.loadable.load()
        #expect(await forwarding.save(address: "ada@home.example.test"))
        #expect(forwarding.loadable.value?.forwardingEmail == "ada@home.example.test")

        let spam = SpamSettingsModel(session: session)
        await spam.loadable.load()
        #expect(spam.loadable.value == true)
        #expect(await spam.set(false))
        #expect(spam.loadable.value == false)

        let devices = DevicesSettingsModel(session: session)
        await devices.loadable.load()
        #expect(devices.loadable.value?.map(\.id) == ["key-1", "key-2"])
        #expect(await devices.revoke(try #require(devices.loadable.value?.last)))
        #expect(devices.loadable.value?.map(\.id) == ["key-1"])
    }
}
