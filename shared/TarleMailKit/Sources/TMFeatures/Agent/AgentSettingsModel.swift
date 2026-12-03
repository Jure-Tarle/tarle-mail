import Foundation
import Observation
import TMServerAPI

/// The assistant settings of one mailbox (`/api/v1/agent/settings`) and the caller's automatic reply drafts in it
/// (`/api/v1/agent/jobs`). Only people with manage rights change settings; everyone sees their own jobs.
@MainActor
public final class AgentSettingsModel {
    public let loadable: Loadable<AgentSettingsResponse>
    public let jobs: Loadable<[AgentJob]>
    private let api: AgentAPI
    private let mailboxID: String

    public init(api: AgentAPI, mailboxID: String) {
        self.api = api
        self.mailboxID = mailboxID
        loadable = Loadable { try await api.settings(mailboxID: mailboxID) }
        jobs = Loadable { try await api.jobs(mailboxID: mailboxID) }
    }

    /// Saves `settings` and keeps them as the new value. Returns whether it worked.
    @discardableResult
    public func save(_ settings: AgentMailboxSettings) async -> Bool {
        guard let current = loadable.value, current.canManage else { return false }
        return await loadable.save {
            try await api.saveSettings(settings)
            var next = current
            next.settings = settings
            return next
        }
    }

    /// Queues a failed job again, then reloads the list.
    @discardableResult
    public func retry(_ job: AgentJob) async -> Bool {
        let api = api
        let mailboxID = mailboxID
        return await jobs.save {
            try await api.retryJob(id: job.id)
            return try await api.jobs(mailboxID: mailboxID)
        }
    }
}
