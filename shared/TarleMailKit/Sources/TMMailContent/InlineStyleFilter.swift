import Foundation

/// Filters the declarations of an inline `style` attribute. A declaration survives only if every check passes;
/// anything that can load a resource, run script or leave the normal layout flow is dropped.
enum InlineStyleFilter {
    struct Result {
        var style: String
        var droppedDeclarations: Int
    }

    private static let allowedFunctions: Set<String> = ["rgb", "rgba", "hsl", "hsla", "calc", "min", "max", "clamp"]
    private static let forbiddenProperties: Set<String> = ["behavior", "-moz-binding", "binding", "-ms-behavior", "content"]
    private static let forbiddenValueFragments = ["expression", "javascript", "vbscript", "@import", "url(", "binding", "behavior"]
    // Constant patterns, so compilation cannot fail.
    private static let comment = try! NSRegularExpression(pattern: #"/\*.*?\*/"#, options: [.dotMatchesLineSeparators])
    private static let functionCall = try! NSRegularExpression(pattern: #"([a-z0-9_-]*)\("#)

    static func filter(_ style: String) -> Result {
        var kept: [String] = []
        var dropped = 0
        for declaration in style.split(separator: ";", omittingEmptySubsequences: true) {
            let trimmed = declaration.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if isSafe(trimmed) {
                kept.append(trimmed)
            } else {
                dropped += 1
            }
        }
        return Result(style: kept.joined(separator: "; "), droppedDeclarations: dropped)
    }

    private static func isSafe(_ declaration: String) -> Bool {
        // Escapes, markup, at-rules and unterminated comments have no place in a mail declaration.
        if declaration.contains(where: { "\\<>@".contains($0) }) { return false }
        let range = NSRange(declaration.startIndex..., in: declaration)
        let stripped = comment.stringByReplacingMatches(in: declaration, range: range, withTemplate: "")
        if stripped.contains("/*") { return false }

        let normalized = String(stripped.lowercased().unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F })
        guard let colon = normalized.firstIndex(of: ":") else { return false }
        let property = String(normalized[..<colon])
        let value = String(normalized[normalized.index(after: colon)...])

        guard !property.isEmpty, property.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }) else { return false }
        if forbiddenProperties.contains(property) { return false }
        if property == "position", !(value == "static" || value == "relative" || value == "static!important" || value == "relative!important") {
            return false
        }
        if forbiddenValueFragments.contains(where: { value.contains($0) }) { return false }

        let valueRange = NSRange(value.startIndex..., in: value)
        for match in functionCall.matches(in: value, range: valueRange) {
            guard let nameRange = Range(match.range(at: 1), in: value) else { return false }
            let name = String(value[nameRange])
            if !name.isEmpty && !allowedFunctions.contains(name) { return false }
        }
        return true
    }
}
