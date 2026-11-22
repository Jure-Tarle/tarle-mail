import Foundation
import Testing
import TMNetworking
@testable import TMJMAP

/// AC2: method errors and request problems are typed errors, never a crash.
@Suite struct ErrorTests {
    private func server(error type: String, description: String? = nil) -> FakeJMAPServer {
        FakeJMAPServer(api: { calls, _ in calls.map { Fixtures.error(type, $0.callId, description: description) } })
    }

    @Test func identityChangesCannotCalculateChanges() async throws {
        let fake = server(error: "cannotCalculateChanges", description: "The state is too old or access changed; fetch again.")
        do {
            _ = try await fake.client().call(IdentityChanges(sinceState: "identities"))
            Issue.record("expected an error")
        } catch let error as JMAPError {
            #expect(error.isCannotCalculateChanges)
            guard case .method(let method) = error else { Issue.record("not a method error"); return }
            #expect(method.type == .cannotCalculateChanges)
            #expect(method.callId == "c1")
            #expect(method.description == "The state is too old or access changed; fetch again.")
        }
        #expect(fake.apiCalls[0][0].name == "Identity/changes")
        #expect(fake.apiCalls[0][0].arguments["sinceState"] == "identities")
    }

    @Test func emailSubmissionChangesCannotCalculateChanges() async throws {
        let fake = server(error: "cannotCalculateChanges")
        await #expect(throws: JMAPError.method(JMAPMethodError(type: .cannotCalculateChanges, callId: "c1"))) {
            try await fake.client().call(EmailSubmissionChanges(sinceState: "s1"))
        }
    }

    @Test func emailQueryChangesCannotCalculateChanges() async throws {
        let fake = server(error: "cannotCalculateChanges")
        await #expect(throws: JMAPError.method(JMAPMethodError(type: .cannotCalculateChanges, callId: "c1"))) {
            try await fake.client().call(EmailQueryChanges(sinceQueryState: "q1", filter: .condition(EmailFilterCondition(text: "x"))))
        }
        let args = fake.apiCalls[0][0].arguments
        #expect(fake.apiCalls[0][0].name == "Email/queryChanges")
        #expect(args["sinceQueryState"] == "q1")
        #expect(args["filter"] == ["text": "x"])
    }

    @Test func unknownMethodIsTyped() async throws {
        let fake = server(error: "unknownMethod", description: "Email/copy is not supported")
        do {
            _ = try await fake.client().call(IdentityChanges(sinceState: "s"))
            Issue.record("expected an error")
        } catch let error as JMAPError {
            guard case .method(let method) = error else { Issue.record("not a method error"); return }
            #expect(method.type == .unknownMethod)
            #expect(!error.isCannotCalculateChanges)
        }
    }

    @Test func otherMethodErrorTypesAreKept() async throws {
        for (raw, expected) in [
            ("invalidArguments", JMAPMethodErrorType.invalidArguments), ("stateMismatch", .stateMismatch),
            ("overQuota", .overQuota), ("forbidden", .forbidden), ("serverFail", .serverFail),
            ("tooManyChanges", .tooManyChanges), ("brandNewError", .other("brandNewError")),
        ] {
            let fake = server(error: raw)
            do {
                _ = try await fake.client().call(MailboxGet())
                Issue.record("expected an error for \(raw)")
            } catch let error as JMAPError {
                guard case .method(let method) = error else { Issue.record("not a method error"); return }
                #expect(method.type == expected)
                #expect(method.type.rawValue == raw)
            }
        }
    }

    @Test func oneFailedCallDoesNotHideTheOthers() async throws {
        let fake = FakeJMAPServer(api: { calls, _ in
            [
                Fixtures.invocation("Mailbox/get", Fixtures.mailboxGet, calls[0].callId),
                Fixtures.error("cannotCalculateChanges", calls[1].callId),
                Fixtures.invocation("Identity/get", Fixtures.identityGet, calls[2].callId),
            ]
        })
        var builder = JMAPRequestBuilder()
        let mailboxes = builder.add(MailboxGet())
        let changes = builder.add(IdentityChanges(sinceState: "identities"))
        let identities = builder.add(IdentityGet())
        let response = try await fake.client().execute(builder)

        #expect(try response.result(of: mailboxes).list.count == 3)
        #expect(throws: JMAPError.self) { try response.result(of: changes) }
        #expect(try response.result(of: identities).list.count == 2)
    }

    @Test func missingResponseIsMalformed() async throws {
        let fake = FakeJMAPServer(api: { _, _ in [] })
        await #expect(throws: JMAPError.malformedResponse("No response for call c1 (Mailbox/get)")) {
            try await fake.client().call(MailboxGet())
        }
    }

    @Test func requestLevelProblemsAreDecodedFromTheBody() async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path == "/jmap/api"
                ? .json(Fixtures.problem("limit", status: 400, detail: "Too many method calls", extra: #","limit":"maxCallsInRequest""#), status: 400)
                : nil
        })
        do {
            _ = try await fake.client().call(MailboxGet())
            Issue.record("expected an error")
        } catch let error as JMAPError {
            guard case .problem(let problem) = error else { Issue.record("not a problem: \(error)"); return }
            #expect(problem.kind == "limit")
            #expect(problem.status == 400)
            #expect(problem.limit == "maxCallsInRequest")
            #expect(problem.detail == "Too many method calls")
        }
        // A request-level problem is a 400, not a transport failure, so nothing is retried.
        #expect(fake.apiRequests.count == 1)
    }

    @Test(arguments: ["notJSON", "notRequest", "unknownCapability"])
    func otherProblemKinds(kind: String) async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path == "/jmap/api" ? .json(Fixtures.problem(kind, status: 400), status: 400) : nil
        })
        await #expect(throws: JMAPError.problem(JMAPProblem(body: Data(Fixtures.problem(kind, status: 400).utf8))!)) {
            try await fake.client().call(MailboxGet())
        }
    }

    @Test func clientErrorWithoutProblemBodyStaysAnHTTPError() async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path == "/jmap/api" ? .json(#"{"error":"nope"}"#, status: 409) : nil
        })
        await #expect(throws: JMAPError.http(.client(status: 409, body: Data(#"{"error":"nope"}"#.utf8)))) {
            try await fake.client().call(MailboxGet())
        }
    }

    @Test func forbiddenScopeIsAnHTTPError() async throws {
        let fake = FakeJMAPServer(extraRoutes: { request in
            request.url.path == "/jmap/api" ? .json(#"{"error":"This API key does not have the jmap scope"}"#, status: 403) : nil
        })
        await #expect(throws: JMAPError.http(.forbidden(body: Data(#"{"error":"This API key does not have the jmap scope"}"#.utf8)))) { try await fake.client().call(MailboxGet()) }
    }

    @Test func readOnlyCallsAreRetriedAndWritesAreNot() async throws {
        let attempts = Counter(0)
        let fake = FakeJMAPServer(extraRoutes: { request in
            guard request.url.path == "/jmap/api" else { return nil }
            return attempts.next() == 1 ? .response(status: 503) : nil
        }, api: { calls, _ in calls.map { Fixtures.invocation($0.name, #"{"accountId":"usr_1","list":[],"notFound":[],"state":"s"}"#, $0.callId) } })
        _ = try await fake.client().call(IdentityGet())
        #expect(fake.apiRequests.count == 2)

        let writeAttempts = Counter(0)
        let writeFake = FakeJMAPServer(extraRoutes: { request in
            request.url.path == "/jmap/api" ? { _ = writeAttempts.next(); return .response(status: 503) }() : nil
        })
        await #expect(throws: JMAPError.http(.server(status: 503, body: Data()))) {
            try await writeFake.client().call(EmailSet(destroy: ["msg_1"]))
        }
        #expect(writeFake.apiRequests.count == 1)
    }
}
