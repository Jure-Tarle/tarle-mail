import Foundation
import TMFeatures
import TMModel
import TMNetworking
import TMServerAPI

/// Why an attachment did not reach Drive, in the words of the toast.
enum DriveSaveFailure: Equatable {
    /// 413: the storage quota of the account is used up.
    case quota
    case offline
    case forbidden
    case notFound
    case failed

    init(_ error: any Error) {
        if case APIError.other(.payloadTooLarge) = error {
            self = .quota
            return
        }
        switch LoadFailure(error) {
        case .offline: self = .offline
        case .forbidden, .unauthorized: self = .forbidden
        case .notFound: self = .notFound
        case .failed: self = .failed
        }
    }

    var message: String {
        switch self {
        case .quota: String(localized: "Your Drive is full. Free up space in Drive, then try again.")
        case .offline: String(localized: "You are offline. Try again when the connection is back.")
        case .forbidden: String(localized: "Your account is not allowed to save to Drive.")
        case .notFound: String(localized: "This message or attachment does not exist any more.")
        case .failed: String(localized: "The attachment could not be saved to Drive.")
        }
    }
}

/// What a run of "Save to Drive" did: the item Drive now holds, or the failure.
struct DriveSaveResult: Equatable {
    var item: SavedDriveItem?
    /// The item was in Drive before.
    var alreadySaved = false
    var failure: DriveSaveFailure?
}

/// Save to Drive (plans/02 I3.3): the attachment goes from the mail server into the account's Drive, without a download.
/// The server picks the place (the top of My Files) and answers with the item.
@MainActor
enum AttachmentDriveSave {
    /// The menu item shows for stored attachments of an account that has Drive and the extras permission (the route needs both).
    static func canSave(_ attachment: Attachment, features: AccountFeatures) -> Bool {
        features.drive && features.extras && attachment.blobId.kind == .attachment
    }

    static func save(_ attachment: Attachment, ofMessage messageID: String, session: AccountSession) async -> DriveSaveResult {
        do {
            let saved = try await session.services.api.mailExtras.saveToDrive(messageID: messageID, attachmentID: attachment.blobId.id)
            return DriveSaveResult(item: saved.item, alreadySaved: saved.alreadySaved)
        } catch {
            return DriveSaveResult(failure: DriveSaveFailure(error))
        }
    }

    /// The toast that says how it went; on success its action shows the item in the Drive tab.
    static func toast(for result: DriveSaveResult, name: String, showInDrive: @escaping @MainActor (String) -> Void) -> Toast {
        if let failure = result.failure { return Toast(message: failure.message) }
        let message = result.alreadySaved ? String(localized: "“\(name)” is already in Drive.") : String(localized: "“\(name)” saved to Drive.")
        guard let item = result.item else { return Toast(message: message) }
        return Toast(message: message, actionTitle: "Show in Drive", action: { showInDrive(item.id) })
    }
}
