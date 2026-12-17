import Foundation
import TMJMAP
import TMModel

/// ``MailService`` over Tarle Mail's JMAP API.
public struct JMAPMailService: MailService {
    public let client: JMAPClient

    public init(client: JMAPClient) {
        self.client = client
    }

    public func snapshot() async throws -> ServerSnapshot {
        var builder = JMAPRequestBuilder()
        let mailboxes = builder.add(MailboxGet())
        let identities = builder.add(IdentityGet())
        // Empty gets only report the current states.
        let emails = builder.add(EmailGet(ids: .list([]), properties: ["id"]))
        let threads = builder.add(ThreadGet(ids: .list([])))
        let response = try await client.execute(builder)
        let mailboxResult = try response.result(of: mailboxes)
        return ServerSnapshot(
            mailboxes: mailboxResult.list, mailboxState: mailboxResult.state,
            identities: try response.result(of: identities).list, emailState: try response.result(of: emails).state,
            threadState: try response.result(of: threads).state
        )
    }

    public func changes(_ request: ChangesRequest) async throws -> ChangesResponse {
        var builder = JMAPRequestBuilder()
        let mailbox = request.mailboxSince.map { builder.add(MailboxChanges(sinceState: $0, maxChanges: request.maxChanges)) }
        let email = request.emailSince.map { builder.add(EmailChanges(sinceState: $0, maxChanges: request.maxChanges)) }
        let thread = request.threadSince.map { builder.add(ThreadChanges(sinceState: $0, maxChanges: request.maxChanges)) }
        let identities = request.includeIdentities ? builder.add(IdentityGet()) : nil
        guard !builder.isEmpty else { return ChangesResponse() }
        let response = try await client.execute(builder)
        return ChangesResponse(
            mailbox: try mailbox.map { try Self.changeResult(response, $0) },
            email: try email.map { try Self.changeResult(response, $0) },
            thread: try thread.map { try Self.changeResult(response, $0) },
            identities: try identities.map { try response.result(of: $0).list }
        )
    }

    private static func changeResult<Method: JMAPMethod>(
        _ response: JMAPResponse, _ handle: JMAPCallHandle<Method>
    ) throws -> ChangeResult where Method.Response == JMAPChangesResponse {
        do {
            let changes = try response.result(of: handle)
            return .changes(
                ChangeSet(
                    oldState: changes.oldState, newState: changes.newState, hasMoreChanges: changes.hasMoreChanges,
                    created: changes.created, updated: changes.updated, destroyed: changes.destroyed
                )
            )
        } catch let error as JMAPError where error.isCannotCalculateChanges {
            return .cannotCalculateChanges
        }
    }

