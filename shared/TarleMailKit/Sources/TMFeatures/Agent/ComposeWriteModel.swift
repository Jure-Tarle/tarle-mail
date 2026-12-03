import Foundation
import Observation
import TMServerAPI

/// "Write with AI" in the composer (`POST /api/v1/agent/compose`): the user types or dictates what the mail should
/// say. An empty draft is written new, a draft with text is revised. The result replaces nothing by itself.
@Observable
@MainActor
public final class ComposeWriteModel {
    public enum State: Equatable, Sendable {
        case idle
        case working(AgentComposeMode)
        case result(AgentComposition, mode: AgentComposeMode)
        case failed(String)
    }

    /// The server's limits for the instruction, the draft and the quoted mail.
    public nonisolated static let maxInstruction = 4_000
    public nonisolated static let maxDraft = 20_000
    public nonisolated static let maxContext = 12_000

    public private(set) var state: State = .idle

    @ObservationIgnored private let api: AgentAPI
    @ObservationIgnored private let mailboxID: String
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(api: AgentAPI, mailboxID: String) {
        self.api = api
        self.mailboxID = mailboxID
    }

    /// Writes (empty `draft`) or revises (`draft` with text) by `instruction`.
    public func write(_ instruction: String, draft: String, subject: String, context: String) async {
        let instruction = String(instruction.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxInstruction))
        guard !instruction.isEmpty else { return }
        let hasDraft = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let mode: AgentComposeMode = hasDraft ? .revise : .write
        task?.cancel()
        state = .working(mode)
        let api = api
        let mailboxID = mailboxID
        let body = hasDraft ? String(draft.prefix(Self.maxDraft)) : ""
        let subject = String(subject.prefix(500))
        let quoted = String(context.prefix(Self.maxContext))
        let work = Task { [weak self] in
            do {
                let answer = try await api.compose(
                    mailboxID: mailboxID, mode: mode, instruction: instruction, body: body, subject: subject, context: quoted)
                guard !Task.isCancelled else { return }
                self?.state = .result(answer, mode: mode)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .failed(AgentChatModel.message(for: error))
            }
        }
        task = work
        await work.value
    }

    /// The text to put in the composer, and back to idle.
    public func accept() -> AgentComposition? {
        guard case .result(let composition, _) = state else { return nil }
        state = .idle
        return composition
    }

    public func dismiss() {
        task?.cancel()
        task = nil
        state = .idle
    }
}
