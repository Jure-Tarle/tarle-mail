import Foundation
import Observation
import TMServerAPI

/// "Write with AI" in the composer (`POST /api/v1/agent/compose`): the user types or dictates what the mail should
/// say. An empty draft is written new, a draft with text is revised. Each answer is kept as a version the user can edit,
/// refine further or flip back to, as in Gmail's "Help me write". The result replaces nothing by itself.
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
    /// The suggestions so far, oldest first; `index` is the one on screen.
    public private(set) var versions: [AgentComposition] = []
    public private(set) var index = 0

    public var current: AgentComposition? { versions.indices.contains(index) ? versions[index] : nil }

    @ObservationIgnored private let api: AgentAPI
    @ObservationIgnored private let mailboxID: String
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastMode: AgentComposeMode = .write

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
                self?.add(answer, mode: mode)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .failed(AgentChatModel.message(for: error))
            }
        }
        task = work
        await work.value
    }

    /// Revises the version on screen (with the user's edits) by `instruction`; the answer becomes a new version.
    public func refine(_ instruction: String, subject: String, context: String) async {
        guard let current else { return }
        await write(instruction, draft: current.body, subject: subject, context: context)
    }

    /// The user changed the text of the version on screen.
    public func edit(_ body: String) {
        guard versions.indices.contains(index) else { return }
        versions[index].body = body
    }

    /// Shows another version (also coming back from a new instruction); out-of-range numbers are ignored.
    public func show(_ version: Int) {
        guard versions.indices.contains(version) else { return }
        index = version
        if case .working = state { return }
        state = .result(versions[version], mode: lastMode)
    }

    /// The version on screen to put in the composer, with the subject of the first written one; back to idle.
    public func accept() -> AgentComposition? {
        guard var composition = current else { return nil }
        composition.subject = versions.lazy.compactMap(\.subject).first
        dismiss()
        return composition
    }

    /// Back to the instruction, keeping the versions (a new instruction adds to them, like Gmail's "Recreate").
    public func backToInstruction() {
        task?.cancel()
        task = nil
        state = .idle
    }

    public func dismiss() {
        backToInstruction()
        versions = []
        index = 0
    }

    private func add(_ answer: AgentComposition, mode: AgentComposeMode) {
        versions.append(answer)
        index = versions.count - 1
        lastMode = mode
        state = .result(answer, mode: mode)
    }
}
