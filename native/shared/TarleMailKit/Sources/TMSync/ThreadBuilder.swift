import Foundation
import TMModel

extension ThreadSummary {
    /// The summary of `thread` from its emails; nil when none of them is known. Participants are the senders in
    /// delivery order, each address once.
    static func make(_ thread: ServerThread, emails: [String: EmailSummary]) -> ThreadSummary? {
        let members = thread.emailIds.compactMap { emails[$0] }
        guard let latest = members.map(\.receivedAt).max() else { return nil }
        var participants: [EmailAddress] = []
        var seen: Set<String> = []
        for address in members.flatMap(\.from) where seen.insert(address.email.lowercased()).inserted {
            participants.append(address)
        }
        return ThreadSummary(
            id: thread.id, emailIds: thread.emailIds, subject: members.first?.subject, participants: participants,
            latestReceivedAt: latest, unreadCount: members.filter { !$0.keywords.contains(.seen) }.count,
            hasAttachment: members.contains(where: \.hasAttachment)
        )
    }
}

/// Created, updated and destroyed ids over several `*/changes` pages, coalesced.
struct ChangeAccumulator {
    private(set) var changed: Set<String> = []
    private(set) var destroyed: Set<String> = []

    var isEmpty: Bool { changed.isEmpty && destroyed.isEmpty }

    mutating func add(_ changes: ChangeSet) {
        for id in changes.created + changes.updated {
            changed.insert(id)
            destroyed.remove(id)
        }
        for id in changes.destroyed {
            changed.remove(id)
            destroyed.insert(id)
        }
    }
}
