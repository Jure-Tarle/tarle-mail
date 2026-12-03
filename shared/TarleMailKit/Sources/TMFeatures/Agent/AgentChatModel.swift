import Foundation
import Observation
import TMServerAPI

/// Where a link in an assistant result leads. The server writes web paths; the apps open their own screens.
public enum AgentLink: Equatable, Sendable {
    case message(id: String)
    case draft(id: String)
    /// Review and send an assistant draft.
    case review(approvalID: String)
    /// Anything the apps have no screen for (calendar confirmations): open the web app at this path.
    case web(path: String)

    public init(path: String) {
        let parts = path.split(separator: "?", maxSplits: 1)[0].split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        switch parts.count {
        case 2 where parts[0] == "drafts": self = .draft(id: parts[1])
        case 2 where ["inbox", "sent", "archived", "spam", "trash", "starred", "snoozed", "scheduled"].contains(parts[0]): self = .message(id: parts[1])
        case 3 where parts[0] == "agent" && parts[1] == "review": self = .review(approvalID: parts[2])
        default: self = .web(path: path)
        }
    }

    /// A link the model wrote into an answer. Answers can be steered by the mail the assistant read, so only a path, or
    /// an https link to the user's own server (same host and port), opens; anything else (another site, `http`,
    /// `javascript:`, `mailto:`) gives nil and the tap does nothing.
    public init?(answerURL url: URL, server: URL) {
        let path: String
        if url.scheme == nil, url.host() == nil {
            guard url.relativeString.hasPrefix("/"), !url.relativeString.hasPrefix("//") else { return nil }
            path = url.relativeString
        } else {
            guard url.scheme?.lowercased() == "https", server.scheme?.lowercased() == "https",
                let host = url.host()?.lowercased(), host == server.host()?.lowercased(),
                url.port == server.port, url.user() == nil
            else { return nil }
            let query = url.query(percentEncoded: true).map { "?\($0)" } ?? ""
            path = url.path(percentEncoded: true) + query
        }
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\") else { return nil }
        self.init(path: path)
    }

    /// The page on the user's own server for a ``web(path:)`` link; nil for anything that is not a plain path there.
    public func webURL(server: URL) -> URL? {
        guard case .web(let path) = self, path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\") else { return nil }
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false),
            let relative = URLComponents(string: path)
        else { return nil }
        components.percentEncodedPath = relative.percentEncodedPath
        components.percentEncodedQuery = relative.percentEncodedQuery
        components.fragment = nil
        return components.url
    }
}

/// The assistant chat of one mailbox (`/api/v1/agent/chat`). Answers stream in; tool calls show as cards. Actions that
/// change mail wait for the user's ``confirm(_:)``; drafts are saved, never sent. Messages written while an answer
/// streams wait in ``queued`` and go out one after another, like the web panel.
@Observable
@MainActor
public final class AgentChatModel {
    public enum Availability: Equatable, Sendable {
        case unknown
        case available
        /// The administrator turned the assistant off.
        case turnedOff
        /// The key has no `agent` scope (signed in before the assistant existed).
        case needsSignIn
        case failed(LoadFailure)
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case user(String)
            case assistant(String)
            case tool(ToolCard)
            case error(String)
        }

