import Foundation
import Testing
@testable import TMServerAPI

// Samples come from docs/native-api-b4.md and src/lib/settings/*.ts of the web repo (branch native-api).

private let settingsPath = "/api/v1/settings"

let settingsCases: [APICase] = [
    APICase(
        name: "profile.get", method: "GET", path: "\(settingsPath)/profile",
        response: #"""
        {"user":{"id":"u1","email":"anna@example.com","name":"Anna","resetEmail":"anna@home.example","forwardingEmail":null,
          "canForwardEmail":false,"hasAvatar":true}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let user = try await client.settings.profile()
            #expect(user.id == "u1" && user.name == "Anna" && user.resetEmail == "anna@home.example" && user.forwardingEmail == nil)
            #expect(!user.canForwardEmail && user.hasAvatar == true)
        }),
    APICase(
        name: "profile.patch", method: "PATCH", path: "\(settingsPath)/profile",
        body: #"{"name":"Anna B","resetEmail":"","forwardingEmail":"fwd@x.y"}"#,
        response: #"""
        {"user":{"id":"u1","email":"anna@example.com","name":"Anna B","resetEmail":null,"forwardingEmail":"fwd@x.y","canForwardEmail":true}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let user = try await client.settings.updateProfile(ProfileUpdate(name: "Anna B", resetEmail: "", forwardingEmail: "fwd@x.y"))
            #expect(user.name == "Anna B" && user.resetEmail == nil && user.forwardingEmail == "fwd@x.y" && user.hasAvatar == nil)
        }),
    APICase(
        name: "profile.avatar", method: "GET", path: "\(settingsPath)/profile/avatar", response: "PNGDATA", idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.avatar() == Data("PNGDATA".utf8))
        }),
    APICase(
        name: "time-zone.set", method: "PATCH", path: "\(settingsPath)/time-zone", body: #"{"timeZone":"Europe/Berlin"}"#,
        response: #"{"timeZone":"Europe/Berlin"}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.setTimeZone("Europe/Berlin") == "Europe/Berlin")
        }),
    APICase(
        name: "time-zone.clear", method: "PATCH", path: "\(settingsPath)/time-zone", body: #"{"timeZone":null}"#,
        response: #"{"timeZone":null}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.setTimeZone(nil) == nil)
        }),
    APICase(
        name: "compose.get", method: "GET", path: "\(settingsPath)/compose", response: #"{"trackOpensDefault":true,"undoSendSeconds":10}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.compose() == ComposeSettings(trackOpensDefault: true, undoSendSeconds: 10))
        }),
    APICase(
        name: "compose.patch", method: "PATCH", path: "\(settingsPath)/compose", body: #"{"undoSendSeconds":30}"#,
        response: #"{"trackOpensDefault":true,"undoSendSeconds":30}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let compose = try await client.settings.updateCompose(ComposeSettingsUpdate(undoSendSeconds: 30))
            #expect(compose.undoSendSeconds == 30)
        }),
    APICase(
        name: "forwarding.set", method: "PATCH", path: "\(settingsPath)/forwarding", body: #"{"forwardingEmail":"fwd@x.y"}"#,
        response: #"{"forwardingEmail":"fwd@x.y"}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.setForwarding(email: "fwd@x.y") == "fwd@x.y")
        }),
    APICase(
        name: "forwarding.clear", method: "PATCH", path: "\(settingsPath)/forwarding", body: #"{"forwardingEmail":""}"#,
        response: #"{"forwardingEmail":null}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.setForwarding(email: "") == nil)
        }),
    APICase(
        name: "spam.get", method: "GET", path: "\(settingsPath)/spam", response: #"{"enabled":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.spamProtection()) }),
    APICase(
        name: "spam.patch", method: "PATCH", path: "\(settingsPath)/spam", body: #"{"enabled":false}"#, response: #"{"enabled":false}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.setSpamProtection(false) == false) }),
    APICase(
        name: "trash-retention.get", method: "GET", path: "\(settingsPath)/trash-retention", response: #"{"days":30}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.trashRetentionDays() == 30) }),
    APICase(
        name: "trash-retention.patch", method: "PATCH", path: "\(settingsPath)/trash-retention", body: #"{"days":14}"#,
        response: #"{"days":14}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.setTrashRetentionDays(14) == 14) }),
    APICase(
        name: "trash-retention.never", method: "PATCH", path: "\(settingsPath)/trash-retention", body: #"{"days":null}"#,
        response: #"{"days":null}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.setTrashRetentionDays(nil) == nil) }),
    APICase(
        name: "recipient-addresses.get", method: "GET", path: "\(settingsPath)/recipient-addresses", response: #"{"enabled":false}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.recipientAddresses() == false) }),
    APICase(
        name: "recipient-addresses.patch", method: "PATCH", path: "\(settingsPath)/recipient-addresses", body: #"{"enabled":true}"#,
        response: #"{"enabled":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.setRecipientAddresses(true)) }),
    APICase(
        name: "shortcuts.get", method: "GET", path: "\(settingsPath)/shortcuts", response: #"{"enabled":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.shortcuts()) }),
    APICase(
        name: "shortcuts.patch", method: "PATCH", path: "\(settingsPath)/shortcuts", body: #"{"enabled":false}"#,
        response: #"{"enabled":false}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.setShortcuts(false) == false) }),
    APICase(
        name: "remote-content.get", method: "GET", path: "\(settingsPath)/remote-content", query: ["sender": "bob@x.y"],
        response: #"{"mode":"new_sender","senderAllowed":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let setting = try await client.settings.remoteContent(sender: "bob@x.y")
            #expect(setting.mode == .newSender && setting.senderAllowed == true && setting.senders == nil)
        }),
    APICase(
        name: "remote-content.mode only", method: "GET", path: "\(settingsPath)/remote-content", response: #"{"mode":"ask"}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let setting = try await client.settings.remoteContent()
            #expect(setting.mode == .ask && setting.senderAllowed == nil)
        }),
    APICase(
        name: "remote-content.senders", method: "GET", path: "\(settingsPath)/remote-content", query: ["senders": "1"],
        response: #"{"mode":"allow","senders":["a@x.y","b@x.y"]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let setting = try await client.settings.remoteContentSenders()
            #expect(setting.mode == .allow && setting.senders == ["a@x.y", "b@x.y"])
        }),
    APICase(
        name: "remote-content.patch", method: "PATCH", path: "\(settingsPath)/remote-content", body: #"{"mode":"new_sender"}"#,
        response: #"{"mode":"new_sender"}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.settings.setRemoteContentMode(.newSender) == .newSender) }),
    APICase(
        name: "remote-content.allow sender", method: "POST", path: "\(settingsPath)/remote-content", body: #"{"sender":"bob@x.y"}"#,
        response: #"{"senderAllowed":true}"#, idempotent: true,
        run: { try await $0.settings.allowRemoteContent(from: "bob@x.y") }),
    APICase(
        name: "remote-content.forget sender", method: "DELETE", path: "\(settingsPath)/remote-content", body: #"{"sender":"bob@x.y"}"#,
        response: #"{"senderAllowed":false}"#, idempotent: true,
        run: { try await $0.settings.forgetRemoteContent(from: "bob@x.y") }),
    APICase(
        name: "attachment-policy", method: "GET", path: "\(settingsPath)/attachment-policy",
        response: #"{"maxMb":25,"cloudThresholdBytes":3000000}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.attachmentPolicy() == MeProfile.AttachmentPolicy(maxMb: 25, cloudThresholdBytes: 3_000_000))
        }),
]

private let mailboxJSON = #"""
{"mailbox":{"id":"mb1","userId":"u1","domainId":"dom1","localPart":"anna","displayName":"Anna","signature":"<p>Anna</p>",
 "autoReplyEnabled":true,"autoReplySubject":"Out of office","autoReplyBody":"Back soon","useAllDomains":false,"type":"personal",
 "disabled":false,"createdAt":"2026-01-02T03:04:05.000Z","hostname":"example.com","hasAvatar":false,"permission":"full_access",
 "canManageSharing":false,"isPrimary":true}}
"""#

private func checkMailbox(_ mailbox: MailboxSettings) {
    #expect(mailbox.id == "mb1" && mailbox.localPart == "anna" && mailbox.hostname == "example.com" && mailbox.displayName == "Anna")
    #expect(mailbox.signature == "<p>Anna</p>" && mailbox.autoReplyEnabled && mailbox.autoReplyBody == "Back soon")
    #expect(mailbox.type == "personal" && !mailbox.disabled && mailbox.permission == "full_access" && mailbox.isPrimary)
    #expect(mailbox.createdAt == date("2026-01-02T03:04:05.000Z"))
}

private let ruleJSON = #"""
{"id":"rule_1","userId":"u1","domainId":"dom1","scope":"mailbox","name":null,"enabled":true,"pattern":"news","matchField":"email",
 "matchOperator":"contains","matchValue":"news","mailboxId":"mb1","folderId":"fld_1","action":"store","forwardTo":null,"keepCopy":false,
 "rejectReason":null,"priority":2,"lastMatchedAt":null,"matchCount":0,"createdAt":"2026-11-01T10:00:00.000Z"}
"""#

let settingsCases2: [APICase] = [
    APICase(
        name: "devices.list", method: "GET", path: "\(settingsPath)/devices",
        response: #"""
        {"devices":[{"id":"key_1","name":"Anna's iPhone","scopes":["jmap","settings"],"createdAt":"2026-11-01T10:00:00.000Z",
          "lastUsedAt":null,"pushEnabled":true}]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let devices = try await client.settings.devices()
            let device = try #require(devices.first)
            #expect(device.id == "key_1" && device.name == "Anna's iPhone" && device.scopes == ["jmap", "settings"])
            #expect(device.createdAt == date("2026-11-01T10:00:00.000Z") && device.lastUsedAt == nil && device.pushEnabled)
        }),
    APICase(
        name: "devices.revoke", method: "DELETE", path: "\(settingsPath)/devices/key_1", idempotent: true,
        run: { try await $0.settings.revokeDevice(id: "key_1") }),
    APICase(
        name: "mailboxes.get", method: "GET", path: "\(settingsPath)/mailboxes/mb1", response: mailboxJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in checkMailbox(try await client.settings.mailbox(id: "mb1")) }),
    APICase(
        name: "mailboxes.patch", method: "PATCH", path: "\(settingsPath)/mailboxes/mb1",
        body: #"{"displayName":"Anna B","signature":null,"autoReplyEnabled":true,"autoReplySubject":"Away","autoReplyBody":"Back soon"}"#,
        response: mailboxJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let update = MailboxSettingsUpdate(
                displayName: .set("Anna B"), signature: .clear, autoReplyEnabled: true, autoReplySubject: "Away", autoReplyBody: "Back soon")
            checkMailbox(try await client.settings.updateMailbox(id: "mb1", update))
        }),
    APICase(
        name: "mailboxes.patch (only changed fields)", method: "PATCH", path: "\(settingsPath)/mailboxes/mb1",
        body: #"{"signature":"<p>New</p>"}"#, response: mailboxJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            checkMailbox(try await client.settings.updateMailbox(id: "mb1", MailboxSettingsUpdate(signature: .set("<p>New</p>"))))
        }),
    APICase(
        name: "mailboxes.preferences", method: "GET", path: "\(settingsPath)/mailboxes/preferences",
        response: ##"{"mailboxIds":["mb2","mb1"],"colors":{"mb1":"#336699"}}"##, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let preferences = try await client.settings.mailboxPreferences()
            #expect(preferences == MailboxPreferences(mailboxIds: ["mb2", "mb1"], colors: ["mb1": "#336699"]))
        }),
    APICase(
        name: "mailboxes.order", method: "PUT", path: "\(settingsPath)/mailboxes/order", body: #"{"mailboxIds":["mb2","mb1","gone"]}"#,
        response: #"{"mailboxIds":["mb2","mb1"]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.setMailboxOrder(["mb2", "mb1", "gone"]) == ["mb2", "mb1"])
        }),
    APICase(
        name: "mailboxes.colors.set", method: "PUT", path: "\(settingsPath)/mailboxes/colors", body: ##"{"mailboxId":"mb1","color":"#336699"}"##,
        response: ##"{"colors":{"mb1":"#336699"}}"##, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.setMailboxColor(mailboxID: "mb1", color: "#336699") == ["mb1": "#336699"])
        }),
    APICase(
        name: "mailboxes.colors.clear", method: "PUT", path: "\(settingsPath)/mailboxes/colors", body: #"{"mailboxId":"mb1","color":null}"#,
        response: #"{"colors":{}}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.setMailboxColor(mailboxID: "mb1", color: nil).isEmpty)
        }),
    APICase(
        name: "routing-rules.list", method: "GET", path: "\(settingsPath)/routing-rules", query: ["mailboxId": "mb1"],
        response: #"{"rules":[\#(ruleJSON)]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let rule = try #require(try await client.settings.routingRules(mailboxID: "mb1").first)
            #expect(rule.id == "rule_1" && rule.mailboxId == "mb1" && rule.matchField == "email" && rule.matchOperator == "contains")
            #expect(rule.matchValue == "news" && rule.action == "store" && rule.folderId == "fld_1" && rule.forwardTo == nil)
            #expect(!rule.keepCopy && rule.priority == 2 && rule.createdAt == date("2026-11-01T10:00:00.000Z"))
        }),
    APICase(
        name: "routing-rules.create (folder)", method: "POST", path: "\(settingsPath)/routing-rules",
        body: #"{"mailboxId":"mb1","matchField":"title","matchOperator":"exact","matchValue":"Invoice","destination":"folder:fld_1","priority":2}"#,
        response: #"{"id":"rule_9","mailboxId":"mb1","matchField":"title","matchOperator":"exact","matchValue":"Invoice","destination":"folder:fld_1","priority":2}"#,
        idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let input = RoutingRuleInput(
                mailboxID: "mb1", matchField: .title, matchOperator: .exact, matchValue: "Invoice", destination: .folder(id: "fld_1"), priority: 2)
            #expect(try await client.settings.createRoutingRule(input) == "rule_9")
        }),
    APICase(
        name: "routing-rules.create (forward)", method: "POST", path: "\(settingsPath)/routing-rules",
        body: #"{"mailboxId":"mb1","matchField":"email","matchOperator":"contains","matchValue":"boss","destination":"forward","forwardTo":"me@x.y","keepCopy":true,"priority":0}"#,
        response: #"{"id":"rule_10"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let input = RoutingRuleInput(mailboxID: "mb1", matchValue: "boss", destination: .forward(to: "me@x.y", keepCopy: true))
            #expect(try await client.settings.createRoutingRule(input) == "rule_10")
        }),
    APICase(
        name: "routing-rules.create (spam)", method: "POST", path: "\(settingsPath)/routing-rules",
        body: #"{"mailboxId":"mb1","matchField":"email","matchOperator":"contains","matchValue":"junk","destination":"spam","priority":0}"#,
        response: #"{"id":"rule_11"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.settings.createRoutingRule(RoutingRuleInput(mailboxID: "mb1", matchValue: "junk", destination: .spam)) == "rule_11")
        }),
    APICase(
        name: "routing-rules.update", method: "PATCH", path: "\(settingsPath)/routing-rules/rule_1",
        body: #"{"mailboxId":"mb1","matchField":"email","matchOperator":"contains","matchValue":"junk","destination":"trash","priority":1}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            try await client.settings.updateRoutingRule(
                id: "rule_1", RoutingRuleInput(mailboxID: "mb1", matchValue: "junk", destination: .trash, priority: 1))
        }),
    APICase(
        name: "routing-rules.delete", method: "DELETE", path: "\(settingsPath)/routing-rules/rule_1", idempotent: true,
        run: { try await $0.settings.deleteRoutingRule(id: "rule_1") }),
]
