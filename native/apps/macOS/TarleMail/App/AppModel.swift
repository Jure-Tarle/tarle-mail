import AppKit
import Foundation
import Observation
import TMAuth
import TMFeatures
import TMModel
import TMNetworking

/// The composition root: the accounts the app knows and the onboarding state machine, shared by every window.
///
/// Files live in the app's Application Support directory. An App Group container needs a signing team (plans/01
/// M0.1), so it is not used yet; with "Sign to Run Locally" every window of the one app process shares the same
/// directory anyway.
@MainActor
@Observable
final class AppModel {
    let environment: AppEnvironment
    let accounts: AccountsModel
    /// The upload queues and downloads of the accounts' Drive, shared by every window.
    let drive: DriveHub
    /// The unlocked administration of the accounts, shared by every window.
    let admin = AdminHub()
    /// The drafts of the open composer windows, restored after a restart.
    let snapshots: ComposeSnapshotStore
    /// Applies the cache limits of Settings › Storage.
    let retention = RetentionEnforcer()
    private(set) var didRestore = false
    /// Shows the onboarding as a sheet over the main window (the "Add Account" command and "Sign in again").
    var isAddingAccount = false
    /// A message a notification asks to show; the main window takes it and clears it.
    var pendingOpen: MailOpenRequest?
    /// The main windows that are open, so a notification can bring one back when all were closed.
    var mainWindowCount = 0
    @ObservationIgnored var openMainWindow: (() -> Void)?
    /// Live updates, notifications, Dock badge and cache limits; nil in tests and in the UI-test environment.
    @ObservationIgnored private(set) var background: BackgroundServices?

    private var isRestoring = false

    init(configuration: AppEnvironmentConfiguration) {
        environment = AppEnvironment(configuration: configuration)
        snapshots = ComposeSnapshotStore(directory: configuration.container.appending(path: "Compose", directoryHint: .isDirectory))
        snapshots.prune()
        drive = DriveHub(environment: environment)
        // Stop what writes for the account, then remove what the app keeps outside the account directory.
        let drive = drive
        let snapshots = snapshots
        environment.onSignOut = { id in
            drive.shutDown(account: id)
            snapshots.removeAll(of: id.rawValue)
        }
        accounts = AccountsModel(
            environment: environment, deviceName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
    }

    /// Opens the accounts that are registered and still have their key; the others stay out and the window shows the
    /// onboarding. Windows call this on launch; the work runs once.
    func restore() async {
        guard !didRestore, !isRestoring else { return }
        isRestoring = true
        await Performance.interval("Restore") { await environment.restore() }
        didRestore = true
        isRestoring = false
    }

    static func make() -> AppModel {
        #if DEBUG
        if UITesting.isActive { return AppModel(configuration: UITesting.configuration()) }
        #endif
        let model = AppModel(configuration: liveConfiguration())
        model.startBackgroundServices()
        return model
    }

    private func startBackgroundServices() {
        let services = BackgroundServices(app: self)
        background = services
        services.start()
    }

    /// Shows a message in the main window, opening one when all are closed (a click on a notification).
    func open(emailID: String, account: AccountID) {
        environment.activeAccountID = account
        pendingOpen = MailOpenRequest(accountID: account, emailID: emailID)
        NSApp.activate()
        if mainWindowCount == 0 { openMainWindow?() }
    }

    private static func liveConfiguration() -> AppEnvironmentConfiguration {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return AppEnvironmentConfiguration(
            container: support.appending(path: "TarleMail"), http: URLSessionHTTPClient(),
            authTransport: URLSessionAuthTransport(), credentials: LoginKeychainCredentialStore(),
            network: SystemNetworkMonitor())
    }
}

/// A message to show, from a notification.
struct MailOpenRequest: Hashable {
    var accountID: AccountID
    var emailID: String
}
