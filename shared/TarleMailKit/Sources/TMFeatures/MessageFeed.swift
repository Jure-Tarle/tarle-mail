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

    /// Up to `limit` emails after `cursor`. With a `keyword` only emails that carry it count; the store answers that
    /// for the whole cache at once, so `sources` only says whether there is anything to read. A `filter` narrows each
    /// mailbox in the store, so a page is still `limit` matching emails.
    func page(
        sources: [String], keyword: Keyword?, filter: MessageListFilter? = nil, after cursor: EmailCursor?, limit: Int
    ) async throws -> [EmailSummary] {
        guard let filter else {
            if let keyword {
                guard !sources.isEmpty else { return [] }
                return try await store.emails(withKeyword: keyword, limit: limit, before: cursor)
            }
            return try await merged(sources: sources, limit: limit) { source in
                try await store.emails(inMailbox: source, before: cursor, limit: limit)
            }
        }
        var required: Set<Keyword> = keyword.map { [$0] } ?? []
        var excluded: Set<Keyword> = []
        switch filter {
        case .unread: excluded.insert(.seen)
        case .flagged: required.insert(.flagged)
        }
        return try await merged(sources: sources, limit: limit) { source in
            try await store.emails(inMailbox: source, with: required, without: excluded, limit: limit, before: cursor)
        }
    }

    /// The newest `limit` of the pages of every source, each email once.
    private func merged(
        sources: [String], limit: Int, read: (String) async throws -> [EmailSummary]
    ) async throws -> [EmailSummary] {
        var merged: [EmailSummary] = []
        for source in sources {
            merged += try await read(source)
        }
        var seen: Set<String> = []
        return merged
            .sorted { ($0.receivedAt, $0.id) > ($1.receivedAt, $1.id) }
            .filter { seen.insert($0.id).inserted }
            .prefix(limit).map { $0 }
    }
}

extension EmailSummary {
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
