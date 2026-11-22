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

    /// The test switches exist in debug builds only: a release build never swaps in the fake server.
    init(arguments: [String]) {
        #if DEBUG
        isUITesting = arguments.contains("-uiTesting")
        startsSignedIn = isUITesting && arguments.contains("-uiSignedIn")
        if isUITesting, let index = arguments.firstIndex(of: "-uiDeepLink"), arguments.indices.contains(index + 1) {
            deepLink = URL(string: arguments[index + 1])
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
    private var isStarted = false

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        let launch = LaunchOptions(arguments: arguments)
        self.launch = launch
        var configuration = Self.liveConfiguration()
        var defaults = UserDefaults.standard
        #if DEBUG
        if launch.isUITesting {
            configuration = UITestFixtures.configuration()
            defaults = UserDefaults(suiteName: "tm.uitesting") ?? defaults
        }
        #endif
        environment = AppEnvironment(configuration: configuration)
        accountsModel = AccountsModel(environment: environment, deviceName: UIDevice.current.name)
        lock = AppLock(defaults: defaults)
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
