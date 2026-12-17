import Foundation

/// Scheme handling shared by the sanitizer and the link policy.
enum URLSafety {
    /// Removes ASCII control characters and surrounding spaces the way browsers do before they read the scheme,
    /// so `java\tscript:` cannot hide from the check.
    static func cleaned(_ raw: String) -> String {
        let withoutControls = raw.unicodeScalars.filter { $0.value > 0x20 || $0 == " " }.filter { $0.value != 0x7F }
        var result = String(String.UnicodeScalarView(withoutControls))
        while result.hasPrefix(" ") { result.removeFirst() }
        while result.hasSuffix(" ") { result.removeLast() }
        return result
    }

    /// Lowercased scheme of an already cleaned URL string, or nil for relative references.
    static func scheme(of cleaned: String) -> String? {
        guard let colon = cleaned.firstIndex(of: ":"), colon != cleaned.startIndex else { return nil }
        let candidate = cleaned[..<colon]
        guard let first = candidate.unicodeScalars.first, isASCIILetter(first),
            candidate.unicodeScalars.allSatisfy({ isASCIILetter($0) || ("0"..."9").contains($0) || "+-.".unicodeScalars.contains($0) })
        else { return nil }
        return candidate.lowercased()
    }

    /// Parsed http(s) URL with a host, or nil.
    static func webURL(_ cleaned: String) -> URL? {
        guard let scheme = scheme(of: cleaned), scheme == "http" || scheme == "https",
            let url = URL(string: cleaned), let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }
}
