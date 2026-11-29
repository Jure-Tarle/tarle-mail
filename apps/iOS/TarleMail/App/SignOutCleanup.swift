import Foundation
import TMModel

/// What the iOS app removes for an account that signed out, besides the account directory the shared layer deletes
/// (database, Drive queue and staged copies): the transfers stop first (also the part uploads the system holds), then the
/// composers, the drafts in the ``ComposeVault``, the offline attachment copies and the items the Share Extension left
/// for that account go. Other accounts keep their data (plans/01 M2.2, plans/02 I2.2, plans/04 Q4.5).
@MainActor
struct SignOutCleanup {
    let drive: DriveHub
    let compose: ComposeCoordinator
    let attachments: AttachmentCache
    /// The app group folder of the Share Extension and its small settings; nil without the app group.
    var sharedDirectory: URL? = SharedHandoff.directory(createIfNeeded: false)
    var sharedDefaults: UserDefaults? = SharedHandoff.defaults
    /// Whether another account stays signed in; items that name no account only go with the last one.
    var hasOtherAccounts: @MainActor () -> Bool = { true }

    func run(_ account: AccountID) async {
        drive.shutDown(account: account)
        await drive.cancelBackgroundTasks(of: account)
        compose.discardAll(of: account)
        attachments.remove(account: account)
        if let sharedDirectory {
            SharedHandoff.remove(account: account.rawValue, isLastAccount: !hasOtherAccounts(), in: sharedDirectory)
        }
        if SharedDriveFolder.last(in: sharedDefaults)?.account == account.rawValue {
            SharedDriveFolder.forget(in: sharedDefaults)
        }
    }
}
