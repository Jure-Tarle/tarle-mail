import Foundation

public enum MailError: LocalizedError, Sendable {
    case invalidServerURL
    case untrustedSessionEndpoint
    case missingMailAccount
    case unauthorized
    case httpStatus(Int)
    case badResponse
    case methodError(String)
    case noSenderIdentity
    case missingDraftMailbox
    case failedToCreateDraft(String)
    case failedToSend(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL: return "Bitte eine gültige HTTPS-Adresse des Tarle-Mail-Servers eingeben."
        case .untrustedSessionEndpoint: return "Der JMAP-Server hat eine fremde API-Adresse angegeben."
        case .missingMailAccount: return "Im JMAP-Profil wurde kein Mail-Konto gefunden."
        case .unauthorized: return "Anmeldung fehlgeschlagen. Bitte App-Passwort prüfen."
        case .httpStatus(let code): return "Serverfehler: HTTP \(code)."
        case .badResponse: return "Die Antwort des JMAP-Servers war ungültig."
        case .methodError(let kind): return "JMAP-Fehler: \(kind)."
        case .noSenderIdentity: return "Keine passende Absenderidentität gefunden."
        case .missingDraftMailbox: return "Kein Entwürfe-Ordner für diesen Absender gefunden."
        case .failedToCreateDraft(let message): return "Entwurf konnte nicht gespeichert werden: \(message)."
        case .failedToSend(let message): return "Senden fehlgeschlagen: \(message). Der Entwurf kann auf dem Server verbleiben."
        }
    }
}

public struct MailServer: Sendable {
    public let baseURL: URL
    public let email: String
    public let appPassword: String

    public init(baseURL: URL, email: String, appPassword: String) throws {
        guard let scheme = baseURL.scheme?.lowercased(),
              let host = baseURL.host?.lowercased(), !host.isEmpty,
              (scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host))),
              baseURL.user == nil, baseURL.password == nil,
              !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !appPassword.isEmpty
        else { throw MailError.invalidServerURL }
        self.baseURL = baseURL
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appPassword = appPassword
    }
}

public struct JMAPSession: Decodable, Sendable {
    public let apiUrl: URL
    public let primaryAccounts: [String: String]
    public var mailAccountID: String? { primaryAccounts["urn:ietf:params:jmap:mail"] }
}

public struct Mailbox: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let parentId: String?
    public let role: String?
    public let unreadEmails: Int?
    public let sortOrder: Int?

    public var displayName: String {
        switch role {
        case "inbox": return "Posteingang"
        case "sent": return "Gesendet"
        case "drafts": return "Entwürfe"
        case "archive": return "Archiv"
        case "junk": return "Spam"
        case "trash": return "Papierkorb"
        default: return name
        }
    }
}

public struct MailAddress: Codable, Hashable, Sendable {
    public let name: String?
    public let email: String
    public var displayName: String {
        guard let name, !name.isEmpty else { return email }
        return name
    }
}

public struct BodyPart: Decodable, Sendable {
    public let partId: String?
}

public struct BodyValue: Decodable, Sendable {
    public let value: String
    public let isTruncated: Bool?
}

public struct MailMessage: Decodable, Identifiable, Sendable {
    public let id: String
    public let subject: String?
    public let preview: String?
    public let from: [MailAddress]?
    public let to: [MailAddress]?
    public let receivedAt: String?
    public let keywords: [String: Bool]?
    public let textBody: [BodyPart]?
    public let bodyValues: [String: BodyValue]?

    public var sender: String { from?.first?.displayName ?? "Unbekannt" }
    public var subjectLine: String {
        guard let subject, !subject.isEmpty else { return "(Kein Betreff)" }
        return subject
    }
    public var isUnread: Bool { keywords?["$seen"] != true }
    public var plainText: String {
        for part in textBody ?? [] {
            if let id = part.partId, let body = bodyValues?[id]?.value { return body }
        }
        return preview ?? ""
    }
}

public struct MailIdentity: Decodable, Identifiable, Sendable {
    public let id: String
    public let email: String
    public let name: String?
}

struct JMAPList<T: Decodable>: Decodable { let list: [T] }
struct EmailQueryResult: Decodable { let ids: [String] }
struct DraftSetResult: Decodable {
    let created: [String: DraftCreated]?
    let notCreated: [String: RejectedCreation]?
}
struct DraftCreated: Decodable { let id: String }
struct RejectedCreation: Decodable { let type: String; let description: String? }
struct SubmissionSetResult: Decodable {
    let created: [String: SubmissionCreated]?
    let notCreated: [String: RejectedCreation]?
}
struct SubmissionCreated: Decodable { let id: String }
