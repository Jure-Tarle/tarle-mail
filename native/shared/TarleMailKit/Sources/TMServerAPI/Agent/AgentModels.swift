import Foundation

// Shapes of the B18 routes (`/api/v1/agent/*`, docs/native-api-b18.md in the web repo).

/// One line of the chat stream (`application/x-ndjson`).
public enum AgentEvent: Sendable, Equatable {
    case conversation(id: String)
    /// A piece of the answer, to append.
    case text(String)
    /// A piece of the model's reasoning, to append.
    case reasoning(String)
    /// Text that was streamed as the answer belongs to the reasoning (the step ended in a tool call).
    case reclassify(String)
    case tool(AgentToolEvent)
    case error(message: String)
    case done

    /// Decodes one NDJSON line. Unknown event types and malformed lines are nil, so a newer server does not break
    /// the stream.
    public static func decode(line: String) -> AgentEvent? {
        guard let data = line.data(using: .utf8),
            let raw = try? ServerCoding.decoder().decode(RawEvent.self, from: data)
        else { return nil }
        switch raw.type {
        case "conversation": return raw.conversationId.map { .conversation(id: $0) }
        case "text": return raw.text.map(AgentEvent.text)
        case "reasoning": return raw.text.map(AgentEvent.reasoning)
        case "reclassify": return raw.text.map(AgentEvent.reclassify)
        case "error": return .error(message: raw.message ?? "")
        case "done": return .done
        case "tool":
            guard let id = raw.id, let name = raw.name, let state = raw.state.flatMap(AgentToolEvent.State.init(rawValue:)) else {
                return nil
            }
            return .tool(AgentToolEvent(id: id, name: name, state: state, result: raw.result, recordID: raw.recordId))
        default: return nil
        }
    }

    private struct RawEvent: Decodable {
        var type: String
        var conversationId: String?
        var text: String?
        var message: String?
        var id: String?
        var name: String?
        var state: String?
        var result: AgentToolResult?
        var recordId: String?
    }
}

public struct AgentToolEvent: Sendable, Equatable {
    public enum State: String, Sendable {
        case running, complete, failed
    }

    public var id: String
    public var name: String
    public var state: State
    public var result: AgentToolResult?
    /// The stored tool row; ``AgentAPI/confirmAction(toolMessageID:)`` takes it for a `pending_approval` result.
    public var recordID: String?

    public init(id: String, name: String, state: State, result: AgentToolResult? = nil, recordID: String? = nil) {
        self.id = id
        self.name = name
        self.state = state
        self.result = result
        self.recordID = recordID
    }
}

/// The fields of a tool result the apps act on. Results differ per tool; anything else is ignored. A failed tool
/// answers a plain string, kept in ``message``.
public struct AgentToolResult: Decodable, Sendable, Equatable {
    public var status: String?
    public var action: String?
    public var draftID: String?
    public var revision: Int?
    public var expectedRevision: Int?
    public var emailID: String?
    public var emailIDs: [String]?
    public var destination: String?
    public var read: Bool?
    /// `/agent/review/{approvalId}` for a send that waits for review.
    public var reviewURL: String?
    /// `/drafts/{id}` for a new draft.
    public var composerURL: String?
    public var scheduledAt: String?
    public var emails: [AgentEmailSummary]?
    public var visual: AgentVisual?
    public var error: String?
    public var message: String?

    public init(status: String? = nil, draftID: String? = nil, revision: Int? = nil, message: String? = nil) {
        self.status = status
        self.draftID = draftID
        self.revision = revision
        self.message = message
    }

    public var isPendingApproval: Bool { status == "pending_approval" }

    /// The approval id in ``reviewURL``.
    public var approvalID: String? {
        guard let reviewURL, reviewURL.hasPrefix("/agent/review/") else { return nil }
        let id = reviewURL.dropFirst("/agent/review/".count)
        return id.isEmpty ? nil : String(id).removingPercentEncoding ?? String(id)
    }

    enum CodingKeys: String, CodingKey {
        case status, action, revision, expectedRevision, destination, read, scheduledAt, emails, visual, error
        case draftID = "draftId", emailID = "emailId", emailIDs = "emailIds", reviewURL = "reviewUrl"
        case composerURL = "composerUrl"
    }

