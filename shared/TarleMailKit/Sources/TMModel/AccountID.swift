/// Identifies a Tarle Mail account on one server. Equals the JMAP `accountId`.
public struct AccountID: RawRepresentable, Hashable, Codable, Sendable {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}
