/// Blob id: `att~<attachmentId>` (stored attachment), `msg~<messageId>` (raw MIME) or
/// `up~<uploadId>` (client upload), as in `ids.ts`.
public struct BlobRef: Hashable, Sendable {
    public enum Kind: String, Hashable, Codable, Sendable {
        case attachment = "att"
        case message = "msg"
        case upload = "up"
    }

    public var kind: Kind
    public var id: String

    public init(kind: Kind, id: String) {
        self.kind = kind
        self.id = id
    }

    public var encoded: String {
        "\(kind.rawValue)~\(id)"
    }

    /// Splits at the first `~`; the id may contain further `~`. Returns nil for unknown kinds or an empty id.
    public init?(encoded: String) {
        guard let index = encoded.firstIndex(of: "~"),
              let kind = Kind(rawValue: String(encoded[..<index]))
        else { return nil }
        let id = String(encoded[encoded.index(after: index)...])
        guard !id.isEmpty else { return nil }
        self.kind = kind
        self.id = id
    }
}

extension BlobRef: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let ref = BlobRef(encoded: string) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Malformed blob id: \(string)")
        }
        self = ref
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(encoded)
    }
}
