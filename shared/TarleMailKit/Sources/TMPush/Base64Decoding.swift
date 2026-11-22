import Foundation

enum Base64Decoding {
    /// Decodes standard base64 or base64url, with or without padding, like `fromBase64` in the server's `native-crypto.ts`.
    static func decode(_ value: String) -> Data? {
        var normalized = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        normalized += String(repeating: "=", count: (4 - normalized.count % 4) % 4)
        return Data(base64Encoded: normalized)
    }
}
