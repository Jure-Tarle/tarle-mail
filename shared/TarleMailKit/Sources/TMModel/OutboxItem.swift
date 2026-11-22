import Foundation

public enum OutboxKind: String, Hashable, Codable, Sendable {
    case setKeywords, move, delete, saveDraft, send
}

/// One queued mutation (plans/03 section 5, rule 1).
public enum OutboxPayload: Hashable, Codable, Sendable {
    case setKeywords(emailId: String, add: Set<Keyword>, remove: Set<Keyword>)
    case move(emailId: String, from: String, to: String)
    case delete(emailId: String)
    case saveDraft(Draft)
    /// Sent once `sendAfter` has passed (undo-send delay).
    case send(Draft, sendAfter: Date)
}

public enum OutboxState: String, Hashable, Codable, Sendable {
    case pending
    case inFlight
    case failed
}

public struct OutboxItem: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var payload: OutboxPayload
    public var createdAt: Date
    public var attempts: Int
    public var state: OutboxState

    public var kind: OutboxKind {
        switch payload {
        case .setKeywords: .setKeywords
        case .move: .move
        case .delete: .delete
        case .saveDraft: .saveDraft
        case .send: .send
        }
    }

    public init(id: UUID = UUID(), payload: OutboxPayload, createdAt: Date, attempts: Int = 0, state: OutboxState = .pending) {
        self.id = id
        self.payload = payload
        self.createdAt = createdAt
        self.attempts = attempts
        self.state = state
    }
}
