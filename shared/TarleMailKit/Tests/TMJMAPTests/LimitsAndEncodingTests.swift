import Foundation
import Testing
import TMModel
@testable import TMJMAP

/// Echoes a plausible response for each call of a request, like a server that accepts everything.
private func answer(_ calls: [JMAPInvocation]) -> [JMAPInvocation] {
    calls.map { call in
        let ids = call.arguments["ids"]?.arrayValue?.compactMap(\.stringValue) ?? []
        switch call.name {
        case "Email/get":
            let list = ids.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
            return Fixtures.invocation(call.name, #"{"accountId":"usr_1","state":"s1","list":[\#(list)],"notFound":[]}"#, call.callId)
        case "Email/query":
            let position = call.arguments["position"]?.intValue ?? 0
            let limit = call.arguments["limit"]?.intValue ?? 250
            let all = Array(position..<min(position + limit, 600))
            let list = all.map { #""m\#($0)""# }.joined(separator: ",")
            return Fixtures.invocation(call.name, #"{"accountId":"usr_1","queryState":"q","canCalculateChanges":false,"position":\#(position),"ids":[\#(list)],"total":600}"#, call.callId)
        case "Email/set":
            let destroyed = call.arguments["destroy"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let created = call.arguments["create"]?.objectValue?.keys.map { #""\#($0)":{"id":"new-\#($0)"}"# }.joined(separator: ",") ?? ""
            return Fixtures.invocation(
                call.name,
                #"{"accountId":"usr_1","oldState":"o","newState":"n","created":{\#(created)},"updated":{},"destroyed":\#(JSONValue.strings(destroyed).json),"notCreated":{},"notUpdated":{},"notDestroyed":{}}"#,
                call.callId
            )
        default:
            return Fixtures.invocation(call.name, #"{"accountId":"usr_1","state":"s","list":[],"notFound":[]}"#, call.callId)
        }
    }
}

private extension JSONValue {
    var json: String { String(decoding: try! JSONEncoder().encode(self), as: UTF8.self) }
}

/// AC3: requests and calls are split at the server limits.
@Suite struct LimitTests {
    @Test func fortyCallsBecomeTwoRequests() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in answer(calls) })
        var builder = JMAPRequestBuilder()
        let handles = (0..<40).map { _ in builder.add(EmailGet(ids: .list(["a"]))) }
        let response = try await fake.client().execute(builder)

        let calls = fake.apiCalls
        #expect(calls.map(\.count) == [32, 8])
        #expect(calls.flatMap { $0.map(\.callId) } == (1...40).map { "c\($0)" })
        for handle in handles {
            #expect(try response.result(of: handle).list.count == 1)
        }
    }

    @Test func callsStayTogetherWithTheirReferences() async throws {
        // Call 32 is a query that call 33 refers to: the cut moves before the query, so both land in the second request.
        var builder = JMAPRequestBuilder()
        for _ in 0..<31 { _ = builder.add(MailboxGet()) }
        let query = builder.add(EmailQuery(limit: 10))
        _ = builder.add(EmailGet(ids: query.ids()))
        _ = builder.add(MailboxGet())

        let plan = try builder.plan(accountId: "usr_1", limits: .fallback)
        #expect(plan.requests.map(\.invocations.count) == [31, 3])
        #expect(plan.requests[1].invocations[0].name == "Email/query")
        #expect(plan.requests[1].invocations[1].arguments["#ids"]?["resultOf"] == "c32")
    }

    @Test func chainLongerThanOneRequestIsRejected() throws {
        var builder = JMAPRequestBuilder()
        var previous = builder.add(EmailQuery(limit: 1))
        for _ in 0..<2 {
            _ = builder.add(EmailGet(ids: previous.ids()))
            previous = builder.add(EmailQuery(limit: 1))
        }
        #expect(throws: JMAPError.self) {
            try builder.plan(accountId: "usr_1", limits: JMAPLimits(maxCallsInRequest: 1))
        }
    }

    @Test func getOf450IdsBecomesThreeCalls() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in answer(calls) })
        let ids = (0..<450).map { "m\($0)" }
        let response = try await fake.client().call(EmailGet(ids: .list(ids), properties: ["id"]))

        let calls = fake.apiCalls
        #expect(calls.count == 1)
        #expect(calls[0].map(\.name) == ["Email/get", "Email/get", "Email/get"])
        let sizes = calls[0].map { $0.arguments["ids"]?.arrayValue?.count }
        #expect(sizes == [200, 200, 50])
        #expect(calls[0].map(\.callId) == ["c1", "c1.2", "c1.3"])
        // The pieces are joined in order.
        #expect(response.list.compactMap(\.id) == ids)
        #expect(response.accountId == "usr_1")
        #expect(response.state == "s1")
    }

    @Test func limitsComeFromTheSessionWhenAnnounced() async throws {
        let core = #"{"maxSizeUpload":1000,"maxSizeRequest":10485760,"maxCallsInRequest":2,"maxObjectsInGet":3,"maxObjectsInSet":2,"maxQueryLimit":4}"#
        let fake = FakeJMAPServer(core: core, api: { calls, _ in answer(calls) })
        let client = fake.client()
        #expect(try await client.session().limits == JMAPLimits(maxCallsInRequest: 2, maxObjectsInGet: 3, maxObjectsInSet: 2, maxQueryLimit: 4, maxSizeUpload: 1000))

        _ = try await client.call(EmailGet(ids: .list((0..<7).map { "m\($0)" }), properties: ["id"]))
        // Three calls (3 + 3 + 1) with at most two per request.
        #expect(fake.apiCalls.map(\.count) == [2, 1])
    }

    @Test func missingLimitsFallBackToTheServerConstants() async throws {
        let fake = FakeJMAPServer(core: "{}")
        #expect(try await fake.client().session().limits == .fallback)
        #expect(JMAPLimits.fallback == JMAPLimits(maxCallsInRequest: 32, maxObjectsInGet: 200, maxObjectsInSet: 100, maxQueryLimit: 250, maxSizeUpload: 10_485_760, maxSizeRequest: 10_485_760))
    }

    @Test func setIsSplitAt100ObjectsAndResultsAreJoined() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in answer(calls) })
        let ids = (0..<250).map { "m\($0)" }
        let response = try await fake.client().call(EmailSet(ifInState: "st1", destroy: ids))

        let calls = fake.apiCalls[0]
        #expect(calls.map { $0.arguments["destroy"]?.arrayValue?.count } == [100, 100, 50])
        // ifInState guards the first part only.
        #expect(calls[0].arguments["ifInState"] == "st1")
        #expect(calls[1].arguments["ifInState"] == nil)
        #expect(response.destroyed == ids)
        #expect(response.oldState == "o")
        #expect(response.newState == "n")
    }

    @Test func setCountsCreatesUpdatesAndDestroysTogether() throws {
        let draft = EmailDraft(mailbox: .role(mailboxId: "mb1", role: .drafts), from: EmailAddress(email: "a@example.com"))
        let set = EmailSet(
            create: Dictionary(uniqueKeysWithValues: (0..<60).map { ("d\($0)", draft) }),
            update: Dictionary(uniqueKeysWithValues: (0..<60).map { ("u\($0)", EmailPatch().settingKeyword(.seen, to: true)) }),
            destroy: (0..<60).map { "x\($0)" }
        )
        let parts = set.split(limits: .fallback)
        #expect(parts.map { $0.create.count + $0.update.count + $0.destroy.count } == [100, 80])
        #expect(Set(parts.flatMap { $0.create.keys }).count == 60)
        #expect(Set(parts.flatMap { $0.update.keys }).count == 60)
        #expect(parts.flatMap(\.destroy).count == 60)
    }

    @Test func queryAbove250IsPaged() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in answer(calls) })
        let response = try await fake.client().call(EmailQuery(position: 10, limit: 520, calculateTotal: true))

        let calls = fake.apiCalls[0]
        #expect(calls.map { $0.arguments["position"]?.intValue } == [10, 260, 510])
        #expect(calls.map { $0.arguments["limit"]?.intValue } == [250, 250, 20])
        #expect(calls.map { $0.arguments["calculateTotal"] == true } == [true, false, false])
        #expect(response.ids.count == 520)
        #expect(response.ids.first == "m10")
        #expect(response.ids.last == "m529")
        #expect(response.total == 600)
    }

    @Test func requestOverMaxSizeIsRejectedLocally() async throws {
        let core = #"{"maxSizeRequest":200}"#
        let fake = FakeJMAPServer(core: core, api: { calls, _ in answer(calls) })
        do {
            _ = try await fake.client().call(EmailGet(ids: .list((0..<50).map { "message-\($0)" })))
            Issue.record("expected an error")
        } catch let error as JMAPError {
            guard case .requestTooLarge(_, let limit) = error else { Issue.record("wrong error \(error)"); return }
            #expect(limit == 200)
        }
        #expect(fake.apiRequests.isEmpty)
    }

    @Test func createdIdsAreCarriedToTheNextRequest() async throws {
        let fake = FakeJMAPServer(createdIds: ["draft1": "m9"], api: { calls, _ in answer(calls) })
        var builder = JMAPRequestBuilder()
        for _ in 0..<33 { _ = builder.add(MailboxGet()) }
        let response = try await fake.client().execute(builder)

        let requests = try fake.apiRequests.map { try JSONDecoder().decode(DecodedRequest.self, from: $0.body) }
        #expect(requests.map(\.createdIds) == [nil, ["draft1": "m9"]])
        #expect(response.createdIds == ["draft1": "m9"])
    }
}

