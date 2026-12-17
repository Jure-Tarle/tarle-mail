import Foundation
import Testing
import TMNetworking
import TMServerAPI
@testable import TMFeatures

private let settings = "/api/v1/settings"

private func mailboxJSON(signature: String? = "<p>Anna</p>", autoReply: Bool = false, subject: String = "", body: String = "") -> String {
    let signatureValue = signature.map { "\"\($0)\"" } ?? "null"
    return """
        {"mailbox":{"id":"mb1","userId":"u1","domainId":"d1","localPart":"anna","displayName":"Anna","signature":\(signatureValue),
         "autoReplyEnabled":\(autoReply),"autoReplySubject":"\(subject)","autoReplyBody":"\(body)","useAllDomains":false,"type":"personal",
         "disabled":false,"hasAvatar":false,"createdAt":"2026-01-02T03:04:05Z","hostname":"example.com","permission":"full_access",
         "canManageSharing":false,"isPrimary":true}}
        """
}

private func ruleJSON(_ id: String, priority: Int) -> String {
    """
    {"id":"\(id)","mailboxId":"mb1","matchField":"email","matchOperator":"contains","matchValue":"news","action":"spam",
     "folderId":null,"forwardTo":null,"keepCopy":false,"priority":\(priority),"createdAt":"2026-11-01T10:00:00Z"}
    """
}

private func templateJSON(_ id: String, title: String) -> String {
    #"{"id":"\#(id)","subject":"\#(title)","htmlBody":"<p>Hi</p>","textBody":"Hi"}"#
}

// MARK: Loadable

@MainActor
struct LoadableTests {
    private struct Boom: Error {}

    @Test func loadsTheValue() async {
        let model = Loadable { 42 }
        #expect(model.state == .loading && model.value == nil)
        await model.load()
        #expect(model.state == .loaded && model.value == 42)
    }

    @Test func aFirstLoadFailureIsAState() async {
        let model = Loadable<Int> { throw LoadFailure.offline }
        await model.load()
        #expect(model.state == .failed(.offline) && model.value == nil && model.saveFailure == nil)
    }

    @Test func aLaterLoadFailureKeepsTheValueAndReportsLikeASaveFailure() async {
        let attempts = Counter()
        let model = Loadable<Int> {
            attempts.increment()
            if attempts.value > 1 { throw LoadFailure.offline }
            return 1
        }
        await model.load()
        await model.load()
        #expect(model.state == .loaded && model.value == 1 && model.saveFailure == .offline)
        model.dismissSaveFailure()
        #expect(model.saveFailure == nil)
    }

    @Test func savingKeepsTheAnswerOfTheServer() async {
        let model = Loadable { 1 }
        await model.load()
        let saved = await model.save { 2 }
        #expect(saved && model.value == 2 && model.saveFailure == nil && !model.isSaving)
    }

    @Test func aFailedSaveKeepsTheOldValueAndSaysWhy() async {
        let model = Loadable { 1 }
        await model.load()
        let saved = await model.save { throw LoadFailure.forbidden }
        #expect(!saved && model.value == 1 && model.saveFailure == .forbidden && !model.isSaving)

        // The next save starts clean.
        #expect(await model.save { 3 } && model.saveFailure == nil)
    }

    @Test func otherErrorsBecomeLoadFailures() async {
        let model = Loadable<Int> { throw Boom() }
        await model.load()
        guard case .failed = model.state else {
            Issue.record("expected a failed state, got \(model.state)")
            return
        }
    }

    @Test func offlineIsItsOwnState() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("GET", "\(settings)/spam", .transport(.notConnectedToInternet))
        let model = SpamSettingsModel(session: f.session)
        await model.loadable.load()
        #expect(model.loadable.state == .failed(.offline))
    }

    @Test func aKeyWithoutTheSettingsScopeIsForbidden() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("GET", "\(settings)/spam", .forbidden(body: Data()))
        let model = SpamSettingsModel(session: f.session)
        await model.loadable.load()
        #expect(model.loadable.state == .failed(.forbidden))
    }
}

// MARK: Account settings