    public init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            message = text
            return
        }
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        status = try? container.decode(String.self, forKey: .status)
        action = try? container.decode(String.self, forKey: .action)
        draftID = try? container.decode(String.self, forKey: .draftID)
        revision = try? container.decode(Int.self, forKey: .revision)
        expectedRevision = try? container.decode(Int.self, forKey: .expectedRevision)
        emailID = try? container.decode(String.self, forKey: .emailID)
        emailIDs = try? container.decode([String].self, forKey: .emailIDs)
        destination = try? container.decode(String.self, forKey: .destination)
        read = try? container.decode(Bool.self, forKey: .read)
        reviewURL = try? container.decode(String.self, forKey: .reviewURL)
        composerURL = try? container.decode(String.self, forKey: .composerURL)
        scheduledAt = try? container.decode(String.self, forKey: .scheduledAt)
        emails = try? container.decode([AgentEmailSummary].self, forKey: .emails)
        visual = try? container.decode(AgentVisual.self, forKey: .visual)
        error = try? container.decode(String.self, forKey: .error)
    }

    /// Parses the JSON a history row stores in `content`.
    public static func parse(_ content: String) -> AgentToolResult? {
        guard let data = content.data(using: .utf8) else { return nil }
        return (try? ServerCoding.decoder().decode(AgentToolResult.self, from: data)) ?? AgentToolResult(message: content)
    }
}

/// An email as the assistant's tools describe it.
public struct AgentEmailSummary: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var mailboxID: String?
    public var from: String?
    public var to: String?
    public var subject: String?
    public var snippet: String?
    public var status: String?

    enum CodingKeys: String, CodingKey {
        case id, from, to, subject, snippet, status
        case mailboxID = "mailboxId"
    }
}

/// A chart or table the assistant drew (`show_visual`).
public struct AgentVisual: Decodable, Sendable, Equatable {
    public enum Kind: String, Decodable, Sendable {
        case bar, line, table
    }

    public struct Series: Decodable, Sendable, Equatable {
        public var name: String
        public var values: [Double]
    }

    /// A table cell: text or a number.
    public enum Cell: Decodable, Sendable, Equatable {
        case text(String)
        case number(Double)

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Double.self) { self = .number(number) } else { self = .text(try container.decode(String.self)) }
        }
    }

    public var kind: Kind
    public var title: String
    public var caption: String?
    public var unit: String?
    public var labels: [String]?
    public var series: [Series]?
    public var columns: [String]?
    public var rows: [[Cell]]?
}

public struct AgentConversation: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
}

/// One stored row of a conversation.
public struct AgentHistoryMessage: Decodable, Sendable, Equatable, Identifiable {
    public enum Role: String, Decodable, Sendable {
        case user, assistant, tool
    }

    public var id: String
    public var role: Role
    public var content: String
    public var toolName: String?
    public var createdAt: Date

    /// Rows with this tool name hold the model's reasoning, not a tool result.
    public static let reasoningToolName = "__reasoning__"
}

/// What the user approves before an assistant draft is sent.
public struct AgentSendSnapshot: Decodable, Sendable, Equatable {
    public struct Attachment: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var filename: String
        public var size: Int
    }

    public var from: String
    public var to: String
    public var cc: String?
    public var bcc: String?
    public var subject: String
    public var text: String?
    public var html: String?
    public var mailboxID: String
    public var scheduledAt: String?
    public var attachments: [Attachment]

    enum CodingKeys: String, CodingKey {
        case from, to, cc, bcc, subject, text, html, scheduledAt, attachments
        case mailboxID = "mailboxId"
    }
}

/// `POST /api/v1/agent/approvals`.
public struct AgentApprovalCreated: Decodable, Sendable, Equatable {
    public var approvalID: String
    public var status: String
    public var expiresAt: Date

    enum CodingKeys: String, CodingKey {
        case status, expiresAt
        case approvalID = "approvalId"
    }
}

/// `GET /api/v1/agent/approvals/[id]`.
public struct AgentApproval: Decodable, Sendable, Equatable {
    public var approvalID: String
    /// `pending`, `sent`, `expired`, `cancelled` …
    public var status: String
    public var draftID: String?
    public var messageID: String?
    public var expiresAt: Date
    /// Nil once the draft is gone.
    public var snapshot: AgentSendSnapshot?
    /// The draft changed after the approval was created; it must be reviewed again.
    public var stale: Bool
    /// Recipients the account has never written to and has not saved as contacts.
    public var unfamiliarRecipients: [String]