/// AC4: the JSON on the wire matches RFC 8620 / 8621.
@Suite struct EncodingTests {
    private func plan(_ build: (inout JMAPRequestBuilder) -> Void) throws -> [JMAPInvocation] {
        var builder = JMAPRequestBuilder()
        build(&builder)
        return try builder.plan(accountId: "usr_1", limits: .fallback).requests.flatMap(\.invocations)
    }

    private func wire(_ value: some Encodable) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    @Test func backReferenceMatchesRFC8620Section37() throws {
        let invocations = try plan { builder in
            let query = builder.add(EmailQuery(filter: .condition(EmailFilterCondition(inMailbox: .role(mailboxId: "mb1", role: .inbox))), limit: 50))
            _ = builder.add(EmailGet(ids: query.ids(), properties: ["id", "subject"]))
        }
        let request = JMAPRequest(using: [JMAPCapability.core, JMAPCapability.mail], methodCalls: invocations)
        let expected: JSONValue = [
            "using": ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            "methodCalls": [
                [
                    "Email/query",
                    ["accountId": "usr_1", "filter": ["inMailbox": "mb1~inbox"], "limit": 50],
                    "c1",
                ],
                [
                    "Email/get",
                    [
                        "accountId": "usr_1",
                        "#ids": ["resultOf": "c1", "name": "Email/query", "path": "/ids"],
                        "properties": ["id", "subject"],
                    ],
                    "c2",
                ],
            ],
        ]
        #expect(try wire(request) == expected)
    }