@MainActor
struct AccountSettingsModelsTests {
    @Test func theTimeZoneLoadsFromTheProfileAndSaves() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "/api/v1/me", profileJSON().replacing("\"timeZone\":null", with: "\"timeZone\":\"Europe/Zagreb\""))
        f.http.json("PATCH", "\(settings)/time-zone", #"{"timeZone":"Europe/Berlin"}"#)
        let model = TimeZoneSettingsModel(session: f.session)

        await model.loadable.load()
        #expect(model.loadable.value == TimeZoneChoice(identifier: "Europe/Zagreb"))

        #expect(await model.set("Europe/Berlin"))
        #expect(model.loadable.value == TimeZoneChoice(identifier: "Europe/Berlin"))
        #expect(try jsonBody(f.http.requests("PATCH", "\(settings)/time-zone").first)["timeZone"] as? String == "Europe/Berlin")

        f.http.json("PATCH", "\(settings)/time-zone", #"{"timeZone":null}"#)
        #expect(await model.set(nil))
        #expect(model.loadable.value == TimeZoneChoice(identifier: nil))
        #expect(try jsonBody(f.http.requests("PATCH", "\(settings)/time-zone").last)["timeZone"] is NSNull)
    }

    @Test func composeSavesEachFieldAlone() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/compose", #"{"trackOpensDefault":false,"undoSendSeconds":10}"#)
        f.http.json("PATCH", "\(settings)/compose", #"{"trackOpensDefault":false,"undoSendSeconds":30}"#)
        let model = ComposeSettingsModel(session: f.session)
        await model.loadable.load()
        #expect(model.loadable.value == ComposeSettings(trackOpensDefault: false, undoSendSeconds: 10))

        #expect(await model.setUndoSend(seconds: 30))
        #expect(model.loadable.value?.undoSendSeconds == 30)
        let first = try jsonBody(f.http.requests("PATCH", "\(settings)/compose").first)
        #expect(first["undoSendSeconds"] as? Int == 30 && first["trackOpensDefault"] == nil)

        f.http.json("PATCH", "\(settings)/compose", #"{"trackOpensDefault":true,"undoSendSeconds":30}"#)
        #expect(await model.setTrackOpensDefault(true))
        #expect(model.loadable.value == ComposeSettings(trackOpensDefault: true, undoSendSeconds: 30))
        let second = try jsonBody(f.http.requests("PATCH", "\(settings)/compose").last)
        #expect(second["trackOpensDefault"] as? Bool == true && second["undoSendSeconds"] == nil)
    }

    @Test func aFailedComposeSaveKeepsTheValueAndSaysWhy() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/compose", #"{"trackOpensDefault":false,"undoSendSeconds":10}"#)
        f.http.fail("PATCH", "\(settings)/compose", .transport(.notConnectedToInternet))
        let model = ComposeSettingsModel(session: f.session)
        await model.loadable.load()

        #expect(await !model.setUndoSend(seconds: 0))
        #expect(model.loadable.value?.undoSendSeconds == 10 && model.loadable.saveFailure == .offline)
    }

    @Test func forwardingTrimsTheAddressAndKeepsTheRestOfTheProfile() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json(
            "GET", "\(settings)/profile",
            #"{"user":{"id":"u1","email":"jure@example.com","name":"Jure","forwardingEmail":null,"canForwardEmail":true}}"#)
        f.http.json("PATCH", "\(settings)/forwarding", #"{"forwardingEmail":"fwd@example.com"}"#)
        let model = ForwardingSettingsModel(session: f.session)
        #expect(await !model.save(address: "x@example.com"), "nothing to save before the profile is there")
        await model.loadable.load()

        #expect(await model.save(address: "  fwd@example.com "))

        #expect(model.loadable.value?.forwardingEmail == "fwd@example.com" && model.loadable.value?.name == "Jure")
        #expect(try jsonBody(f.http.requests("PATCH", "\(settings)/forwarding").first)["forwardingEmail"] as? String == "fwd@example.com")

        f.http.json("PATCH", "\(settings)/forwarding", #"{"forwardingEmail":null}"#)
        #expect(await model.save(address: ""))
        #expect(model.loadable.value?.forwardingEmail == nil)
        #expect(try jsonBody(f.http.requests("PATCH", "\(settings)/forwarding").last)["forwardingEmail"] as? String == "")
    }

    @Test func aLicenceThatDoesNotForwardIsForbidden() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/profile", #"{"user":{"id":"u1","email":"jure@example.com","name":"Jure","canForwardEmail":false}}"#)
        f.http.fail("PATCH", "\(settings)/forwarding", .forbidden(body: Data()))
        let model = ForwardingSettingsModel(session: f.session)
        await model.loadable.load()
        #expect(model.loadable.value?.canForwardEmail == false)
        #expect(await !model.save(address: "fwd@example.com") && model.loadable.saveFailure == .forbidden)
    }

    @Test func spamProtectionSaves() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/spam", #"{"enabled":true}"#)
        f.http.json("PATCH", "\(settings)/spam", #"{"enabled":false}"#)
        let model = SpamSettingsModel(session: f.session)
        await model.loadable.load()
        #expect(model.loadable.value == true)

        #expect(await model.set(false))
        #expect(model.loadable.value == false)
        #expect(try jsonBody(f.http.requests("PATCH", "\(settings)/spam").first)["enabled"] as? Bool == false)
    }

    @Test func trashRetentionSavesDaysAndNever() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/trash-retention", #"{"days":30}"#)
        f.http.json("PATCH", "\(settings)/trash-retention", #"{"days":14}"#)
        let model = TrashSettingsModel(session: f.session)
        await model.loadable.load()
        #expect(model.loadable.value == TrashRetention(days: 30))

        #expect(await model.set(days: 14))
        #expect(model.loadable.value == TrashRetention(days: 14))
        #expect(try jsonBody(f.http.requests("PATCH", "\(settings)/trash-retention").first)["days"] as? Int == 14)

        f.http.json("PATCH", "\(settings)/trash-retention", #"{"days":null}"#)
        #expect(await model.set(days: nil))
        #expect(model.loadable.value == TrashRetention(days: nil))
        #expect(try jsonBody(f.http.requests("PATCH", "\(settings)/trash-retention").last)["days"] is NSNull)
    }

    @Test func remoteContentChangesTheModeAndForgetsSenders() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/remote-content", #"{"mode":"ask","senders":["a@x.y","b@x.y"]}"#)
        f.http.json("PATCH", "\(settings)/remote-content", #"{"mode":"new_sender"}"#)
        f.http.json("DELETE", "\(settings)/remote-content", #"{"senderAllowed":false}"#)
        let model = RemoteContentSettingsModel(session: f.session)
        await model.loadable.load()
        #expect(model.loadable.value == RemoteContentState(mode: .ask, senders: ["a@x.y", "b@x.y"]))

        #expect(await model.setMode(.newSender))
        #expect(model.loadable.value == RemoteContentState(mode: .newSender, senders: ["a@x.y", "b@x.y"]))

        #expect(await model.forget("a@x.y"))
        #expect(model.loadable.value == RemoteContentState(mode: .newSender, senders: ["b@x.y"]))
        #expect(try jsonBody(f.http.requests("DELETE", "\(settings)/remote-content").first)["sender"] as? String == "a@x.y")
    }

    @Test func aMissingSendersListIsEmpty() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/remote-content", #"{"mode":"allow"}"#)
        let model = RemoteContentSettingsModel(session: f.session)
        await model.loadable.load()
        #expect(model.loadable.value == RemoteContentState(mode: .allow, senders: []))
    }

    @Test func revokingADeviceReloadsTheList() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        func devices(_ ids: String...) -> String {
            let rows = ids.map {
                #"{"id":"\#($0)","name":"Phone \#($0)","scopes":["jmap"],"createdAt":"2026-11-01T10:00:00Z","lastUsedAt":null,"pushEnabled":true}"#
            }
            return #"{"devices":[\#(rows.joined(separator: ","))]}"#
        }
        f.http.json("GET", "\(settings)/devices", devices("k1", "k2"))
        f.http.json("DELETE", "\(settings)/devices/k1", "{}")
        let model = DevicesSettingsModel(session: f.session)
        await model.loadable.load()
        let first = try #require(model.loadable.value?.first)
        #expect(model.loadable.value?.map(\.id) == ["k1", "k2"])

        f.http.json("GET", "\(settings)/devices", devices("k2"))
        #expect(await model.revoke(first))

        #expect(model.loadable.value?.map(\.id) == ["k2"])
        #expect(f.http.requests("DELETE", "\(settings)/devices/k1").count == 1)
    }
}

// MARK: Mailbox settings

@MainActor
struct MailboxSettingsModelsTests {
    @Test func theSignatureSavesAndAnEmptyOneClearsIt() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/mailboxes/mb1", mailboxJSON())
        f.http.json("PATCH", "\(settings)/mailboxes/mb1", mailboxJSON(signature: "<p>New</p>"))
        let model = MailboxSettingsModel(session: f.session, mailboxID: "mb1")
        await model.loadable.load()
        #expect(model.loadable.value?.signature == "<p>Anna</p>")

        #expect(await model.saveSignature(html: "<p>New</p>"))
        #expect(model.loadable.value?.signature == "<p>New</p>")
        let set = try jsonBody(f.http.requests("PATCH", "\(settings)/mailboxes/mb1").first)
        #expect(set["signature"] as? String == "<p>New</p>" && set["autoReplyEnabled"] == nil)

        f.http.json("PATCH", "\(settings)/mailboxes/mb1", mailboxJSON(signature: nil))
        #expect(await model.saveSignature(html: ""))
        #expect(model.loadable.value?.signature == nil)
        #expect(try jsonBody(f.http.requests("PATCH", "\(settings)/mailboxes/mb1").last)["signature"] is NSNull)
    }

    @Test func theAutoReplySavesItsThreeFieldsAndNotTheSignature() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/mailboxes/mb1", mailboxJSON())
        f.http.json("PATCH", "\(settings)/mailboxes/mb1", mailboxJSON(autoReply: true, subject: "Away", body: "Back soon"))
        let model = MailboxSettingsModel(session: f.session, mailboxID: "mb1")
        await model.loadable.load()

        #expect(await model.saveAutoReply(enabled: true, subject: "Away", message: "Back soon"))

        let value = try #require(model.loadable.value)
        #expect(value.autoReplyEnabled && value.autoReplySubject == "Away" && value.autoReplyBody == "Back soon")
        let body = try jsonBody(f.http.requests("PATCH", "\(settings)/mailboxes/mb1").first)
        #expect(body["autoReplyEnabled"] as? Bool == true && body["autoReplySubject"] as? String == "Away")
        #expect(body["autoReplyBody"] as? String == "Back soon" && body["signature"] == nil)
    }

    @Test func aMailboxTheUserCannotManageFailsTheSave() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "\(settings)/mailboxes/mb2", mailboxJSON())
        f.http.fail("PATCH", "\(settings)/mailboxes/mb2", .notFound(body: Data()))
        let model = MailboxSettingsModel(session: f.session, mailboxID: "mb2")
        await model.loadable.load()

        #expect(await !model.saveSignature(html: "<p>x</p>"))
        #expect(model.loadable.saveFailure == .notFound && model.loadable.value?.signature == "<p>Anna</p>")
    }

    @Test func mailboxInfoReadsThePermission() async throws {
        let f = try await Fixture.make(profile: profileJSON(sharedPermission: "read_only"))
        let mailboxes = try #require(f.session.profile?.mailboxes)
        let infos = mailboxes.map(MailboxInfo.init)
        #expect(infos.map(\.id) == ["mb1", "mb2"])
        #expect(infos.map(\.canManage) == [true, false])
        #expect(infos.map(\.name) == ["jure@example.com", "Team"])
    }
}

