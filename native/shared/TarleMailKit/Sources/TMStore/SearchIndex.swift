import Foundation
import GRDB
import TMModel

/// Text normalisation shared by indexing and querying. The `unicode61 remove_diacritics 2` tokenizer folds case and
/// diacritics (ü to u) but not ß, so ß is spelled out here; with that, "Grüße", "grusse" and "Grü" all match.
enum SearchText {
    static func fold(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "ẞ", with: "SS")
    }

    /// FTS5 expression where every word of `query` is a prefix term and all must match, or nil if `query` has no word.
    static func matchExpression(for query: String) -> String? {
        let words = fold(query).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        return words.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    static func addresses(_ addresses: [EmailAddress]) -> String {
        addresses.map { [$0.name, $0.email].compactMap { $0 }.joined(separator: " ") }.joined(separator: " ")
    }
}

extension AccountStore {
    /// Full-text search over sender, recipients, subject, preview and body text. Every word is matched as a prefix;
    /// newest email first.
    public func search(_ query: String, limit: Int = 50) async throws -> [EmailSummary] {
        guard let match = SearchText.matchExpression(for: query) else { return [] }
        return try await database.read { db in
            try Row.fetchAll(
                db,
                sql: EmailSummary.selectSQL + """
                     WHERE email.rowid IN (SELECT rowid FROM email_fts WHERE email_fts MATCH ?)
                    ORDER BY email.receivedAt DESC, email.id DESC LIMIT ?
                    """,
                arguments: [match, limit]
            ).map(EmailSummary.init(row:))
        }
    }

    /// Rebuilds the index rows of `emailIds` from the email and body tables. Call after every change to their
    /// searchable columns, inside the same transaction. `email_fts` rowids are `email.rowid`.
    static func reindex(_ db: Database, emailIds: [String]) throws {
        for id in emailIds {
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT email.rowid AS rid, email.fromAddresses, email.toAddresses, email.ccAddresses, email.subject,
                           email.preview, email_body.text
                    FROM email LEFT JOIN email_body ON email_body.emailId = email.id WHERE email.id = ?
                    """,
                arguments: [id])
            else { continue }
            let from: [EmailAddress] = try JSONColumn.decode(row["fromAddresses"])
            let to: [EmailAddress] = try JSONColumn.decode(row["toAddresses"])
            let cc: [EmailAddress] = try JSONColumn.decode(row["ccAddresses"])
            let rowid: Int64 = row["rid"]
            try db.execute(sql: "DELETE FROM email_fts WHERE rowid = ?", arguments: [rowid])
            try db.execute(
                sql: #"INSERT INTO email_fts (rowid, "from", "to", subject, preview, body) VALUES (?, ?, ?, ?, ?, ?)"#,
                arguments: [
                    rowid, SearchText.fold(SearchText.addresses(from)), SearchText.fold(SearchText.addresses(to + cc)),
                    SearchText.fold(row["subject"] ?? ""), SearchText.fold(row["preview"]),
                    SearchText.fold(row["text"] ?? ""),
                ])
        }
    }
}