    @Test func requestBodyIsPlainJSONArraysForInvocations() throws {
        let invocation = JMAPInvocation(name: "Core/echo", arguments: ["hello": true], callId: "c9")
        let text = String(decoding: try JMAPCoding.encoder().encode(invocation), as: UTF8.self)
        #expect(text == #"["Core/echo",{"hello":true},"c9"]"#)
        #expect(try JSONDecoder().decode(JMAPInvocation.self, from: Data(text.utf8)) == invocation)
    }

    @Test func usingListsOnlyWhatTheCallsNeed() throws {
        let mail = try JMAPRequestBuilder.planned { $0.add(MailboxGet()) }
        #expect(mail.requests[0].using == [JMAPCapability.core, JMAPCapability.mail])
        let submission = try JMAPRequestBuilder.planned { $0.add(EmailSubmissionGet(ids: .list(["s"]))) }
        #expect(submission.requests[0].using == [JMAPCapability.core, JMAPCapability.mail, JMAPCapability.submission])
    }

    @Test func filterOperatorsAndConditionsEncode() throws {
        let since = Date(timeIntervalSince1970: 1_795_166_130)
        let filter: EmailFilter = .and([
            .condition(EmailFilterCondition(inMailbox: .folder(mailboxId: "mb1", folderId: "f1"), notKeyword: .seen)),
            .or([
                .condition(EmailFilterCondition(from: "anna", subject: "Angebot")),
                .condition(EmailFilterCondition(hasKeyword: .flagged, to: "bob", text: "Rechnung")),
            ]),
            .not(.condition(EmailFilterCondition(inMailboxOtherThan: [.role(mailboxId: "mb1", role: .trash)], before: since))),
            .condition(EmailFilterCondition(after: since, header: ["Message-ID", "abc@example.com"])),
        ])
        let expected: JSONValue = [
            "operator": "AND",
            "conditions": [
                ["inMailbox": "mb1~f~f1", "notKeyword": "$seen"],
                [
                    "operator": "OR",
                    "conditions": [
                        ["from": "anna", "subject": "Angebot"],
                        ["to": "bob", "text": "Rechnung", "hasKeyword": "$flagged"],
                    ],
                ],
                [
                    "operator": "NOT",
                    "conditions": [["inMailboxOtherThan": ["mb1~trash"], "before": "2026-11-20T09:15:30Z"]],
                ],
                ["after": "2026-11-20T09:15:30Z", "header": ["Message-ID", "abc@example.com"]],
            ],
        ]
        #expect(filter.json == expected)
        #expect(EmailFilterCondition.messageID("x@y").json == ["header": ["Message-ID", "x@y"]])
    }

