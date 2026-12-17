/// Sender identity id: `<mailboxId>~<lowercased address>` (`ids.ts` `identityId`).
public struct IdentityID: Hashable, Sendable {
    public var mailboxId: String
    public var address: String

    public init(mailboxId: String, address: String) {
        self.mailboxId = mailboxId
        self.address = address.lowercased()
    }

    public var encoded: String {
        "\(mailboxId)~\(address)"
    }

    /// Splits at the first `~`; the address may contain further `~`.
    /// Returns nil when either part is missing.
    public init?(encoded: String) {
        guard let index = encoded.firstIndex(of: "~") else { return nil }
        let mailboxId = String(encoded[..<index])
        let address = String(encoded[encoded.index(after: index)...])
        guard !mailboxId.isEmpty, !address.isEmpty else { return nil }
        self.mailboxId = mailboxId
        self.address = address
    }
}

extension IdentityID: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let id = IdentityID(encoded: string) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Malformed identity id: \(string)")
        }
        self = id
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(encoded)
    }
}

public struct Identity: Hashable, Codable, Sendable, Identifiable {
    public var id: IdentityID
    public var name: String
    public var email: String
    public var replyTo: [EmailAddress]?
    public var bcc: [EmailAddress]?
    public var textSignature: String
    public var htmlSignature: String
    public var mayDelete: Bool

    public init(
        id: IdentityID, name: String, email: String, replyTo: [EmailAddress]? = nil, bcc: [EmailAddress]? = nil,
        textSignature: String = "", htmlSignature: String = "", mayDelete: Bool = false
    ) {
        self.id = id
        self.name = name
        self.email = email
        self.replyTo = replyTo
        self.bcc = bcc
        self.textSignature = textSignature
        self.htmlSignature = htmlSignature
        self.mayDelete = mayDelete
    }
}
