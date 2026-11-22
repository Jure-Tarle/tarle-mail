import Foundation
import Observation
import TMServerAPI

/// The reminders that came due without a reply (`GET /api/v1/follow-ups`), for the section on top of All Inboxes.
@MainActor
@Observable
public final class DueFollowUpsModel {
    public let session: AccountSession
    public private(set) var items: [DueFollowUp] = []
    public private(set) var failure: LoadFailure?

    public init(session: AccountSession) {
        self.session = session
    }

    public func load() async {
        guard session.features.extras else { return }
        do {
            items = try await session.services.api.mailExtras.followUps()
            failure = nil
        } catch {
            failure = LoadFailure(error)
        }
    }

    /// Both return why the call failed, nil when it worked.
    public func dismiss(_ item: DueFollowUp) async -> LoadFailure? {
        await run(removing: item) { try await $0.dismissFollowUp(id: item.id) }
    }

    public func snooze(_ item: DueFollowUp, days: Int) async -> LoadFailure? {
        await run(removing: item) { try await $0.snoozeFollowUp(id: item.id, days: days) }
    }

    private func run(removing item: DueFollowUp, _ call: (MailExtrasAPI) async throws -> Void) async -> LoadFailure? {
        do {
            try await call(session.services.api.mailExtras)
            items.removeAll { $0.id == item.id }
            return nil
        } catch {
            return LoadFailure(error)
        }
    }
}

/// How long to wait for a reply, as the composer and the conversation menu offer it. The raw value is the days.
public enum FollowUpChoice: Int, CaseIterable, Identifiable, Sendable {
    case tomorrow = 1
    case threeDays = 3
    case oneWeek = 7
    case twoWeeks = 14

    public var id: Int { rawValue }

    /// Arms the reminder on the sent message `messageID`. Returns why it failed, nil when it worked.
    @MainActor
    public func arm(messageID: String, session: AccountSession) async -> LoadFailure? {
        do {
            _ = try await session.services.api.mailExtras.setFollowUp(messageID: messageID, days: rawValue)
            return nil
        } catch {
            return LoadFailure(error)
        }
    }
}