        public let id: String
        public var kind: Kind
    }

    public struct ToolCard: Equatable, Sendable {
        public enum Confirmation: Equatable, Sendable {
            /// Nothing to confirm.
            case none
            case waiting
            case confirming
            case confirmed
            case failed(String)
        }

        public var name: String
        public var state: AgentToolEvent.State
        public var result: AgentToolResult?
        public var recordID: String?
        public var confirmation: Confirmation

        /// The draft this tool saved or changed, with its revision, for "Open" and "Review and send".
        public var draft: (id: String, revision: Int)? {
            guard state == .complete, let id = result?.draftID else { return nil }
            return (id, result?.revision ?? result?.expectedRevision ?? 1)
        }
    }

    public private(set) var availability: Availability = .unknown
    public private(set) var items: [Item] = []
    public private(set) var isResponding = false
    public private(set) var queued: [String] = []
    public private(set) var conversationID: String?
    public private(set) var conversations: [AgentConversation] = []
    /// The `mailboxID` for a chat across all mailboxes the user can read (counts, search; changes act in each mail's
    /// own mailbox).
    public nonisolated static let allMailboxes = "all"

    public var mailboxID: String {
        didSet { if mailboxID != oldValue { startNewConversation() } }
    }
    /// The mail the user has open; the assistant reads it when asked about "this mail".
    public var currentMessageID: String?

    @ObservationIgnored private let api: AgentAPI
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var nextID = 0

    public init(api: AgentAPI, mailboxID: String, currentMessageID: String? = nil) {
        self.api = api
        self.mailboxID = mailboxID
        self.currentMessageID = currentMessageID
    }

    public func checkAvailability() async {
        do {
            availability = try await api.availability() ? .available : .turnedOff
        } catch APIError.forbidden {
            availability = .needsSignIn
        } catch {
            availability = .failed(LoadFailure(error))
        }
    }

    // MARK: Sending

    /// Sends `text`, or queues it while an answer is still streaming.
    public func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if isResponding {
            queued.append(String(trimmed.prefix(4_000)))
            return
        }
        start(String(trimmed.prefix(4_000)))
    }

    /// Stops the answer that is streaming and drops queued messages. What arrived so far stays.
    public func stop() {
        queued.removeAll()
        streamTask?.cancel()
    }

    private func start(_ text: String) {
        append(.user(text))
        isResponding = true
        let mailboxID = mailboxID
        let conversationID = conversationID
        let currentMessageID = currentMessageID
        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                let events = try await api.chat(mailboxID: mailboxID, text: text, conversationID: conversationID, currentMessageID: currentMessageID)
                for try await event in events { handle(event) }
            } catch is CancellationError {
                // Stopped by the user.
            } catch APIError.forbidden {
                availability = .needsSignIn
                append(.error(String(localized: "Sign in again to use the assistant.")))
            } catch {
                append(.error(Self.message(for: error)))
            }
            finishTurn()
        }
    }

    private func finishTurn() {
        isResponding = false
        streamTask = nil
        if !queued.isEmpty { start(queued.removeFirst()) }
    }

    func handle(_ event: AgentEvent) {
        switch event {
        case .conversation(let id):
            if conversationID != id { conversationID = id }
        case .text(let text):
            if case .assistant(let current) = items.last?.kind {
                items[items.count - 1].kind = .assistant(current + text)
            } else {
                append(.assistant(text))
            }
        case .reasoning:
            break
        case .reclassify(let text):
            // The streamed text was the model thinking before a tool call, not the answer.
            if case .assistant(let current) = items.last?.kind, current.hasSuffix(text) {
                let rest = String(current.dropLast(text.count))
                if rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items.removeLast() } else { items[items.count - 1].kind = .assistant(rest) }
            }
        case .tool(let tool):
            let pending = tool.state == .complete && tool.result?.isPendingApproval == true && tool.name != "review_draft_send"
            let card = ToolCard(name: tool.name, state: tool.state, result: tool.result, recordID: tool.recordID, confirmation: pending ? .waiting : .none)
            if let index = items.firstIndex(where: { $0.id == "tool-\(tool.id)" }) {
                items[index].kind = .tool(card)
            } else {
                items.append(Item(id: "tool-\(tool.id)", kind: .tool(card)))
            }
        case .error(let message):
            append(.error(message.isEmpty ? String(localized: "The assistant could not answer.") : message))
        case .done:
            break
        }
    }

    // MARK: Confirmations

    /// Runs the action a card waits for (move, mark read, discard). Nothing changes before this call.
    public func confirm(_ itemID: Item.ID) async {
        guard let index = items.firstIndex(where: { $0.id == itemID }), case .tool(var card) = items[index].kind,
            card.confirmation == .waiting || card.confirmation.isFailure, let recordID = card.recordID
        else { return }
        card.confirmation = .confirming
        items[index].kind = .tool(card)
        do {
            try await api.confirmAction(toolMessageID: recordID)
            card.confirmation = .confirmed
        } catch {
            card.confirmation = .failed(Self.message(for: error))
        }
        if let current = items.firstIndex(where: { $0.id == itemID }) { items[current].kind = .tool(card) }
    }

    // MARK: Conversations

    public func loadConversations() async {
        conversations = (try? await api.conversations(mailboxID: mailboxID)) ?? conversations
    }

    public func startNewConversation() {
        stop()
        items = []
        conversationID = nil
    }

    /// Shows a stored conversation; new messages continue it.
    public func open(_ conversation: AgentConversation) async {
        stop()
        do {
            let rows = try await api.history(conversationID: conversation.id, mailboxID: mailboxID)
            conversationID = conversation.id
            items = rows.compactMap(Self.item)
        } catch {
            items = [Item(id: "error-history", kind: .error(Self.message(for: error)))]
        }
    }

    public func delete(_ conversation: AgentConversation) async {
        try? await api.deleteConversation(id: conversation.id)
        conversations.removeAll { $0.id == conversation.id }
        if conversationID == conversation.id { startNewConversation() }
    }

    private static func item(_ row: AgentHistoryMessage) -> Item? {
        switch row.role {
        case .user: return Item(id: row.id, kind: .user(row.content))
        case .assistant: return Item(id: row.id, kind: .assistant(row.content))
        case .tool:
            guard let name = row.toolName, name != AgentHistoryMessage.reasoningToolName else { return nil }
            let result = AgentToolResult.parse(row.content)
            // A stored action is confirmed once its row says so; an old pending one can still be confirmed.
            let confirmation: ToolCard.Confirmation = result?.isPendingApproval == true && name != "review_draft_send"
                ? .waiting : result?.status == "approved" ? .confirmed : .none
            return Item(id: row.id, kind: .tool(ToolCard(name: name, state: .complete, result: result, recordID: row.id, confirmation: confirmation)))
        }
    }

    // MARK: Helpers

    private func append(_ kind: Item.Kind) {
        nextID += 1
        items.append(Item(id: "local-\(nextID)", kind: kind))
    }

    static func message(for error: any Error) -> String {
        switch LoadFailure(error) {
        case .offline: String(localized: "The assistant needs an internet connection.")
        case .unauthorized: String(localized: "Sign in again to use the assistant.")
        case .forbidden: String(localized: "You are not allowed to do this in this mailbox.")
        case .notFound: String(localized: "Not found.")
        case .failed(let message): message
        }
    }
}

