import Foundation
import TMFeatures
import TMModel

/// Takes the Drive items the Share Extension left in the app group (`SharedHandoff`, target `drive`) and puts their
/// files into the Drive upload queue. A folder is removed once its files are queued; an item the queue could not take
/// (no account with Drive yet) stays for the next run.
@MainActor
final class SharedDriveImporter {
    /// Queues the files into the folder of the account and answers whether it did. `account` and `folder` are the ones
    /// the manifest names; nil account means the active one, nil folder the top level of My Files.
    typealias Enqueue = (_ files: [URL], _ account: String?, _ folder: String?) async -> Bool

    private var isRunning = false

    /// The session an item goes to: the account its manifest names, or the active one when it names none. An item whose
    /// account is not signed in has no session and stays; it is never given to another account.
    static func session(for account: String?, in environment: AppEnvironment) -> AccountSession? {
        guard let account else { return environment.activeSession }
        return environment.session(for: AccountID(rawValue: account))
    }

    /// Returns how many items were queued.
    @discardableResult
    func run(in directory: URL, enqueue: Enqueue) async -> Int {
        // The app asks at launch and when it becomes active; two runs at once would queue an item twice.
        guard !isRunning else { return 0 }
        isRunning = true
        defer { isRunning = false }
        SharedHandoff.cleanUp(in: directory)
        var queued = 0
        for item in SharedHandoff.pendingDrive(in: directory) {
            let files = SharedHandoff.files(of: item, in: directory)
            if files.isEmpty {
                SharedHandoff.remove(item.id, in: directory)
            } else if await enqueue(files, item.driveAccount, item.driveFolder) {
                SharedHandoff.remove(item.id, in: directory)
                queued += 1
            }
        }
        return queued
    }
}
