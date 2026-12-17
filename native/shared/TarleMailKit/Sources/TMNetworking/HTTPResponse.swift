import Foundation

public struct HTTPResponse: Sendable {
    public let status: Int
    /// Header names are lowercased; look them up with ``header(_:)``.
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }) { _, last in last }
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public func decode<T: Decodable>(_ type: T.Type = T.self) throws(HTTPError) -> T {
        do {
            return try JSONCoding.decoder().decode(type, from: body)
        } catch {
            throw HTTPError.decoding(String(describing: error))
        }
    }
}
