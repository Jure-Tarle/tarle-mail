import Foundation
import Testing
import TMNetworking
import TMServerAPI
@testable import TMFeatures

/// The JSON object of a request body.
func jsonBody(_ request: HTTPRequest?) throws -> [String: Any] {
    guard let body = request?.body, let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
        throw CocoaError(.coderReadCorrupt)
    }
    return object
}

private let noteJSON = #"""
{"id":"note_1","html":"<p>Call back</p>","messageId":null,"authorName":"Anna","authorId":"u1","authorHasAvatar":false,
 "createdAt":"2026-11-21T10:00:00Z","updatedAt":"2026-11-21T11:00:00Z","canEdit":true,"canDelete":true}
"""#

private func followUpJSON(_ id: String) -> String {
    #"{"id":"\#(id)","messageId":"msg_\#(id)","mailboxId":"mb1","subject":"Offer","toAddr":"bob@x.y","sentAt":"2026-11-15T10:00:00.000Z","dueAt":"2026-11-20T10:00:00.000Z"}"#
}

// MARK: Snooze

@MainActor
struct SnoozeRunnerTests {
    @Test func snoozesEveryMessageUntilTheDate() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("POST", "/api/v1/messages/m1/snooze", "{}")
        f.http.json("POST", "/api/v1/messages/m2/snooze", "{}")
        let date = Date(timeIntervalSince1970: 1_796_000_000)

        let failure = await SnoozeRunner.snooze(["m1", "m2"], until: date, session: f.session)

        #expect(failure == nil)
        let body = try jsonBody(f.http.requests("POST", "/api/v1/messages/m2/snooze").first)
        #expect(body["snoozedUntil"] is String)
        #expect(f.http.requests("POST", "/api/v1/messages/m1/snooze").count == 1)
    }

    @Test func aRefusedSnoozeReportsWhyAndStopsThere() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("POST", "/api/v1/messages/m1/snooze", .transport(.notConnectedToInternet))
        f.http.json("POST", "/api/v1/messages/m2/snooze", "{}")

        let failure = await SnoozeRunner.snooze(["m1", "m2"], until: .now, session: f.session)

        #expect(failure == .offline)
        #expect(f.http.requests("POST", "/api/v1/messages/m2/snooze").isEmpty)
    }

    @Test func unsnoozeClearsEachMessageAndReportsAFailure() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("DELETE", "/api/v1/messages/m1/snooze", "{}")
        #expect(await SnoozeRunner.unsnooze(["m1"], session: f.session) == nil)
        #expect(f.http.requests("DELETE", "/api/v1/messages/m1/snooze").count == 1)

        f.http.fail("DELETE", "/api/v1/messages/m2/snooze", .forbidden(body: Data()))
        #expect(await SnoozeRunner.unsnooze(["m2"], session: f.session) == .forbidden)
    }

    @Test func undoSkipsAMessageThatCannotBeRestored() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("DELETE", "/api/v1/messages/m1/snooze", .transport(.timedOut))
        f.http.json("DELETE", "/api/v1/messages/m2/snooze", "{}")

        await SnoozeRunner.undoSnooze(["m1", "m2"], session: f.session)

        #expect(f.http.requests("DELETE", "/api/v1/messages/m2/snooze").count == 1)
    }
}

// MARK: Follow-ups

@MainActor
struct FollowUpTests {
    @Test func theDueRemindersLoadAndShrinkWhenDismissed() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "/api/v1/follow-ups", #"{"followUps":[\#(followUpJSON("1")),\#(followUpJSON("2"))]}"#)
        f.http.json("PATCH", "/api/v1/follow-ups/1", "{}")
        let model = DueFollowUpsModel(session: f.session)
        await model.load()
        #expect(model.items.map(\.id) == ["1", "2"] && model.failure == nil)

        let failure = await model.dismiss(model.items[0])

        #expect(failure == nil && model.items.map(\.id) == ["2"])
        #expect(try jsonBody(f.http.requests("PATCH", "/api/v1/follow-ups/1").first)["action"] as? String == "dismiss")
    }

    @Test func remindMeAgainSendsTheDaysAndRemovesTheRow() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "/api/v1/follow-ups", #"{"followUps":[\#(followUpJSON("1"))]}"#)
        f.http.json("PATCH", "/api/v1/follow-ups/1", "{}")
        let model = DueFollowUpsModel(session: f.session)
        await model.load()

        #expect(await model.snooze(model.items[0], days: 3) == nil)

        let body = try jsonBody(f.http.requests("PATCH", "/api/v1/follow-ups/1").first)
        #expect(body["action"] as? String == "snooze" && body["days"] as? Int == 3)
        #expect(model.items.isEmpty)
    }

    @Test func aFailedDismissKeepsTheRowAndSaysWhy() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("GET", "/api/v1/follow-ups", #"{"followUps":[\#(followUpJSON("1"))]}"#)
        f.http.fail("PATCH", "/api/v1/follow-ups/1", .transport(.notConnectedToInternet))
        let model = DueFollowUpsModel(session: f.session)
        await model.load()

        #expect(await model.dismiss(model.items[0]) == .offline)
        #expect(model.items.count == 1)
    }

    @Test func loadingFailsQuietlyIntoAFailureStateAndSkipsKeysWithoutExtras() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("GET", "/api/v1/follow-ups", .transport(.notConnectedToInternet))
        let model = DueFollowUpsModel(session: f.session)
        await model.load()
        #expect(model.failure == .offline && model.items.isEmpty)

        let plain = try await Fixture.make(scopes: ["jmap"], profile: profileJSON(scopes: ["jmap"]))
        let skipped = DueFollowUpsModel(session: plain.session)
        await skipped.load()
        #expect(skipped.failure == nil && plain.http.requests("GET", "/api/v1/follow-ups").isEmpty)
    }

    @Test func aChoiceArmsTheReminderForItsDays() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("POST", "/api/v1/messages/msg_5/follow-up", #"{"followUp":{"id":"fu_1","status":"pending","dueAt":"2026-11-29T10:00:00.000Z"}}"#)

        #expect(await FollowUpChoice.oneWeek.arm(messageID: "msg_5", session: f.session) == nil)
        #expect(try jsonBody(f.http.requests("POST", "/api/v1/messages/msg_5/follow-up").first)["days"] as? Int == 7)

        f.http.fail("POST", "/api/v1/messages/msg_6/follow-up", .transport(.notConnectedToInternet))
        #expect(await FollowUpChoice.tomorrow.arm(messageID: "msg_6", session: f.session) == .offline)
        #expect(FollowUpChoice.allCases.map(\.rawValue) == [1, 3, 7, 14])
    }
}

// MARK: Notes

@MainActor
struct NotesModelTests {
    @Test func plainTextBecomesEscapedHTML() {
        #expect(NotesModel.html(fromPlain: "  a<b>&c\nd  ") == "<p>a&lt;b&gt;&amp;c<br>d</p>")
        #expect(NotesModel.html(fromPlain: "Tom & Jerry") == "<p>Tom &amp; Jerry</p>")
    }

    @Test func serverHTMLIsSanitizedBeforeItIsShown() throws {
        var note = try decode(ConversationNote.self, noteJSON)
        note.html = #"<p>Hi</p><script>alert(1)</script><img src="x" onerror="alert(2)">"#
        let html = NotesModel.displayHTML(of: note)
        #expect(html.contains("Hi"))
        #expect(!html.contains("script") && !html.contains("alert") && !html.contains("onerror"))
    }

    @Test func loadAddUpdateAndDelete() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let path = "/api/v1/messages/msg_1/notes"
        f.http.json("GET", path, #"{"notes":[\#(noteJSON)]}"#)
        f.http.json("POST", path, #"{"note":\#(noteJSON.replacing("note_1", with: "note_2"))}"#, status: 201)
        f.http.json("PATCH", "\(path)/note_1", #"{"note":\#(noteJSON.replacing("Call back", with: "Changed"))}"#)
        f.http.json("DELETE", "\(path)/note_2", "{}")
        let model = NotesModel(session: f.session, messageID: "msg_1")
        #expect(model.state == .loading)

        await model.load()
        #expect(model.state == .loaded && model.notes.map(\.id) == ["note_1"])

        #expect(await model.add(text: "New & <b>"))
        #expect(model.notes.map(\.id) == ["note_1", "note_2"])
        #expect(try jsonBody(f.http.requests("POST", path).first)["html"] as? String == "<p>New &amp; &lt;b&gt;</p>")

        #expect(await model.update(model.notes[0], text: "Changed"))
        #expect(model.notes[0].html == "<p>Changed</p>")
        #expect(try jsonBody(f.http.requests("PATCH", "\(path)/note_1").first)["html"] as? String == "<p>Changed</p>")

        await model.delete(model.notes[1])
        #expect(model.notes.map(\.id) == ["note_1"] && model.actionFailure == nil)
    }

    @Test func aFailedLoadIsAStateAndAFailedChangeIsAnActionFailure() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let path = "/api/v1/messages/msg_1/notes"
        f.http.fail("GET", path, .transport(.notConnectedToInternet))
        let model = NotesModel(session: f.session, messageID: "msg_1")
        await model.load()
        #expect(model.state == .failed(.offline))

        f.http.json("GET", path, #"{"notes":[\#(noteJSON)]}"#)
        await model.load()
        #expect(model.state == .loaded)

        // A later failed refresh does not throw the notes away.
        f.http.fail("GET", path, .transport(.notConnectedToInternet))
        await model.load()
        #expect(model.state == .loaded && model.notes.count == 1)

        f.http.fail("POST", path, .transport(.notConnectedToInternet))
        #expect(await !model.add(text: "x"))
        #expect(model.actionFailure == .offline)
        model.dismissActionFailure()
        #expect(model.actionFailure == nil)
    }

    @Test func forbiddenNotesAreAForbiddenState() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("GET", "/api/v1/messages/msg_1/notes", .forbidden(body: Data()))
        let model = NotesModel(session: f.session, messageID: "msg_1")
        await model.load()
        #expect(model.state == .failed(.forbidden))
    }
}

// MARK: Sender info

@MainActor
struct SenderInfoTests {
    private func verdict(_ spf: String?, _ dkim: String?, _ dmarc: String?) throws -> SenderVerdict {
        func member(_ name: String, _ status: String?) -> String {
            let value = status.map { "{\"status\":\"\($0)\"}" } ?? "null"
            return "\"\(name)\":\(value)"
        }
        let json = "{\(member("spf", spf)),\(member("dkim", dkim)),\(member("dmarc", dmarc))}"
        return SenderVerdict(try decode(MessageAuthentication.self, json))
    }

    @Test func theVerdictTable() throws {
        #expect(try verdict("PASS", "PASS", "PASS") == .verified)
        #expect(try verdict("pass", "Pass", "PASS") == .verified)
        #expect(try verdict("PASS", "PASS", nil) == .partial)
        #expect(try verdict("PASS", nil, nil) == .partial)
        #expect(try verdict("PASS", "PASS", "NEUTRAL") == .partial)
        #expect(try verdict("PASS", "PASS", "FAIL") == .failed)
        #expect(try verdict("SOFTFAIL", nil, nil) == .failed)
        #expect(try verdict(nil, "PERMERROR", "PASS") == .failed)
        #expect(try verdict(nil, nil, "TEMPERROR") == .failed)
        #expect(try verdict(nil, nil, nil) == .unknown)
    }

    @Test func theToneFollowsTheVerdict() {
        #expect(SenderVerdict.verified.tone == .good)
        #expect(SenderVerdict.partial.tone == .caution && SenderVerdict.unknown.tone == .caution)
        #expect(SenderVerdict.failed.tone == .bad)
    }

    @Test func loadsTheChecksTheLogoAndTheOpens() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let base = "/api/v1/messages/msg_1"
        f.http.json("GET", "\(base)/authentication", #"{"available":true,"spf":{"status":"PASS"},"dkim":{"status":"PASS"},"dmarc":{"status":"PASS"}}"#)
        f.http.json("GET", "\(base)/bimi-logo", "<svg/>")
        f.http.json(
            "GET", "\(base)/opens",
            #"{"tracking":{"openCount":2,"firstOpenedAt":null,"lastOpenedAt":null,"onlyAutomated":true,"opens":[]}}"#)
        let model = SenderInfoModel(session: f.session, messageID: "msg_1")
        #expect(model.state == .loading)

        await model.load()

        #expect(model.state == .loaded)
        guard case .available(let authentication)? = model.authentication else {
            Issue.record("expected available checks")
            return
        }
        #expect(SenderVerdict(authentication) == .verified)
        #expect(model.logo == Data("<svg/>".utf8) && model.tracking?.openCount == 2 && model.tracking?.onlyAutomated == true)
    }

    @Test func aMissingLogoOrOpensDoesNotFailTheSheet() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let base = "/api/v1/messages/msg_1"
        f.http.json("GET", "\(base)/authentication", #"{"available":false,"reason":"outbound"}"#)
        f.http.fail("GET", "\(base)/bimi-logo", .notFound(body: Data()))
        f.http.fail("GET", "\(base)/opens", .transport(.notConnectedToInternet))
        let model = SenderInfoModel(session: f.session, messageID: "msg_1")

        await model.load()

        #expect(model.state == .loaded && model.authentication == .unavailable(reason: "outbound"))
        #expect(model.logo == nil && model.tracking == nil)
    }

    @Test func aFailedCheckFailsTheSheet() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("GET", "/api/v1/messages/msg_1/authentication", .transport(.notConnectedToInternet))
        let model = SenderInfoModel(session: f.session, messageID: "msg_1")
        await model.load()
        #expect(model.state == .failed(.offline))
    }
}

// MARK: Unsubscribe

@MainActor
struct UnsubscribeModelTests {
    private let path = "/api/v1/messages/msg_1/unsubscribe"

    @Test func thePreviewComesBeforeTheConfirmation() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.on("POST", path) { request in
            let body = try jsonBody(request)
            if body["previewOnly"] as? Bool == true {
                return HTTPResponse(status: 200, headers: [:], body: Data(#"{"ok":true,"preview":{"sender":"news@example.com","count":12}}"#.utf8))
            }
            return HTTPResponse(status: 200, headers: [:], body: Data(#"{"ok":true,"method":"one-click","trashedCount":12}"#.utf8))
        }
        let model = UnsubscribeModel(session: f.session, messageID: "msg_1")
        #expect(model.availability == .checking)

        await model.check()
        #expect(model.availability == .available(sender: "news@example.com", count: 12))
        // The preview changes nothing on the server: it only asked.
        #expect(f.http.requests("POST", path).count == 1)

        let outcome = await model.unsubscribe(andTrash: true)

        #expect(outcome == .done(trashed: 12) && !model.isWorking)
        #expect(model.availability == .unavailable)
        #expect(try jsonBody(f.http.requests("POST", path).last)["action"] as? String == "unsubscribe_and_trash")
    }

    @Test func plainUnsubscribeSendsTheMatchingAction() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("POST", path, #"{"ok":true,"method":"mailto"}"#)
        let model = UnsubscribeModel(session: f.session, messageID: "msg_1")
        #expect(await model.unsubscribe(andTrash: false) == .done(trashed: 0))
        #expect(try jsonBody(f.http.requests("POST", path).first)["action"] as? String == "unsubscribe")
    }

    @Test func aLinkMethodOpensThePageOnlyForWebLinks() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        let model = UnsubscribeModel(session: f.session, messageID: "msg_1")

        f.http.json("POST", path, #"{"ok":true,"method":"link","url":"https://news.example/unsub?id=1"}"#)
        #expect(await model.unsubscribe(andTrash: false) == .openPage(URL(string: "https://news.example/unsub?id=1")!))

        f.http.json("POST", path, #"{"ok":true,"method":"link","url":"javascript:alert(1)"}"#)
        #expect(await model.unsubscribe(andTrash: false) == .done(trashed: 0))
    }

    @Test func nothingToUnsubscribeFromHidesTheButton() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.json("POST", path, #"{"ok":false}"#)
        let model = UnsubscribeModel(session: f.session, messageID: "msg_1")
        await model.check()
        #expect(model.availability == .unavailable)

        f.http.fail("POST", path, .transport(.notConnectedToInternet))
        let failing = UnsubscribeModel(session: f.session, messageID: "msg_1")
        await failing.check()
        #expect(failing.availability == .unavailable)
    }

    @Test func aFailedUnsubscribeIsReported() async throws {
        let f = try await Fixture.make(profile: profileJSON())
        f.http.fail("POST", path, .transport(.notConnectedToInternet))
        let model = UnsubscribeModel(session: f.session, messageID: "msg_1")
        #expect(await model.unsubscribe(andTrash: false) == .failed(.offline))
        #expect(!model.isWorking)
    }
}

/// Wire types have no public initialisers; the tests build them from JSON with plain ISO dates.
func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(type, from: Data(json.utf8))
}
