import Foundation
import TMNetworking

public enum ServerDiscoveryResult: Equatable, Sendable {
    /// The origin (scheme, host, port) of a Tarle Mail server.
    case tarleMailServer(URL)
    /// Reachable, but not answering like Tarle Mail.
    case notTarleMail
    case unreachable(URLError.Code)
}

/// Finds out whether an address is a Tarle Mail server, without sending any credential.
public struct ServerDiscovery: Sendable {
    private let transport: any AuthTransport

    public init(transport: any AuthTransport = URLSessionAuthTransport()) {
        self.transport = transport
    }

    /// Turns what the user typed (`mail.example.com`, `https://mail.example.com/inbox`) into an origin URL.
    /// Throws ``AuthError/invalidServerAddress`` or ``AuthError/insecureServer`` (http, except to a loopback host in debug builds).
    public static func normalize(_ input: String) throws(AuthError) -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(), !host.isEmpty
        else { throw .invalidServerAddress }
        components.scheme = scheme
        components.host = host
        components.user = nil
        components.password = nil
        components.path = ""
        components.query = nil
        components.fragment = nil
        guard let url = components.url else { throw .invalidServerAddress }
        try TransportSecurity.require(url)
        return url
    }

    /// Guesses for the server address from an email address, most likely first: `mail.<domain>`, then `<domain>`.
    /// A heuristic only: the caller still probes them with ``discover(_:)``.
    public static func suggestions(forEmail email: String) -> [URL] {
        guard let at = email.lastIndex(of: "@") else { return [] }
        let domain = email[email.index(after: at)...].trimmingCharacters(in: .whitespaces).lowercased()
        guard domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix(".") else { return [] }
        return ["mail." + domain, domain].compactMap { try? normalize($0) }
    }

    /// Probes `/.well-known/jmap` without credentials. Tarle Mail answers `301` to its `/jmap/session`, or
    /// `401` with a `WWW-Authenticate` challenge naming "Tarle Mail JMAP".
    public func discover(_ input: String) async throws -> ServerDiscoveryResult {
        let base = try Self.normalize(input)
        let probe = base.appending(path: ".well-known/jmap")
        let response: HTTPResponse
        do {
            response = try await transport.send(HTTPRequest(url: probe, headers: ["Accept": "application/json"]))
        } catch let error as AuthError {
            if case .transport(let code) = error { return .unreachable(code) }
            return .notTarleMail
        }
        return Self.isTarleMail(response, probe: probe) ? .tarleMailServer(base) : .notTarleMail
    }

    private static func isTarleMail(_ response: HTTPResponse, probe: URL) -> Bool {
        switch response.status {
        case 301:
            guard let location = response.header("location"), let target = URL(string: location, relativeTo: probe)?.absoluteURL
            else { return false }
            return target.host()?.lowercased() == probe.host()?.lowercased() && target.path == "/jmap/session"
        case 401:
            return response.header("www-authenticate")?.contains("Tarle Mail JMAP") == true
        default:
            return false
        }
    }
}