@MainActor
struct RoutingRulesModelTests {
    private let path = "\(settings)/routing-rules"

    @Test func creatingARuleReloadsTheList() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", path, #"{"rules":[\#(ruleJSON("r1", priority: 0))]}"#)
        f.http.json("POST", path, #"{"id":"r2"}"#, status: 201)
        let model = RoutingRulesModel(session: f.session, mailboxID: "mb1")
        await model.loadable.load()
        #expect(model.loadable.value?.map(\.id) == ["r1"])

        f.http.json("GET", path, #"{"rules":[\#(ruleJSON("r1", priority: 0)),\#(ruleJSON("r2", priority: 1))]}"#)
        let input = RoutingRuleInput(mailboxID: "mb1", matchValue: "boss", destination: .forward(to: "me@x.y", keepCopy: true), priority: 1)
        #expect(await model.save(input, replacing: nil))

        #expect(model.loadable.value?.map(\.id) == ["r1", "r2"])
        let body = try jsonBody(f.http.requests("POST", path).first)
        #expect(body["destination"] as? String == "forward" && body["forwardTo"] as? String == "me@x.y" && body["priority"] as? Int == 1)
        #expect(f.http.requests("GET", path).first?.url.query?.contains("mailboxId=mb1") == true)
    }

    @Test func editingARulePatchesItsId() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", path, #"{"rules":[\#(ruleJSON("r1", priority: 0))]}"#)
        f.http.json("PATCH", "\(path)/r1", "{}")
        let model = RoutingRulesModel(session: f.session, mailboxID: "mb1")
        await model.loadable.load()
        let existing = try #require(model.loadable.value?.first)

        let input = RoutingRuleInput(mailboxID: "mb1", matchValue: "junk", destination: .trash, priority: 0)
        #expect(await model.save(input, replacing: existing))

        #expect(try jsonBody(f.http.requests("PATCH", "\(path)/r1").first)["destination"] as? String == "trash")
        #expect(f.http.requests("POST", path).isEmpty)
    }

    @Test func deletingARuleReloadsTheList() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", path, #"{"rules":[\#(ruleJSON("r1", priority: 0))]}"#)
        f.http.json("DELETE", "\(path)/r1", "{}")
        let model = RoutingRulesModel(session: f.session, mailboxID: "mb1")
        await model.loadable.load()
        let rule = try #require(model.loadable.value?.first)

        f.http.json("GET", path, #"{"rules":[]}"#)
        #expect(await model.delete(rule))

        #expect(model.loadable.value?.isEmpty == true)
    }

    @Test func aRefusedRuleKeepsTheListAndSaysWhy() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", path, #"{"rules":[\#(ruleJSON("r1", priority: 0))]}"#)
        f.http.fail("POST", path, .client(status: 400, body: Data(#"{"error":"Forwarding by content is not possible."}"#.utf8)))
        let model = RoutingRulesModel(session: f.session, mailboxID: "mb1")
        await model.loadable.load()

        let input = RoutingRuleInput(mailboxID: "mb1", matchField: .content, matchValue: "x", destination: .forward(to: "me@x.y", keepCopy: false))
        #expect(await !model.save(input, replacing: nil))
        #expect(model.loadable.value?.count == 1 && model.loadable.saveFailure != nil)
    }
}

// MARK: Templates

@MainActor
struct TemplatesModelTests {
    private let path = "/api/v1/templates"

    @Test func newTemplatesGoToThePrimaryMailbox() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", path, #"{"templates":[\#(templateJSON("t1", title: "Greeting"))]}"#)
        f.http.json("POST", path, #"{"template":\#(templateJSON("t2", title: "Thanks"))}"#, status: 201)
        let model = TemplatesModel(session: f.session)
        await model.loadable.load()
        #expect(model.loadable.value?.map(\.id) == ["t1"] && model.home?.id == "mb1")

        f.http.json("GET", path, #"{"templates":[\#(templateJSON("t1", title: "Greeting")),\#(templateJSON("t2", title: "Thanks"))]}"#)
        #expect(await model.create(title: "Thanks", html: "<p>Thanks</p>", text: "Thanks"))

        #expect(model.loadable.value?.map(\.id) == ["t1", "t2"])
        let body = try jsonBody(f.http.requests("POST", path).first)
        #expect(body["mailboxId"] as? String == "mb1" && body["from"] as? String == jureAddress)
        #expect(body["title"] as? String == "Thanks" && body["html"] as? String == "<p>Thanks</p>" && body["text"] as? String == "Thanks")
    }

    @Test func withoutAProfileCreatingIsForbidden() async throws {
        let f = try await Fixture.make()
        f.http.json("GET", path, #"{"templates":[]}"#)
        let model = TemplatesModel(session: f.session)
        await model.loadable.load()
        #expect(model.home == nil)

        #expect(await !model.create(title: "T", html: "<p>x</p>", text: "x"))
        #expect(model.loadable.saveFailure == .forbidden && f.http.requests("POST", path).isEmpty)
    }

    @Test func updatingAndDeletingReloadTheList() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", path, #"{"templates":[\#(templateJSON("t1", title: "Greeting"))]}"#)
        f.http.json("PATCH", "\(path)/t1", #"{"template":\#(templateJSON("t1", title: "Hello"))}"#)
        f.http.json("DELETE", "\(path)/t1", "{}")
        let model = TemplatesModel(session: f.session)
        await model.loadable.load()
        let template = try #require(model.loadable.value?.first)

        f.http.json("GET", path, #"{"templates":[\#(templateJSON("t1", title: "Hello"))]}"#)
        #expect(await model.update(template, title: "Hello", html: "<p>Hi</p>", text: "Hi"))
        #expect(model.loadable.value?.first?.subject == "Hello")
        #expect(try jsonBody(f.http.requests("PATCH", "\(path)/t1").first)["title"] as? String == "Hello")

        f.http.json("GET", path, #"{"templates":[]}"#)
        #expect(await model.delete(template))
        #expect(model.loadable.value?.isEmpty == true)
    }
}
