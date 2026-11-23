import Foundation
import SwiftUI
import TMFeatures
import TMServerAPI
import UniformTypeIdentifiers

extension DriveView {
    /// The order of the places (plans/02 I8.1).
    static let places: [DriveView] = [.my, .shared, .attachments, .trash]

    var title: LocalizedStringKey {
        switch self {
        case .my: "My Files"
        case .shared: "Shared with Me"
        case .attachments: "Email Attachments"
        case .trash: "Trash"
        }
    }

    /// The title as a string, for the navigation title of a place.
    var titleText: String {
        switch self {
        case .my: String(localized: "My Files")
        case .shared: String(localized: "Shared with Me")
        case .attachments: String(localized: "Email Attachments")
        case .trash: String(localized: "Trash")
        }
    }

    var symbol: String {
        switch self {
        case .my: "folder"
        case .shared: "person.2"
        case .attachments: "paperclip"
        case .trash: "trash"
        }
    }
}

extension DriveTypeFilter {
    static let menuOrder: [DriveTypeFilter] = [.all, .photos, .videos, .documents, .others]

    var title: LocalizedStringKey {
        switch self {
        case .all: "All Types"
        case .photos: "Photos"
        case .videos: "Videos"
        case .documents: "Documents"
        case .others: "Others"
        }
    }
}

extension DriveSortKey {
    static let menuOrder: [DriveSortKey] = [.name, .date, .size, .owner]

    var title: LocalizedStringKey {
        switch self {
        case .name: "Name"
        case .date: "Date Modified"
        case .size: "Size"
        case .owner: "Owner"
        }
    }
}

/// Why a Drive action is closed for the chosen rows, in words; nil when it is open (plans/02 I8.2). The selection bar
/// and the detail pane show this where an action is not available.
enum DriveAvailability {
    static func reason(for action: DriveAction, rows: [DriveRow]) -> String? {
        guard !rows.isEmpty else { return String(localized: "Select an item first.") }
        guard let row = rows.first(where: { !$0.allows(action) }) else { return nil }
        if row.isFolder, action == .download { return String(localized: "Folders cannot be downloaded.") }
        if row.isAttachment {
            switch action {
            case .rename, .move, .share: return String(localized: "Email attachments are managed in their message.")
            case .trash, .restore, .deletePermanently:
                if row.isTrashed == (action == .trash) { return trashStateReason(action) }
                return String(localized: "Your access to the mailbox does not allow this.")
            case .download: return String(localized: "Not available for items in the trash.")
            }
        }
        switch action {
        case .restore, .deletePermanently:
            if !row.isTrashed { return String(localized: "Only items in the trash can be restored or deleted.") }
            return String(localized: "Only the owner can do this.")
        default:
            if row.isTrashed { return String(localized: "Not available for items in the trash.") }
            if row.entry.role == .view { return String(localized: "You can only view this item.") }
            return String(localized: "Only the owner can do this.")
        }
    }

    private static func trashStateReason(_ action: DriveAction) -> String {
        action == .trash
            ? String(localized: "Not available for items in the trash.")
            : String(localized: "Only items in the trash can be restored or deleted.")
    }
}

extension DriveActionError.Reason {
    var message: String {
        switch self {
        case .notAllowed: String(localized: "You are not allowed to do this with the selected items.")
        case .confirmationRequired: String(localized: "Confirm before deleting for good.")
        case .invalidName: String(localized: "Enter a name.")
        case .cannotMoveIntoItself: String(localized: "A folder cannot be moved into itself.")
        case .nothingChanged: String(localized: "Nothing was changed. The server did not accept the items.")
        case .failed(let failure): failure.userMessage
        }
    }
}

extension UploadFailure {
    var message: String {
        switch self {
        case .quotaExceeded: String(localized: "Your storage is full. Empty the trash or free up space, then retry.")
        case .offline: String(localized: "There is no connection.")
        case .unauthorized: String(localized: "Sign in again to continue.")
        case .forbidden: String(localized: "Your account may not upload here.")
        case .fileUnavailable: String(localized: "The file is no longer available on this device.")
        case .rejected(let message): message
        }
    }
}

extension Int64 {
    var fileSizeText: String { formatted(.byteCount(style: .file)) }
}

extension DriveEntry {
    /// What a row shows next to the name when the item is shared.
    var sharingText: LocalizedStringKey? {
        if linkToken != nil { return "Public link" }
        return shared ? "Shared" : nil
    }

    var symbol: String {
        if kind == .folder { return shared ? "folder.badge.person.crop" : "folder" }
        let type = UTType(mimeType: contentType)
        if type?.conforms(to: .image) == true { return "photo" }
        if type?.conforms(to: .movie) == true { return "film" }
        if type?.conforms(to: .audio) == true { return "waveform" }
        if type?.conforms(to: .pdf) == true { return "doc.richtext" }
        if type?.conforms(to: .text) == true { return "doc.text" }
        return "doc"
    }
}

extension DriveShareRole {
    var title: LocalizedStringKey {
        switch self {
        case .view: "Can view"
        case .edit: "Can edit"
        }
    }
}

extension DriveRow {
    /// One line under the name: size and date for a file, date for a folder, who owns it in a shared place.
    func detailText(showsOwner: Bool) -> String {
        var parts: [String] = []
        if !isFolder { parts.append(entry.size.fileSizeText) }
        parts.append(entry.updatedAt.formatted(date: .abbreviated, time: .omitted))
        if showsOwner, entry.role != .owner { parts.append(entry.ownerName) }
        return parts.joined(separator: " · ")
    }
}