    enum CodingKeys: String, CodingKey {
        case status, expiresAt, snapshot, stale, unfamiliarRecipients
        case approvalID = "approvalId", draftID = "draftId", messageID = "messageId"
    }
}

/// `POST /api/v1/agent/approvals/[id]/confirm`.
public struct AgentSendResult: Decodable, Sendable, Equatable {
    public var status: String
    public var messageID: String?
    public var scheduled: Bool?

    enum CodingKeys: String, CodingKey {
        case status, scheduled
        case messageID = "messageId"
    }
}

/// An automatic reply draft job (`GET /api/v1/agent/jobs`).
public struct AgentJob: Decodable, Sendable, Equatable, Identifiable {
    /// `pending`, `running`, `completed`, `skipped`, `failed`.
    public var id: String
    public var status: String
    public var reason: String?
    public var draftID: String?
    public var sourceMessageID: String
    public var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, status, reason, createdAt
        case draftID = "draftId", sourceMessageID = "sourceMessageId"
    }
}

/// The per-mailbox assistant settings.
public struct AgentMailboxSettings: Codable, Sendable, Equatable {
    public var mailboxID: String
    public var enabled: Bool
    public var modelID: String?
    public var autoDraftEnabled: Bool
    public var reviewerUserID: String?
    /// Writing preferences, added to the assistant's instructions.
    public var instructions: String
    /// One rule per line: address, `@domain`, `*` wildcards, `/regex/flags`, `#` comments.
    public var autoDraftSkipSenders: String
    public var dailyLimit: Int

    public init(
        mailboxID: String, enabled: Bool = true, modelID: String? = nil, autoDraftEnabled: Bool, reviewerUserID: String? = nil,
        instructions: String, autoDraftSkipSenders: String, dailyLimit: Int
    ) {
        self.mailboxID = mailboxID
        self.enabled = enabled
        self.modelID = modelID
        self.autoDraftEnabled = autoDraftEnabled
        self.reviewerUserID = reviewerUserID
        self.instructions = instructions
        self.autoDraftSkipSenders = autoDraftSkipSenders
        self.dailyLimit = dailyLimit
    }

    enum CodingKeys: String, CodingKey {
        case enabled, autoDraftEnabled, instructions, dailyLimit
        case mailboxID = "mailboxId", modelID = "modelId", reviewerUserID = "reviewerUserId"
        case autoDraftSkipSenders
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mailboxID = try container.decode(String.self, forKey: .mailboxID)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        modelID = try container.decodeIfPresent(String.self, forKey: .modelID)
        autoDraftEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoDraftEnabled) ?? false
        reviewerUserID = try container.decodeIfPresent(String.self, forKey: .reviewerUserID)
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        autoDraftSkipSenders = try container.decodeIfPresent(String.self, forKey: .autoDraftSkipSenders) ?? ""
        dailyLimit = try container.decodeIfPresent(Int.self, forKey: .dailyLimit) ?? 25
    }
}

/// `GET /api/v1/agent/settings?mailboxId=`.
public struct AgentSettingsResponse: Decodable, Sendable, Equatable {
    public struct Provider: Decodable, Sendable, Equatable {
        public var kind: String
        public var model: String?
    }

    public struct Reviewer: Decodable, Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var email: String
    }

    public var settings: AgentMailboxSettings
    public var models: [String]
    /// The caller may change these settings (manage rights in the mailbox).
    public var canManage: Bool
    public var providerConfigured: Bool
    public var provider: Provider?
    /// Auto-drafts cannot be turned on while the out-of-office reply is on.
    public var autoReplyEnabled: Bool
    public var reviewers: [Reviewer]
}

/// What the composer's rewrite menu offers (`POST /api/v1/agent/rewrite`).
public enum AgentRewriteAction: String, Codable, Sendable, CaseIterable {
    case improve, shorten, expand, formal, friendly, fix, translate
}

/// "Write with AI": a new body from an instruction, or the draft revised by it.
public enum AgentComposeMode: String, Codable, Sendable {
    case write, revise
}

/// The answer of `POST /api/v1/agent/compose`. `subject` only when a new mail with an empty subject was written.
public struct AgentComposition: Codable, Sendable, Equatable {
    public var subject: String?
    public var body: String

    public init(subject: String?, body: String) {
        self.subject = subject
        self.body = body
    }
}