    @Test func emailQueryArguments() throws {
        let query = EmailQuery(
            filter: .condition(EmailFilterCondition(subject: "x")),
            sort: [.receivedAt(), JMAPComparator(property: "hasKeyword", isAscending: true, keyword: .flagged)],
            position: 5, anchor: "m1", anchorOffset: -1, limit: 20, calculateTotal: true, collapseThreads: true
        )
        let expected: [String: JSONValue] = [
            "filter": ["subject": "x"],
            "sort": [
                ["property": "receivedAt", "isAscending": false],
                ["property": "hasKeyword", "isAscending": true, "keyword": "$flagged"],
            ],
            "position": 5, "anchor": "m1", "anchorOffset": -1, "limit": 20, "calculateTotal": true,
            "collapseThreads": true,
        ]
        #expect(query.arguments() == expected)
    }

    @Test func keywordAndMailboxPatchesUseEscapedJSONPointers() throws {
        let patch = EmailPatch()
            .settingKeyword(.seen, to: true)
            .settingKeyword(.flagged, to: false)
            .addingToMailbox(.folder(mailboxId: "mb1", folderId: "f1"))
            .removingFromMailbox(.role(mailboxId: "mb1", role: .inbox))
        let expected: [String: JSONValue] = [
            "keywords/$seen": true,
            "keywords/$flagged": .null,
            // "~" in the id is written "~0" (RFC 6901), the server undoes that.
            "mailboxIds/mb1~0f~0f1": true,
            "mailboxIds/mb1~0inbox": .null,
        ]
        #expect(patch.changes == expected)
        #expect(EmailPatch().moving(to: .role(mailboxId: "mb1", role: .archive)).changes == ["mailboxIds": ["mb1~archive": true]])
    }

    @Test func emailSetEncodesDraftsUpdatesAndDestroys() throws {
        let draft = EmailDraft(
            mailbox: .role(mailboxId: "mb1", role: .drafts), from: EmailAddress(name: "Jure", email: "jure@example.com"),
            to: [EmailAddress(email: "anna@example.org")], subject: "Hi", textBody: "Hello", htmlBody: "<p>Hello</p>",
            inReplyTo: ["a@x"], references: ["r@x", "a@x"], messageId: "m1@tarle.test",
            attachments: [.init(blobId: BlobRef(kind: .upload, id: "u1"), name: "a.pdf", type: "application/pdf")]
        )
        let set = EmailSet(
            ifInState: "s0", create: ["draft1": draft],
            update: ["m1": EmailPatch().settingKeyword(.seen, to: true)], destroy: ["m2"]
        )
        let expected: [String: JSONValue] = [
            "ifInState": "s0",
            "create": [
                "draft1": [
                    "mailboxIds": ["mb1~drafts": true], "keywords": ["$draft": true],
                    "from": [["name": "Jure", "email": "jure@example.com"]], "to": [["email": "anna@example.org"]],
                    "subject": "Hi", "inReplyTo": ["a@x"], "references": ["r@x", "a@x"],
                    "messageId": ["m1@tarle.test"],
                    "bodyValues": ["1": ["value": "Hello"], "2": ["value": "<p>Hello</p>"]],
                    "textBody": [["partId": "1", "type": "text/plain"]],
                    "htmlBody": [["partId": "2", "type": "text/html"]],
                    "attachments": [["blobId": "up~u1", "name": "a.pdf", "type": "application/pdf", "disposition": "attachment"]],
                ],
            ],
            "update": ["m1": ["keywords/$seen": true]],
            "destroy": ["m2"],
        ]
        #expect(set.arguments() == expected)
    }

