import Foundation
import TMModel
import TMServerAPI
import TMStore

/// Reads message pages for a ``MailSelection`` from the cache. The store pages one mailbox at a time, so the unified
/// views merge the pages of their mailboxes; each page is the next `limit` emails after a cursor, newest first.
struct MessageFeed: Sendable {
    let store: AccountStore

    /// The JMAP mailboxes a selection reads; nil for the views that come from the server.
    static func sources(for selection: MailSelection, mailboxes: [Mailbox]) -> [String]? {
        func with(_ role: SystemRole) -> [String] { mailboxes.filter { $0.role == role }.map(\.id).sorted() }
        switch selection {
        case .mailbox(let id): return [id]
        case .allInboxes: return with(.inbox)
        case .drafts: return with(.drafts)
        case .sent: return with(.sent)
        case .flagged: return mailboxes.map(\.id).sorted()
        case .snoozed, .scheduled: return nil
        }
    }

    /// Up to `limit` emails after `cursor`. With a `keyword` only emails that carry it count, which the store cannot
    /// filter: each mailbox is scanned in chunks until it has given `limit` matches or ends.
    func page(sources: [String], keyword: Keyword?, after cursor: EmailCursor?, limit: Int) async throws -> [EmailSummary] {
        var merged: [EmailSummary] = []
        for source in sources {
            merged += try await collect(from: source, keyword: keyword, after: cursor, limit: limit)
        }
        var seen: Set<String> = []
        return merged
            .sorted { ($0.receivedAt, $0.id) > ($1.receivedAt, $1.id) }
            .filter { seen.insert($0.id).inserted }
            .prefix(limit).map { $0 }
    }

    private func collect(from mailbox: String, keyword: Keyword?, after cursor: EmailCursor?, limit: Int) async throws -> [EmailSummary] {
        guard let keyword else { return try await store.emails(inMailbox: mailbox, before: cursor, limit: limit) }
        var matches: [EmailSummary] = []
        var position = cursor
        let chunk = max(limit * 2, 100)
        while matches.count < limit {
            let batch = try await store.emails(inMailbox: mailbox, before: position, limit: chunk)
            matches += batch.filter { $0.keywords.contains(keyword) }
            guard batch.count == chunk, let last = batch.last else { break }
            position = EmailCursor(last)
        }
        return Array(matches.prefix(limit))
    }
}

extension EmailSummary {
    var isUnread: Bool { !keywords.contains(.seen) }
    var isFlagged: Bool { keywords.contains(.flagged) }

    /// A row of the server-side lists (snoozed, scheduled) as a summary. REST rows carry no JMAP mailbox id.
    init(listed message: ListedMessage) {
        var keywords: Set<Keyword> = []
        if message.read { keywords.insert(.seen) }
        if message.starred { keywords.insert(.flagged) }
        self.init(
            id: message.id, threadId: message.threadId ?? message.id, mailboxIds: message.mailboxId.map { [$0] } ?? [],
            keywords: keywords, from: EmailAddress.parseList(message.fromAddr), to: EmailAddress.parseList(message.toAddr),
            subject: message.subject, receivedAt: message.scheduledAt ?? message.createdAt, preview: message.snippet ?? "")
    }
}
