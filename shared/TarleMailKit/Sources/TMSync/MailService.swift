import Foundation
import TMJMAP
import TMModel

/// What the sync engine and the outbox need from the server, shaped like the requests they send. ``JMAPMailService``
/// implements it with `JMAPClient`; tests use an in-memory server. Errors are `JMAPError`.
public protocol MailService: Sendable {
    /// Mailboxes, identities and the current Email and Thread states, in one request.
    func snapshot() async throws -> ServerSnapshot

    /// `Mailbox/changes`, `Email/changes`, `Thread/changes` for the states given, plus `Identity/get`, in one request.
    func changes(_ request: ChangesRequest) async throws -> ChangesResponse

    /// `Mailbox/get`, `Email/get` and `Thread/get` of the ids given, in one request.
    func fetch(_ request: FetchRequest) async throws -> FetchResponse

    /// One `Email/query` per entry, newest first, in one request. Returns the ids per query.
    func queryEmailIds(_ queries: [EmailListQuery]) async throws -> [[String]]

    /// Applies keyword changes or a move to one email.
    func update(emailId: String, _ change: EmailChange) async throws -> SetOutcome

    /// `Email/set` destroy of one email.
    func destroy(emailId: String) async throws -> SetOutcome

    /// Creates a draft; `destroying` are older drafts the new one replaces, removed in the same call.
    func createDraft(_ draft: EmailDraft, messageId: String, destroying: [String]) async throws -> CreateOutcome

    /// `EmailSubmission/set` of an existing draft. `.created` carries the submission id.
    func submit(identityId: IdentityID, emailId: String) async throws -> CreateOutcome

    /// Everything that tells whether a send already happened, in one request: whether `draftEmailId` still exists,
    /// the messages carrying `messageId` (`Email/query` header filter) and the submissions `EmailSubmission/query` lists.
    func lookupSend(messageId: String, draftEmailId: String?) async throws -> SendLookup

    /// Yields when the server reports a state change for the account. Ends on errors a reconnect cannot fix, which
    /// `onFatalError` receives.
    func stateChanges(onFatalError: @escaping @Sendable (JMAPError) -> Void) -> AsyncStream<Void>
}

public struct ServerSnapshot: Sendable {
    public var mailboxes: [Mailbox]
    public var mailboxState: String
    public var identities: [Identity]
    public var emailState: String
    public var threadState: String

    public init(mailboxes: [Mailbox], mailboxState: String, identities: [Identity], emailState: String, threadState: String) {
        self.mailboxes = mailboxes
        self.mailboxState = mailboxState
        self.identities = identities
        self.emailState = emailState
        self.threadState = threadState
    }
}

/// One `*/changes` answer.
public struct ChangeSet: Sendable, Equatable {
    public var oldState: String
    public var newState: String
    public var hasMoreChanges: Bool
    public var created: [String]
    public var updated: [String]
    public var destroyed: [String]

    public init(
        oldState: String, newState: String, hasMoreChanges: Bool, created: [String], updated: [String], destroyed: [String]
    ) {
        self.oldState = oldState
        self.newState = newState
        self.hasMoreChanges = hasMoreChanges
        self.created = created
        self.updated = updated
        self.destroyed = destroyed
    }
}

/// Changes since a state, or the server's `cannotCalculateChanges`, which asks for a resync of that type.
public enum ChangeResult: Sendable, Equatable {
    case changes(ChangeSet)
    case cannotCalculateChanges
}

public struct ChangesRequest: Sendable, Equatable {
    public var mailboxSince: String?
    public var emailSince: String?
    public var threadSince: String?
    public var includeIdentities: Bool
    public var maxChanges: Int

    public init(
        mailboxSince: String? = nil, emailSince: String? = nil, threadSince: String? = nil,
        includeIdentities: Bool = false, maxChanges: Int
    ) {
        self.mailboxSince = mailboxSince
        self.emailSince = emailSince
        self.threadSince = threadSince
        self.includeIdentities = includeIdentities
        self.maxChanges = maxChanges
    }
}

