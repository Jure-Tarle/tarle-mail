import Foundation
import TMModel

extension EmailAddress {
    /// `jure@example.com` or `Jure Tarle <jure@example.com>` (quotes around the name are dropped).
    /// Nil when there is no plausible address.
    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            let address = trimmed[trimmed.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            guard Self.isPlausible(address) else { return nil }
            var name = trimmed[..<open].trimmingCharacters(in: .whitespaces)
            if name.count >= 2, name.hasPrefix("\""), name.hasSuffix("\"") { name = String(name.dropFirst().dropLast()) }
            self.init(name: name.isEmpty ? nil : name, email: address)
        } else {
            guard Self.isPlausible(trimmed) else { return nil }
            self.init(email: trimmed)
        }
    }

    /// A comma separated address list as `To:` shows it. Commas inside quotes or angle brackets do not split.
    public static func parseList(_ text: String) -> [EmailAddress] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        var depth = 0
        for character in text {
            switch character {
            case "\"": inQuotes.toggle(); current.append(character)
            case "<" where !inQuotes: depth += 1; current.append(character)
            case ">" where !inQuotes: depth = max(0, depth - 1); current.append(character)
            case "," where !inQuotes && depth == 0, ";" where !inQuotes && depth == 0:
                parts.append(current)
                current = ""
            default: current.append(character)
            }
        }
        parts.append(current)
        return parts.compactMap(EmailAddress.init(parsing:))
    }

    /// One `@`, something on both sides, no spaces or control characters, a dot in the domain.
    static func isPlausible(_ address: String) -> Bool {
        guard !address.isEmpty, address.count <= 254,
            !address.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.value < 0x20 || $0.value == 0x7F })
        else { return false }
        let pieces = address.split(separator: "@", omittingEmptySubsequences: false)
        guard pieces.count == 2, !pieces[0].isEmpty, pieces[1].contains("."), !pieces[1].hasPrefix("."), !pieces[1].hasSuffix(".")
        else { return false }
        return true
    }

    /// The name if there is one, else the address.
    public var displayName: String {
        guard let name, !name.isEmpty else { return email }
        return name
    }

    /// `Name <address>` or the bare address, as quoted in a reply header.
    public var formatted: String {
        guard let name, !name.isEmpty else { return email }
        return "\(name) <\(email)>"
    }
}
