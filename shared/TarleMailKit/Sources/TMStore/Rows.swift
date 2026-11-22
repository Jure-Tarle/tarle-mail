import Foundation
import GRDB
import TMModel

/// JSON text columns (address lists, keywords, rights, outbox payloads).
enum JSONColumn {
    static func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func decode<T: Decodable>(_ string: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(string.utf8))
    }
}

/// Dates are stored as seconds since 1970 so ordering and retention maths stay numeric.
extension Date {
    var column: Double { timeIntervalSince1970 }

    init(column: Double) {
        self.init(timeIntervalSince1970: column)
    }
}

extension Mailbox {
    init(row: Row) throws {
        self.init(
            id: row["id"], name: row["name"], parentId: row["parentId"],
            role: (row["role"] as String?).flatMap(SystemRole.init(rawValue:)), sortOrder: row["sortOrder"],
            totalEmails: row["totalEmails"], unreadEmails: row["unreadEmails"],
            myRights: try JSONColumn.decode(row["myRights"])
        )
    }
}

extension EmailSummary {
    /// Select list for ``init(row:)``.
    static let selectSQL = """
        SELECT email.id, email.threadId, email.keywords, email.fromAddresses, email.toAddresses, email.subject,
               email.sentAt, email.receivedAt, email.preview, email.hasAttachment, email.size,
               (SELECT json_group_array(mailboxId) FROM email_mailbox WHERE emailId = email.id) AS mailboxIds
        FROM email
        """

    init(row: Row) throws {
        let mailboxIds: [String] = try JSONColumn.decode(row["mailboxIds"])
        let keywords: [Keyword] = try JSONColumn.decode(row["keywords"])
        self.init(
            id: row["id"], threadId: row["threadId"], mailboxIds: Set(mailboxIds), keywords: Set(keywords),
            from: try JSONColumn.decode(row["fromAddresses"]), to: try JSONColumn.decode(row["toAddresses"]),
            subject: row["subject"], receivedAt: Date(column: row["receivedAt"]),
            sentAt: (row["sentAt"] as Double?).map(Date.init(column:)), preview: row["preview"],
            hasAttachment: row["hasAttachment"], size: row["size"]
        )
    }
}

extension ThreadSummary {
    init(row: Row) throws {
        self.init(
            id: row["id"], emailIds: try JSONColumn.decode(row["emailIds"]), subject: row["subject"],
            participants: try JSONColumn.decode(row["participants"]), latestReceivedAt: Date(column: row["latestReceivedAt"]),
            unreadCount: row["unreadCount"], hasAttachment: row["hasAttachment"]
        )
    }
}

extension Identity {
    init(row: Row) throws {
        guard let id = IdentityID(encoded: row["id"]) else {
            throw DatabaseError(message: "Malformed identity id in database")
        }
        self.init(
            id: id, name: row["name"], email: row["email"],
            replyTo: try (row["replyTo"] as String?).map { try JSONColumn.decode($0) },
            bcc: try (row["bcc"] as String?).map { try JSONColumn.decode($0) },
            textSignature: row["textSignature"], htmlSignature: row["htmlSignature"], mayDelete: row["mayDelete"]
        )
    }
}

/// Splits ids for `IN (?, ?, …)` lists so one statement stays below SQLite's variable limit.
func chunks(of values: [String], size: Int = 500) -> [[String]] {
    stride(from: 0, to: values.count, by: size).map { Array(values[$0..<min($0 + size, values.count)]) }
}

func placeholders(_ count: Int) -> String {
    Array(repeating: "?", count: count).joined(separator: ",")
}
