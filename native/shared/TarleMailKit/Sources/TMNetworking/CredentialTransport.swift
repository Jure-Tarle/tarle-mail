import Foundation

/// Where a key or password may be sent: over https, and in debug builds also over plain http to a loopback
/// host (the local contract tests against http://localhost:3000). Release builds send credentials over https only.
public enum CredentialTransport {
    #if DEBUG
    public static let allowsLoopbackHTTP = true
    #else
    public static let allowsLoopbackHTTP = false
    #endif

    public static func isAllowed(_ url: URL, allowingLoopbackHTTP: Bool = allowsLoopbackHTTP) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        return allowingLoopbackHTTP && isLoopback(url)
    }

    static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1"].contains(host)
    }
}
