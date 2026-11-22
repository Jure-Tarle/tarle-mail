import CoreTransferable
import Foundation

/// The messages of a drag from the list onto a sidebar folder (plans/01 M4.1). It travels as text, so no document type
/// has to be declared; anything else dropped on a folder is refused.
struct DraggedMessages: Transferable {
    var ids: Set<String>

    private static let prefix = "tarlemail-messages:"

    struct NotMessages: Error {}

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(
            exporting: { prefix + $0.ids.sorted().joined(separator: ",") },
            importing: { (text: String) -> DraggedMessages in
                guard text.hasPrefix(prefix) else { throw NotMessages() }
                let ids = text.dropFirst(prefix.count).split(separator: ",").map(String.init)
                guard !ids.isEmpty else { throw NotMessages() }
                return DraggedMessages(ids: Set(ids))
            })
    }
}
