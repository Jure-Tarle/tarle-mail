import Foundation

/// The text a message gets for each attachment that goes as a Drive link instead of as a file. It mirrors what the web
/// composer's server adds for large attachments (`prepareCloudflareAttachments`): an introduction, then one line per file
/// with its size and the link. The web link expires after 30 days; a Drive link does not, so the introduction does not
/// mention a date.
struct DriveLinkBlock: Equatable {
    struct Entry: Equatable {
        var name: String
        var size: Int
        var url: URL
    }

    static let introduction = "Files shared through Tarle Mail:"

    var entries: [Entry]

    /// Decimal megabytes with one digit, like the web ("12.3 MB").
    private static func sizeText(_ size: Int) -> String {
        String(format: "%.1f MB", Double(size) / 1_000_000)
    }

    /// `body` followed by the list; the list alone when the body is empty.
    func appendingText(to body: String) -> String {
        guard !entries.isEmpty else { return body }
        let lines = entries.map { "\($0.name) (\(Self.sizeText($0.size))): \($0.url.absoluteString)" }
        return [body.trimmingCharacters(in: .whitespacesAndNewlines), Self.introduction, lines.joined(separator: "\n")]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func appendingHTML(to body: String) -> String {
        guard !entries.isEmpty else { return body }
        let items = entries.map {
            "<li>\(ComposeBuilder.escape($0.name)) (\(Self.sizeText($0.size))): "
                + "<a href=\"\(ComposeBuilder.escape($0.url.absoluteString))\">Download file</a></li>"
        }.joined()
        return body + "<div data-tm-drive-links=\"1\"><p>\(Self.introduction)</p><ul>\(items)</ul></div>"
    }
}
