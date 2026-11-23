import Foundation
import TMAuth
import TMFeatures
import TMNetworking
import TMPush
import UIKit

/// What the process was started with. The UI tests pass `-uiTesting` (fake server, fresh container),
/// `-uiSignedIn` (skip the onboarding) and `-uiDeepLink <url>` (cold start through a deep link).
struct LaunchOptions {
    var isUITesting = false
    var startsSignedIn = false
    var deepLink: URL?
    /// `-uiUndoDelay <seconds>`: the undo-send delay, short enough for a test to wait for the send.
    var undoSendSeconds: Int?
    /// `-uiVault <name>`: where the drafts of the composer are kept, so a test can end the app and find its draft.
    var vaultName: String?
    /// `-uiDueFollowUp`: the fake account starts with a reminder that came due.
    var hasDueFollowUp = false

    /// The test switches exist in debug builds only: a release build never swaps in the fake server.
    init(arguments: [String]) {
        #if DEBUG
        isUITesting = arguments.contains("-uiTesting")
        hasDueFollowUp = isUITesting && arguments.contains("-uiDueFollowUp")
        startsSignedIn = isUITesting && arguments.contains("-uiSignedIn")
        if isUITesting, let index = arguments.firstIndex(of: "-uiDeepLink"), arguments.indices.contains(index + 1) {
            deepLink = URL(string: arguments[index + 1])
        }
        if isUITesting, let index = arguments.firstIndex(of: "-uiUndoDelay"), arguments.indices.contains(index + 1) {
            undoSendSeconds = Int(arguments[index + 1])
        }
        if isUITesting, let index = arguments.firstIndex(of: "-uiVault"), arguments.indices.contains(index + 1) {
            vaultName = arguments[index + 1]
        }
        #endif
    }
}

/// The composition root: the accounts, the lock and the model of the onboarding, built once per process.
@MainActor
final class AppContainer {
    let launch: LaunchOptions
    let environment: AppEnvironment
    let accountsModel: AccountsModel
    let lock: AppLock
    let toasts: ToastCenter
    let compose: ComposeCoordinator
    let preferences: LocalPreferences
    let drive: DriveHub
    let admin = AdminHub()
    private var isStarted = false

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        let launch = LaunchOptions(arguments: arguments)
        self.launch = launch
        var configuration = Self.liveConfiguration()
        var defaults = UserDefaults.standard
        #if DEBUG
        if launch.isUITesting {
            configuration = UITestFixtures.configuration(dueFollowUp: launch.hasDueFollowUp)
            UserDefaults.standard.removePersistentDomain(forName: "tm.uitesting")
            defaults = UserDefaults(suiteName: "tm.uitesting") ?? defaults
        }
        #endif
        environment = AppEnvironment(configuration: configuration)
        drive = DriveHub(environment: environment)
        accountsModel = AccountsModel(environment: environment, deviceName: UIDevice.current.name)
        lock = AppLock(defaults: defaults)
        preferences = LocalPreferences(defaults: defaults)
        let toasts = ToastCenter()
        self.toasts = toasts
        var vault = ComposeVault()
        var undoDelay = Duration.seconds(10)
        if let name = launch.vaultName {
            vault = ComposeVault(directory: FileManager.default.temporaryDirectory.appending(path: "tm-uivault-\(name)", directoryHint: .isDirectory))
        }
        if let seconds = launch.undoSendSeconds { undoDelay = .seconds(seconds) }
        compose = ComposeCoordinator(toasts: toasts, vault: vault, undoDelay: undoDelay)
    }

    /// Opens the stored accounts. Safe to call from every scene; only the first call works.
    func start() async {
        guard !isStarted else { return }
        isStarted = true
        await environment.restore()
        #if DEBUG
        if launch.startsSignedIn, environment.sessions.isEmpty {
            _ = try? await environment.signIn(with: UITestFixtures.deviceCredential)
        }
        #endif
    }

    // MARK: Live configuration

    private static func liveConfiguration() -> AppEnvironmentConfiguration {
        let http = URLSessionHTTPClient()
        return AppEnvironmentConfiguration(
            container: containerDirectory(), http: http, authTransport: URLSessionAuthTransport(),
            credentials: KeychainCredentialStore(), network: PathMonitorNetwork(),
            unregisterPush: { credential in
                // Best effort: a failure must not keep the user signed in (the server drops dead tokens itself).
                try? await PushRegistrationClient(
                    baseURL: credential.serverURL, credential: credential.bearer, http: http
                ).unregister()
            })
    }

    /// The app group container when the app is entitled to it (extensions share it), otherwise Application Support.
    /// Files stay readable after the first unlock, and the cache is not backed up: it is rebuilt by syncing.
    private static func containerDirectory() -> URL {
        let fileManager = FileManager.default
        var base = URL.applicationSupportDirectory
        if let identifier = Bundle.main.bundleIdentifier?.replacing(/\.ios$/, with: ""),
            let group = fileManager.containerURL(forSecurityApplicationGroupIdentifier: "group." + identifier)
        {
            base = group
        }
        var directory = base.appending(path: "TarleMail", directoryHint: .isDirectory)
        try? fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        return directory
    }
}