extension AgentChatModel.ToolCard.Confirmation {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

extension AgentChatModel.ToolCard {
    /// What the card says the tool did, or is doing while it runs.
    public var title: String {
        let running = state == .running
        switch name {
        case "search_emails", "list_emails": return running ? String(localized: "Searching mail…") : String(localized: "Searched mail")
        case "get_email", "get_thread": return running ? String(localized: "Reading mail…") : String(localized: "Read mail")
        case "email_stats": return running ? String(localized: "Counting mail…") : String(localized: "Counted mail")
        case "draft_email", "draft_reply": return running ? String(localized: "Writing a draft…") : String(localized: "Draft saved")
        case "edit_draft": return running ? String(localized: "Changing the draft…") : String(localized: "Draft changed")
        case "review_draft_send": return running ? String(localized: "Preparing the review…") : String(localized: "Ready to review and send")
        case "move_email", "move_emails": return confirmation == .confirmed ? String(localized: "Moved") : String(localized: "Move mail?")
        case "mark_email_read": return confirmation == .confirmed ? String(localized: "Marked") : String(localized: "Change read status?")
        case "discard_draft": return confirmation == .confirmed ? String(localized: "Draft discarded") : String(localized: "Discard the draft?")
        case "show_visual": return result?.visual?.title ?? String(localized: "Chart")
        default: return running ? String(localized: "Working…") : String(localized: "Done")
        }
    }

    /// SF Symbol for the card.
    public var symbol: String {
        switch name {
        case "search_emails", "list_emails": "magnifyingglass"
        case "get_email", "get_thread": "envelope.open"
        case "email_stats", "show_visual": "chart.bar"
        case "draft_email", "draft_reply", "edit_draft": "square.and.pencil"
        case "review_draft_send": "paperplane"
        case "move_email", "move_emails": "folder"
        case "mark_email_read": "envelope.badge"
        case "discard_draft": "trash"
        default: "sparkles"
        }
    }

    /// Where "Review and send" leads: the approval the tool already created, or the draft to freeze for review.
    public var review: AgentReviewTarget? {
        guard state == .complete else { return nil }
        if let approvalID = result?.approvalID, name == "review_draft_send" { return .approval(approvalID) }
        if let draft { return .draft(id: draft.id, revision: draft.revision) }
        return nil
    }
}

/// What a review sheet opens with.
public enum AgentReviewTarget: Hashable, Sendable, Identifiable {
    case approval(String)
    case draft(id: String, revision: Int)

    public var id: String {
        switch self {
        case .approval(let id): "approval-\(id)"
        case .draft(let id, let revision): "draft-\(id)-\(revision)"
        }
    }
}

extension AgentReviewModel {
    public convenience init(api: AgentAPI, target: AgentReviewTarget) {
        switch target {
        case .approval(let id): self.init(api: api, approvalID: id)
        case .draft(let id, let revision): self.init(api: api, draftID: id, revision: revision)
        }
    }
}