    @Test func draftWithoutMessageIdOmitsTheProperty() throws {
        let draft = EmailDraft(mailbox: .role(mailboxId: "mb1", role: .drafts), from: EmailAddress(email: "a@example.com"))
        #expect(draft.json["messageId"] == nil)
    }

    @Test func emailSubmissionSetEncodesOnSuccessUpdateEmail() throws {
        let identity = IdentityID(mailboxId: "mb1", address: "Jure@Example.com")
        let patch = EmailPatch().moving(to: .role(mailboxId: "mb1", role: .sent)).settingKeyword(.draft, to: false)
        let set = EmailSubmissionSet(
            create: ["send1": EmailSubmissionCreate(identityId: identity, emailId: "#draft1")],
            onSuccessUpdateEmail: ["#send1": patch]
        )
        let expected: [String: JSONValue] = [
            "create": ["send1": ["identityId": "mb1~jure@example.com", "emailId": "#draft1"]],
            "onSuccessUpdateEmail": ["#send1": ["mailboxIds": ["mb1~sent": true], "keywords/$draft": .null]],
        ]
        #expect(set.arguments() == expected)
    }

    @Test func importAndMailboxSetAndSnippetsEncode() throws {
        let item = EmailImportItem(
            blobId: BlobRef(kind: .upload, id: "u9"), mailbox: .role(mailboxId: "mb1", role: .drafts), keywords: [.draft, .seen],
            receivedAt: Date(timeIntervalSince1970: 1_795_166_130)
        )
        #expect(
            EmailImport(emails: ["i1": item]).arguments() == [
                "emails": ["i1": [
                    "blobId": "up~u9", "mailboxIds": ["mb1~drafts": true], "keywords": ["$draft": true, "$seen": true],
                    "receivedAt": "2026-11-20T09:15:30Z",
                ]],
            ]
        )
        let mailboxSet = MailboxSet(
            create: ["f1": MailboxCreate(name: "Rechnungen", parentId: .account(mailboxId: "mb1"))],
            rename: ["mb1~f~x": "Neu"], destroy: ["mb1~f~y"], onDestroyRemoveEmails: true
        )
        #expect(
            mailboxSet.arguments() == [
                "create": ["f1": ["name": "Rechnungen", "parentId": "mb1"]],
                "update": ["mb1~f~x": ["name": "Neu"]],
                "destroy": ["mb1~f~y"], "onDestroyRemoveEmails": true,
            ]
        )
        #expect(
            SearchSnippetGet(filter: .condition(EmailFilterCondition(text: "abc")), emailIds: .list(["m1"])).arguments()
                == ["emailIds": ["m1"], "filter": ["text": "abc"]]
        )
        #expect(ThreadGet(ids: .list(["t1"])).arguments() == ["ids": ["t1"]])
        #expect(EmailChanges(sinceState: "s", maxChanges: 50).arguments() == ["sinceState": "s", "maxChanges": 50])
        #expect(MailboxQuery(filter: MailboxFilter(role: .inbox), limit: 1).arguments() == ["filter": ["role": "inbox"], "limit": 1])
    }

    @Test func responsesOfSetCalls() throws {
        let json: JSONValue = [
            "accountId": "usr_1", "oldState": "a", "newState": "b",
            "created": ["draft1": ["id": "m9", "threadId": "m9", "blobId": "msg~m9"]],
            "updated": ["m1": .null], "destroyed": ["m2"],
            "notCreated": ["draft2": ["type": "invalidProperties", "properties": ["from"]]],
            "notUpdated": ["m3": ["type": "notFound"]],
            "notDestroyed": ["m4": ["type": "forbidden", "description": "no"]],
        ]
        let response = try json.decode(JMAPSetResponse<JMAPEmail>.self)
        #expect(response.created["draft1"]?.id == "m9")
        #expect(response.created["draft1"]?.blobId == BlobRef(kind: .message, id: "m9"))
        #expect(response.updated == ["m1": .null])
        #expect(response.notCreated["draft2"] == JMAPSetError(type: "invalidProperties", description: nil, properties: ["from"]))
        #expect(response.notDestroyed["m4"]?.description == "no")
    }
}

extension JMAPRequestBuilder {
    fileprivate static func planned<M: JMAPMethod>(_ add: (inout JMAPRequestBuilder) -> JMAPCallHandle<M>) throws -> Plan {
        var builder = JMAPRequestBuilder()
        _ = add(&builder)
        return try builder.plan(accountId: "usr_1", limits: .fallback)
    }
}
