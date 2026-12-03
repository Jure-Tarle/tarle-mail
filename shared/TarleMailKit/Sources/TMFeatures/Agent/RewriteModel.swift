import Foundation
import Observation
import TMServerAPI

/// "Rewrite with AI" in the composer (`POST /api/v1/agent/rewrite`). The suggestion replaces nothing by itself: the
/// composer shows it and the user takes it with ``accept()`` or drops it.
@Observable
@MainActor
public final class RewriteModel {
    public enum State: Equatable, Sendable {
        case idle
        case working(AgentRewriteAction)
        case suggestion(original: String, rewritten: String, action: AgentRewriteAction)
        case failed(String)
    }

    /// The longest passage the server takes.
    public nonisolated static let maxLength = 20_000

    public private(set) var state: State = .idle

    @ObservationIgnored private let api: AgentAPI
    @ObservationIgnored private let mailboxID: String
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(api: AgentAPI, mailboxID: String) {
        self.api = api
        self.mailboxID = mailboxID
    }

    /// Whether `text` can be rewritten (not empty, not too long).
    public nonisolated static func canRewrite(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && text.count <= maxLength
    }

    /// How many leading characters of `text` the user wrote: a reply or forward ends with what the composer opened
    /// with (signature, quoted original), which is not rewritten while it is still unchanged at the end.
    public nonisolated static func ownLength(of text: String, openedWith baseline: String) -> Int {
        guard !baseline.isEmpty, text.hasSuffix(baseline) else { return text.count }
        return text.count - baseline.count
    }

    /// Asks for a rewrite of `text`. `language` is the target language for ``AgentRewriteAction/translate``.
    public func rewrite(_ text: String, action: AgentRewriteAction, language: String? = nil) async {
        guard Self.canRewrite(text) else { return }
        task?.cancel()
        state = .working(action)
        let api = api
        let mailboxID = mailboxID
        let work = Task { [weak self] in
            do {
                let rewritten = try await api.rewrite(mailboxID: mailboxID, text: text, action: action, language: language)
                guard !Task.isCancelled else { return }
                self?.state = .suggestion(original: text, rewritten: rewritten, action: action)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .failed(AgentChatModel.message(for: error))
            }
        }
        task = work
        await work.value
    }

    /// The text that replaces the original, and back to idle.
    public func accept() -> String? {
        guard case .suggestion(_, let rewritten, _) = state else { return nil }
        state = .idle
        return rewritten
    }

    public func dismiss() {
        task?.cancel()
        task = nil
        state = .idle
    }
}
