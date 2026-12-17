import Foundation
import Observation
import TMServerAPI

/// Review and send of an assistant draft (`/api/v1/agent/approvals`). The server keeps a snapshot; ``send()`` sends
/// exactly that snapshot, and fails if the draft changed in between. This is the only way an assistant draft leaves.
@Observable
@MainActor
public final class AgentReviewModel {
    public enum State: Equatable, Sendable {
        case loading
        case ready(AgentApproval)
        case sending(AgentApproval)
        case sent(scheduled: Bool)
        /// The draft changed after the review began, or the review expired. Review the draft as it is now.
        case outdated
        case failed(String)
    }

    public private(set) var state: State = .loading
    /// Why the last ``send()`` failed; the review stays open so the user can try again.
    public private(set) var sendFailure: String?

    @ObservationIgnored private let api: AgentAPI
    @ObservationIgnored private var approvalID: String?
    @ObservationIgnored private let draftID: String?
    @ObservationIgnored private let revision: Int?

    /// For a review the assistant already asked for (a `reviewUrl` in the chat).
    public init(api: AgentAPI, approvalID: String) {
        self.api = api
        self.approvalID = approvalID
        draftID = nil
        revision = nil
    }

    /// For an assistant draft: freezes this revision for review first.
    public init(api: AgentAPI, draftID: String, revision: Int) {
        self.api = api
        approvalID = nil
        self.draftID = draftID
        self.revision = revision
    }

    /// The draft under review, for "Open draft" when the review is outdated.
    public var reviewedDraftID: String? {
        switch state {
        case .ready(let approval), .sending(let approval): approval.draftID ?? draftID
        default: draftID
        }
    }

    public func load() async {
        state = .loading
        sendFailure = nil
        do {
            if approvalID == nil, let draftID, let revision {
                approvalID = try await api.createApproval(draftID: draftID, revision: revision).approvalID
            }
            guard let approvalID else {
                state = .outdated
                return
            }
            let approval = try await api.approval(id: approvalID)
            if approval.status == "sent" {
                state = .sent(scheduled: false)
            } else if approval.stale || approval.snapshot == nil || approval.status != "pending" {
                state = .outdated
            } else {
                state = .ready(approval)
            }
        } catch APIError.conflict {
            state = .outdated
        } catch {
            state = .failed(AgentChatModel.message(for: error))
        }
    }

    /// Sends (or schedules) the reviewed snapshot.
    public func send() async {
        guard case .ready(let approval) = state else { return }
        state = .sending(approval)
        sendFailure = nil
        do {
            let result = try await api.confirmApproval(id: approval.approvalID)
            state = .sent(scheduled: result.scheduled ?? false)
        } catch APIError.conflict {
            state = .outdated
        } catch {
            sendFailure = AgentChatModel.message(for: error)
            state = .ready(approval)
        }
    }
}
