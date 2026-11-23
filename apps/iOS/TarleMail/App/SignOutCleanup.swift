import Foundation
import TMModel

/// What the iOS app removes for an account that signed out, besides the account directory the shared layer deletes
/// (database, Drive queue and staged copies): the transfers stop first, then the composers, the drafts in the
/// ``ComposeVault`` and the offline attachment copies of that account go. Other accounts keep their data
/// (plans/01 M2.2, plans/02 I2.2, plans/04 Q4.5).
@MainActor
struct SignOutCleanup {
    let drive: DriveHub
    let compose: ComposeCoordinator
    let attachments: AttachmentCache

    func run(_ account: AccountID) {
        drive.shutDown(account: account)
        compose.discardAll(of: account)
        attachments.remove(account: account)
    }
}