    public func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        guard !request.isEmpty else { return FetchResponse() }
        var builder = JMAPRequestBuilder()
        let mailboxes = request.mailboxIds.isEmpty ? nil : builder.add(MailboxGet(ids: .list(request.mailboxIds)))
        let emails = request.emailIds.isEmpty ? nil : builder.add(EmailGet(ids: .list(request.emailIds)))
        let threads = request.threadIds.isEmpty ? nil : builder.add(ThreadGet(ids: .list(request.threadIds)))
        let response = try await client.execute(builder)
        var result = FetchResponse()
        if let mailboxes {
            let got = try response.result(of: mailboxes)
            result.mailboxes = got.list
            result.missingMailboxIds = got.notFound
        }
        if let emails {
            let got = try response.result(of: emails)
            result.emails = try got.list.map { try $0.summary() }
            result.missingEmailIds = got.notFound
        }
        if let threads {
            let got = try response.result(of: threads)
            result.threads = got.list.map { ServerThread(id: $0.id, emailIds: $0.emailIds) }
            result.missingThreadIds = got.notFound
        }
        return result
    }

    public func queryEmailIds(_ queries: [EmailListQuery]) async throws -> [[String]] {
        guard !queries.isEmpty else { return [] }
        var builder = JMAPRequestBuilder()
        let handles = try queries.map { query in
            builder.add(
                EmailQuery(
                    filter: .condition(EmailFilterCondition(inMailbox: try Self.mailboxRef(query.mailboxId))),
                    sort: [.receivedAt()], position: query.anchor == nil ? query.position : nil, anchor: query.anchor,
                    anchorOffset: query.anchor == nil ? nil : query.anchorOffset, limit: query.limit
                )
            )
        }
        let response = try await client.execute(builder)
        return try handles.map { try response.result(of: $0).ids }
    }

    public func update(emailId: String, _ change: EmailChange) async throws -> SetOutcome {
        var patch = EmailPatch()
        switch change {
        case .keywords(let add, let remove):
            for keyword in add.sorted(by: { $0.rawValue < $1.rawValue }) { patch = patch.settingKeyword(keyword, to: true) }
            for keyword in remove.sorted(by: { $0.rawValue < $1.rawValue }) { patch = patch.settingKeyword(keyword, to: false) }
        case .move(let mailboxId):
            patch = patch.moving(to: try Self.mailboxRef(mailboxId))
        }
        let result = try await client.call(EmailSet(update: [emailId: patch]))
        if let rejection = result.notUpdated[emailId] { return .rejected(SetRejection(rejection)) }
        guard result.updated[emailId] != nil else {
            throw JMAPError.malformedResponse("Email/set did not report \(emailId)")
        }
        return .done
    }

    public func destroy(emailId: String) async throws -> SetOutcome {
        let result = try await client.call(EmailSet(destroy: [emailId]))
        if let rejection = result.notDestroyed[emailId] { return .rejected(SetRejection(rejection)) }
        guard result.destroyed.contains(emailId) else {
            throw JMAPError.malformedResponse("Email/set did not report \(emailId)")
        }
        return .done
    }

    /// The server stores `messageId` on the draft and keeps it on the sent copy, so `lookupSend` finds either again
    /// after a lost response.
    public func createDraft(_ draft: EmailDraft, messageId: String, destroying: [String]) async throws -> CreateOutcome {
        let key = "draft"
        var draft = draft
        draft.messageId = Self.bare(messageId)
        let result = try await client.call(EmailSet(create: [key: draft], destroy: destroying))
        if let rejection = result.notCreated[key] { return .rejected(SetRejection(rejection)) }
        guard let id = result.created[key]?.id else {
            throw JMAPError.malformedResponse("Email/set did not report the created draft")
        }
        return .created(id: id)
    }

    /// Success is the created submission. The server removes the draft on its own and reports that in an implicit
    /// `Email/set` response, which is not needed here.
    public func submit(identityId: IdentityID, emailId: String) async throws -> CreateOutcome {
        let key = "send"
        let result = try await client.call(
            EmailSubmissionSet(create: [key: EmailSubmissionCreate(identityId: identityId, emailId: emailId)])
        )
        if let rejection = result.notCreated[key] { return .rejected(SetRejection(rejection)) }
        guard let id = result.created[key]?.id else {
            throw JMAPError.malformedResponse("EmailSubmission/set did not report the submission")
        }
        return .created(id: id)
    }

    public func lookupSend(messageId: String, draftEmailId: String?) async throws -> SendLookup {
        var builder = JMAPRequestBuilder()
        let draft = draftEmailId.map { builder.add(EmailGet(ids: .list([$0]), properties: ["id"])) }
        let query = builder.add(EmailQuery(filter: .condition(.messageID(Self.bare(messageId))), limit: 20))
        let messages = builder.add(EmailGet(ids: query.ids()))
        let submissions = builder.add(EmailSubmissionQuery(limit: 50))
        let submitted = builder.add(EmailSubmissionGet(ids: submissions.ids()))
        let response = try await client.execute(builder)
        return SendLookup(
            draftExists: try draft.map { !(try response.result(of: $0).list.isEmpty) },
            messages: try response.result(of: messages).list.map { try $0.summary() },
            submittedEmailIds: try response.result(of: submitted).list.map(\.emailId)
        )
    }

    public func stateChanges(onFatalError: @escaping @Sendable (JMAPError) -> Void) -> AsyncStream<Void> {
        let changes = client.stateChanges(onFatalError: onFatalError)
        return AsyncStream { continuation in
            let task = Task {
                for await _ in changes { continuation.yield() }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The id without angle brackets: the server stores `<id>` and its `Message-ID` filter matches with or without them.
    static func bare(_ messageId: String) -> String {
        messageId.hasPrefix("<") && messageId.hasSuffix(">") ? String(messageId.dropFirst().dropLast()) : messageId
    }

    private static func mailboxRef(_ id: String) throws -> MailboxRef {
        guard let ref = MailboxRef(encoded: id) else { throw JMAPError.malformedResponse("Malformed mailbox id \(id)") }
        return ref
    }
}

extension SetRejection {
    init(_ error: JMAPSetError) {
        self.init(type: error.type, description: error.description)
    }
}