/// A result is nil when the request did not ask for it.
public struct ChangesResponse: Sendable {
    public var mailbox: ChangeResult?
    public var email: ChangeResult?
    public var thread: ChangeResult?
    public var identities: [Identity]?

    public init(mailbox: ChangeResult? = nil, email: ChangeResult? = nil, thread: ChangeResult? = nil, identities: [Identity]? = nil) {
        self.mailbox = mailbox
        self.email = email
        self.thread = thread
        self.identities = identities
    }
}

public struct FetchRequest: Sendable, Equatable {
    public var mailboxIds: [String]
    public var emailIds: [String]
    public var threadIds: [String]

    public init(mailboxIds: [String] = [], emailIds: [String] = [], threadIds: [String] = []) {
        self.mailboxIds = mailboxIds
        self.emailIds = emailIds
        self.threadIds = threadIds
    }

    public var isEmpty: Bool { mailboxIds.isEmpty && emailIds.isEmpty && threadIds.isEmpty }
}

/// A thread as `Thread/get` returns it: email ids, oldest first.
public struct ServerThread: Sendable, Equatable {
    public var id: String
    public var emailIds: [String]

    public init(id: String, emailIds: [String]) {
        self.id = id
        self.emailIds = emailIds
    }
}

public struct FetchResponse: Sendable {
    public var mailboxes: [Mailbox]
    public var missingMailboxIds: [String]
    public var emails: [EmailSummary]
    public var missingEmailIds: [String]
    public var threads: [ServerThread]
    public var missingThreadIds: [String]

    public init(
        mailboxes: [Mailbox] = [], missingMailboxIds: [String] = [], emails: [EmailSummary] = [],
        missingEmailIds: [String] = [], threads: [ServerThread] = [], missingThreadIds: [String] = []
    ) {
        self.mailboxes = mailboxes
        self.missingMailboxIds = missingMailboxIds
        self.emails = emails
        self.missingEmailIds = missingEmailIds
        self.threads = threads
        self.missingThreadIds = missingThreadIds
    }
}

/// `Email/query` of one mailbox, sorted by `receivedAt` descending. With an `anchor` the page starts `anchorOffset`
/// after it; otherwise at `position`.
public struct EmailListQuery: Sendable, Equatable {
    public var mailboxId: String
    public var anchor: String?
    public var anchorOffset: Int
    public var position: Int
    public var limit: Int

    public init(mailboxId: String, anchor: String? = nil, anchorOffset: Int = 0, position: Int = 0, limit: Int) {
        self.mailboxId = mailboxId
        self.anchor = anchor
        self.anchorOffset = anchorOffset
        self.position = position
        self.limit = limit
    }
}

public enum EmailChange: Sendable, Equatable {
    case keywords(add: Set<Keyword>, remove: Set<Keyword>)
    /// The server keeps each email in exactly one mailbox.
    case move(to: String)
}

/// A rejected object of a `/set` call.
public struct SetRejection: Sendable, Equatable, Error {
    public var type: String
    public var description: String?

    public init(type: String, description: String? = nil) {
        self.type = type
        self.description = description
    }

    public var isNotFound: Bool { type == "notFound" }
}

public enum SetOutcome: Sendable, Equatable {
    case done
    case rejected(SetRejection)
}

public enum CreateOutcome: Sendable, Equatable {
    case created(id: String)
    case rejected(SetRejection)
}

public struct SendLookup: Sendable, Equatable {
    /// Nil when no draft id was asked about.
    public var draftExists: Bool?
    /// Messages whose `Message-ID` is the one asked about, with their mailboxes.
    public var messages: [EmailSummary]
    /// Email ids of the submissions the server lists.
    public var submittedEmailIds: [String]

    public init(draftExists: Bool?, messages: [EmailSummary], submittedEmailIds: [String]) {
        self.draftExists = draftExists
        self.messages = messages
        self.submittedEmailIds = submittedEmailIds
    }
}
