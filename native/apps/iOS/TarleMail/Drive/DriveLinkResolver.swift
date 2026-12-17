import Foundation
import TMModel
import TMServerAPI

/// Where `tarlemail://drive/item/<id>` leads: the folders from the top down to the item's folder, and for a file the
/// file itself. The server has no route that answers for one item, so the item is looked up the way it can be found.
struct DriveLinkTarget: Equatable {
    var view: DriveView
    /// The folder chain, outermost first. Empty for the top level of the place.
    var trail: [DriveCrumb]
    /// Set when the id names a file; `trail` then ends at the folder that holds it.
    var file: DriveEntry?
}

enum DriveLinkResolver {
    /// At most this many folders are looked into for a file that is not at the top level.
    static let maxFoldersSearched = 40

    /// Nil when the id is not in the account's Drive (or not reachable): the app then stays where it is.
    static func resolve(_ id: String, api: DriveAPI) async -> DriveLinkTarget? {
        // A folder answers a listing with the breadcrumb that ends at itself; a file answers 404.
        if let listing = try? await api.list(parent: id), listing.path.last?.id == id {
            return DriveLinkTarget(view: listing.role == .owner ? .my : .shared, trail: listing.path, file: nil)
        }
        if let top = try? await api.list(), let file = top.items.first(where: { $0.id == id }) {
            return DriveLinkTarget(view: .my, trail: [], file: file)
        }
        for folder in ((try? await api.folders()) ?? []).prefix(maxFoldersSearched) {
            if let listing = try? await api.list(parent: folder.id), let file = listing.items.first(where: { $0.id == id }) {
                return DriveLinkTarget(view: .my, trail: listing.path, file: file)
            }
        }
        return nil
    }
}
