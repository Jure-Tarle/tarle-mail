import CoreTransferable
import Foundation
import SwiftUI
import TMFeatures
import TMServerAPI
import UniformTypeIdentifiers

extension DriveView {
    /// The order of the sidebar section (plans/01 M8.1).
    static let sidebarOrder: [DriveView] = [.my, .shared, .attachments, .trash]

    var title: LocalizedStringResource {
        switch self {
        case .my: "My Files"
        case .shared: "Shared with Me"
        case .attachments: "Email Attachments"
        case .trash: "Trash"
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

    /// The form kept in `@SceneStorage` next to the mail selection.
    var storageKey: String { "drive:\(rawValue)" }

    init?(storageKey: String) {
        guard storageKey.hasPrefix("drive:"), let view = DriveView(rawValue: String(storageKey.dropFirst("drive:".count))) else {
            return nil
        }
        self = view
    }
}

extension DriveTypeFilter {
    static let menuOrder: [DriveTypeFilter] = [.all, .photos, .videos, .documents, .others]

    var title: LocalizedStringResource {
        switch self {
        case .all: "All Types"
        case .photos: "Photos"
        case .videos: "Videos"
        case .documents: "Documents"
        case .others: "Others"
        }
    }
}

/// Why a Drive action is closed for the chosen rows, in words; nil when it is open (plans/01 M8.2). The menus and the
/// toolbar disable the item and show this as its tooltip.
enum DriveAvailability {
    static func reason(for action: DriveAction, rows: [DriveRow]) -> LocalizedStringResource? {
        guard !rows.isEmpty else { return "Select an item first." }
        guard let row = rows.first(where: { !$0.allows(action) }) else { return nil }
        if row.isFolder, action == .download { return "Folders cannot be downloaded." }
        if row.isAttachment {
            switch action {
            case .rename, .move, .share: return "Email attachments are managed in their message."
            case .trash, .restore, .deletePermanently:
                if row.isTrashed == (action == .trash) { return trashStateReason(action) }
                return "Your access to the mailbox does not allow this."
            case .download: return "Not available for items in the trash."
            }
        }
        switch action {
        case .restore, .deletePermanently:
            if !row.isTrashed { return "Only items in the trash can be restored or deleted." }
            return "Only the owner can do this."
        default:
            if row.isTrashed { return "Not available for items in the trash." }
            if row.entry.role == .view { return "You can only view this item." }
            return "Only the owner can do this."
        }
    }

    private static func trashStateReason(_ action: DriveAction) -> LocalizedStringResource {
        action == .trash ? "Not available for items in the trash." : "Only items in the trash can be restored or deleted."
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
        case .failed(let failure): failure.message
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
        case .fileUnavailable: String(localized: "The file is no longer available on this Mac.")
        case .rejected(let message): message
        }
    }
}

extension Int64 {
    var fileSizeText: String { formatted(.byteCount(style: .file)) }
}

extension DriveEntry {
    /// What the "Sharing" column shows.
    var sharingText: LocalizedStringResource? {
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

/// The rows of a drag out of the table. Dropped on a folder row or a path bar button it moves the items; dropped on
/// the Finder it hands over the file, downloaded when the drop happens.
///
/// Inside the app the ids travel as text, like ``DraggedMessages``, so no document type has to be declared.
struct DriveDragItem: Transferable {
    var ids: Set<String>
    /// The file behind a row; nil for a folder, which has no file to hand to the Finder.
    var file: FilePromise?

    struct FilePromise: Sendable {
        var fetch: @Sendable () async throws -> URL
    }

    private static let prefix = "tarlemail-drive:"

    struct NotDriveItems: Error {}

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            guard let file = item.file else { throw NotDriveItems() }
            return SentTransferredFile(try await file.fetch(), allowAccessingOriginalFile: false)
        }
        ProxyRepresentation(
            exporting: { prefix + $0.ids.sorted().joined(separator: ",") },
            importing: { (text: String) -> DriveDragItem in
                guard text.hasPrefix(prefix) else { throw NotDriveItems() }
                let ids = text.dropFirst(prefix.count).split(separator: ",").map(String.init)
                guard !ids.isEmpty else { throw NotDriveItems() }
                return DriveDragItem(ids: Set(ids))
            })
    }
}
