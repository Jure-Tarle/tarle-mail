import Foundation
import TMFeatures
import TMModel
import TMNetworking
import TMServerAPI

/// Why an attachment did not reach Drive, in the words of the notice.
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

/// What a run of "Save to Drive" did: the items Drive now holds and the failure that stopped it, if any.
struct DriveSaveResult: Equatable {
    var requested: Int
    var items: [SavedDriveItem] = []
    /// How many of `items` were in Drive before.
    var alreadySaved = 0
    var failure: DriveSaveFailure?
}

/// Save to Drive (plans/01 M3.3): the attachment goes from the mail server into the account's Drive, without a
/// download. The server picks the place (the top of My Files) and answers with the item.
extension MailWindowModel {
    /// The attachments of a message the server can save to Drive: stored attachments, for an account that has Drive and
    /// the extras permission (the route needs both).
    func driveSavable(_ attachments: [Attachment]) -> [Attachment] {
        guard let features = session?.features, features.drive, features.extras else { return [] }
        return attachments.filter { $0.blobId.kind == .attachment }
    }

    /// The File menu item: the active message has an attachment that can go to Drive.
    var canSaveAttachmentsToDrive: Bool { !driveSavable(activeAttachments).isEmpty }

    /// Saves the attachments of the active message; the notice says how it went.
    func saveAttachmentsToDrive() {
        guard let id = activeEmailID else { return }
        let attachments = driveSavable(activeAttachments)
        guard !attachments.isEmpty else { return }
        show(WindowNotice(message: String(localized: "Saving to Drive…")))
        Task { await saveToDrive(attachments, ofMessage: id) }
    }

    /// Asks the server to save each attachment to Drive, one after the other, and says what happened in the notice.
    /// It stops at the first failure: quota, a lost connection or a missing right would hit the others as well.
    @discardableResult
    func saveToDrive(_ attachments: [Attachment], ofMessage messageID: String) async -> DriveSaveResult {
        let savable = driveSavable(attachments)
        var result = DriveSaveResult(requested: savable.count)
        guard let session, !savable.isEmpty else { return result }
        for attachment in savable {
            do {
                let saved = try await session.services.api.mailExtras.saveToDrive(messageID: messageID, attachmentID: attachment.blobId.id)
                result.items.append(saved.item)
                if saved.alreadySaved { result.alreadySaved += 1 }
            } catch {
                result.failure = DriveSaveFailure(error)
                break
            }
        }
        show(notice(for: result, name: savable.count == 1 ? AttachmentLoader.fileName(of: savable[0]) : nil))
        return result
    }

    /// The window shows Drive at the folder of an item. Without a list (the window of one message) there is no sidebar to
    /// show it in.
    func showInDrive(folder id: String?) {
        selectSidebar(.drive(.my))
        drive?.open(folder: id)
    }

    private func notice(for result: DriveSaveResult, name: String?) -> WindowNotice {
        let saved = result.items.count
        if let failure = result.failure {
            guard saved > 0 else { return .failure(failure.message) }
            return .failure(String(localized: "Saved \(saved) of \(result.requested) to Drive. \(failure.message)"))
        }
        let message: String
        if let name, saved == 1 {
            message = result.alreadySaved == 1
                ? String(localized: "“\(name)” is already in Drive.")
                : String(localized: "“\(name)” saved to Drive.")
        } else {
            message = String(localized: "\(saved) attachments saved to Drive.")
        }
        var notice = WindowNotice(message: message)
        if mailboxes != nil {
            let folder = result.items.first?.parentId
            notice.action = WindowNotice.Action(title: String(localized: "Show in Drive")) { [weak self] in
                self?.showInDrive(folder: folder)
            }
        }
        return notice
    }
}
