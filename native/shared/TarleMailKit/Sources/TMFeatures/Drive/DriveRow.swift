import Foundation
import TMModel
import TMServerAPI

/// What the user may do to a Drive item. The menus and swipe actions of the browser ask ``DriveRow/allows(_:)``.
public enum DriveAction: Hashable, Sendable {
    case rename
    case move
    case trash
    case restore
    case deletePermanently
    case share
    case download
}

/// One row of the browser: the server's item plus what the user's role on it allows (plans/01 M8.2, plans/02 I8.2).
/// Owner: everything. Editor: rename and trash. Viewer: download only. Restore, permanent delete, move and sharing
/// are owner only (docs/native-api-b6.md). An email attachment is handled by the attachment routes: the server
/// says through `source.canDelete` whether it may be trashed.
public struct DriveRow: Identifiable, Hashable, Sendable {
    public var entry: DriveEntry

    public var id: String { entry.id }
    public var isFolder: Bool { entry.kind == .folder }
    public var isTrashed: Bool { entry.trashedAt != nil }
    public var isAttachment: Bool { entry.source != nil }

    public init(entry: DriveEntry) {
        self.entry = entry
    }

    public func allows(_ action: DriveAction) -> Bool {
        if let source = entry.source {
            switch action {
            case .download: return !isFolder && !isTrashed
            case .trash: return source.canDelete && !isTrashed
            case .restore, .deletePermanently: return source.canDelete && isTrashed
            case .rename, .move, .share: return false
            }
        }
        let isOwner = entry.role == .owner
        switch action {
        case .rename, .trash: return entry.role != .view && !isTrashed
        case .move, .share: return isOwner && !isTrashed
        case .restore, .deletePermanently: return isOwner && isTrashed
        case .download: return !isFolder && !isTrashed
        }
    }
}

public enum DriveSortKey: Hashable, Sendable {
    case name
    case date
    case size
    case owner
}

/// The type filter of the browser; `all` sends no filter.
public enum DriveTypeFilter: Hashable, Sendable {
    case all
    case photos
    case videos
    case documents
    case others

    var category: DriveCategory? {
        switch self {
        case .all: nil
        case .photos: .photos
        case .videos: .videos
        case .documents: .documents
        case .others: .others
        }
    }
}

/// An action the browser could not do, in the terms the UI shows.
public struct DriveActionError: Equatable, Identifiable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// The role on the item, or the place, does not allow it. Nothing was sent.
        case notAllowed
        /// ``DriveBrowserModel/deletePermanently(ids:confirmed:)`` was called without the user's confirmation.
        case confirmationRequired
        case invalidName
        case cannotMoveIntoItself
        /// The server answered but changed nothing (for example every item was denied).
        case nothingChanged
        case failed(LoadFailure)
    }

    public var id = UUID()
    public var reason: Reason

    public init(_ reason: Reason) {
        self.reason = reason
    }
}
