import Foundation
import TMModel

/// What to open the composer with. It is `Codable` so an iPad window can be opened (and restored by the system) from
/// the value alone; the composer itself is built from it when the window appears.
struct ComposeRequest: Codable, Hashable, Identifiable {
    enum Kind: Codable, Hashable {
        case new
        case reply(String)
        case replyAll(String)
        case forward(String)
        /// A `mailto:` URL, a `tarlemail://compose` link or content from the Share Extension, as `mailto:`.
        case mailto(String)
        /// A draft kept on this device after the app ended (``ComposeVault``).
        case resume
        /// An item the Share Extension left behind (``SharedItemStore``).
        case shared(String)
    }

    var id = UUID()
    var account: AccountID
    var kind: Kind
    /// How often the composer of this message was opened in a window again (Undo). SwiftUI keeps one window per value, and
    /// the window that was closed may still be on its way out: a window for the same value would be that one, not a new one.
    var reopened: Int?
    /// "Reply with AI" from the list: the composer opens straight into "Write with AI".
    var writesWithAI: Bool?
    /// What Siri was told the mail should say; written at once when the composer opens.
    var aiInstruction: String?
}

/// `mailto:` links and `tarlemail://compose?to=&cc=&bcc=&subject=&body=` (plans/02 section 2).
enum ComposeLink {
    static func kind(for url: URL) -> ComposeRequest.Kind? {
        switch url.scheme?.lowercased() {
        case "mailto":
            return .mailto(url.absoluteString)
        case DeepLink.scheme where url.host()?.lowercased() == "compose":
            guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return .mailto("mailto:") }
            var components = URLComponents()
            components.scheme = "mailto"
            components.queryItems = items
            return components.url.map { .mailto($0.absoluteString) }
        default:
            return nil
        }
    }
}
