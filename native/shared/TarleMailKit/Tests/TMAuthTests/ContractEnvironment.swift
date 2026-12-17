import CryptoKit
import Foundation
import Testing

/// Contract tests run against a local Tarle Mail server (`scripts/contract-server.sh start`) and read their
/// test-only fixture credentials from the file `TM_CONTRACT_ENV` points to (`.contract.env`, not checked in).
/// Without it every contract test is skipped.
struct ContractEnvironment: Sendable {
    struct MissingValue: Error, CustomStringConvertible {
        var key: String
        var description: String { "\(key) is missing from the contract environment file; run scripts/contract-server.sh seed" }
    }

    static let skipMessage: Comment =
        "Contract tests need a local server: scripts/contract-server.sh start, then TM_CONTRACT_ENV=$PWD/.contract.env"

    static let current: ContractEnvironment? = {
        guard let path = ProcessInfo.processInfo.environment["TM_CONTRACT_ENV"], !path.isEmpty,
              let text = try? String(contentsOfFile: path, encoding: .utf8)
        else { return nil }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            guard let separator = line.firstIndex(of: "=") else { continue }
            values[String(line[..<separator])] = String(line[line.index(after: separator)...])
        }
        return ContractEnvironment(values: values)
    }()

    static var isConfigured: Bool { current != nil }

    var values: [String: String]

    func value(_ key: String) throws -> String {
        guard let value = values[key], !value.isEmpty else { throw MissingValue(key: key) }
        return value
    }

    func serverURL() throws -> URL {
        guard let url = URL(string: try value("TM_CONTRACT_SERVER")) else { throw MissingValue(key: "TM_CONTRACT_SERVER") }
        return url
    }

    static func required() throws -> ContractEnvironment {
        try #require(current, "TM_CONTRACT_ENV is not set")
    }
}

/// RFC 6238 time-based one-time password, HMAC-SHA1, 6 digits, 30 s steps (what the server's second factor checks).
enum TOTP {
    static func code(secret base32: String, at date: Date = Date(), step: TimeInterval = 30, digits: Int = 6) -> String? {
        guard let key = decodeBase32(base32) else { return nil }
        var counter = UInt64(date.timeIntervalSince1970 / step).bigEndian
        let message = withUnsafeBytes(of: &counter) { Data($0) }
        let mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: key)))
        // RFC 4226 dynamic truncation.
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let truncated =
            (UInt32(mac[offset] & 0x7f) << 24) | (UInt32(mac[offset + 1]) << 16) | (UInt32(mac[offset + 2]) << 8)
            | UInt32(mac[offset + 3])
        var modulus: UInt32 = 1
        for _ in 0..<digits { modulus *= 10 }
        let number = String(truncated % modulus)
        return String(repeating: "0", count: digits - number.count) + number
    }

    static func decodeBase32(_ text: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var buffer: UInt32 = 0
        var bits = 0
        var result = Data()
        for character in text.uppercased() where character != "=" && character != " " {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            buffer = ((buffer << 5) | UInt32(index)) & 0xffff
            bits += 5
            if bits >= 8 {
                bits -= 8
                result.append(UInt8((buffer >> UInt32(bits)) & 0xff))
            }
        }
        return result
    }
}

/// Runs without a server: checks the helper the MFA contract test depends on.
@Suite struct ContractTOTPTests {
    // RFC 6238 appendix B, SHA-1 secret "12345678901234567890" (base32 GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ), 8 digits.
    @Test func matchesRFC6238Vectors() {
        let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        #expect(TOTP.code(secret: secret, at: Date(timeIntervalSince1970: 59), digits: 8) == "94287082")
        #expect(TOTP.code(secret: secret, at: Date(timeIntervalSince1970: 1_111_111_109), digits: 8) == "07081804")
        #expect(TOTP.code(secret: secret, at: Date(timeIntervalSince1970: 20_000_000_000), digits: 8) == "65353130")
    }
}
