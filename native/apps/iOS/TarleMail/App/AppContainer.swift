import Foundation
import TMAuth
import TMFeatures
import TMNetworking
import TMPush
import UIKit
import UserNotifications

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
    /// `-uiKeepDefaults`: the settings of the previous launch stay, so a test can end the app and look at them again.
    var keepsDefaults = false
    /// `-uiNotificationPrompt`: the explanation before the notification dialog appears after the first inbox is opened.
    var showsNotificationPrompt = false
    /// `-uiDiscardScenes`: once the main window is active, the scene sessions the system restored from the previous run
    /// (composer windows on the iPad) are destroyed, so a test starts from one window.
    var discardsRestoredScenes = false
    /// `-uiIntentWrite <text>`: starts as if Siri was asked to write a mail with AI.
    var intentWrite: String?
    /// `-uiIntentReply <text>`: starts as if Siri was asked to reply with AI.
    var intentReply: String?

    /// The test switches exist in debug builds only: a release build never swaps in the fake server.
    init(arguments: [String]) {
        #if DEBUG
        isUITesting = arguments.contains("-uiTesting")
        hasDueFollowUp = isUITesting && arguments.contains("-uiDueFollowUp")
        keepsDefaults = isUITesting && arguments.contains("-uiKeepDefaults")
        showsNotificationPrompt = isUITesting && arguments.contains("-uiNotificationPrompt")
        startsSignedIn = isUITesting && arguments.contains("-uiSignedIn")
        discardsRestoredScenes = isUITesting && arguments.contains("-uiDiscardScenes")
        if isUITesting, let index = arguments.firstIndex(of: "-uiDeepLink"), arguments.indices.contains(index + 1) {
            deepLink = URL(string: arguments[index + 1])
        }
        if isUITesting, let index = arguments.firstIndex(of: "-uiUndoDelay"), arguments.indices.contains(index + 1) {
            undoSendSeconds = Int(arguments[index + 1])
        }
        if isUITesting, let index = arguments.firstIndex(of: "-uiVault"), arguments.indices.contains(index + 1) {
            vaultName = arguments[index + 1]
        }
        if isUITesting, let index = arguments.firstIndex(of: "-uiIntentWrite"), arguments.indices.contains(index + 1) {
            intentWrite = arguments[index + 1]
        }
        if isUITesting, let index = arguments.firstIndex(of: "-uiIntentReply"), arguments.indices.contains(index + 1) {
            intentReply = arguments[index + 1]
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
    let storagePreferences: StoragePreferences
    let storage: StorageManager
    let notificationPreferences: NotificationPreferences
    let notificationCenter: any NotificationCenterClient
    let notificationPrompt: NotificationPrompt
    let notificationRoutes = NotificationRouteInbox()
    let pushRegistrar: PushRegistrar
    let activity: AppActivity
    private let notifier: NewMailNotifier
    private(set) var notificationDelegate: NotificationDelegate?
    private var isStarted = false

    /// The process-wide container: the app delegate needs it before the first scene exists (background launches).
    static let shared = AppContainer()

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        let launch = LaunchOptions(arguments: arguments)
        self.launch = launch
        var configuration = Self.liveConfiguration()
        var defaults = UserDefaults.standard
        #if DEBUG
        if launch.isUITesting {
            if let text = launch.intentWrite { IntentHandoff.shared.hand(.write(text)) }
            if let text = launch.intentReply { IntentHandoff.shared.hand(.reply(text)) }
            configuration = UITestFixtures.configuration(dueFollowUp: launch.hasDueFollowUp)
            if !launch.keepsDefaults { UserDefaults.standard.removePersistentDomain(forName: "tm.uitesting") }
            defaults = UserDefaults(suiteName: "tm.uitesting") ?? defaults
        }
        #endif
        environment = AppEnvironment(configuration: configuration)
        drive = DriveHub(environment: environment, usesBackgroundSession: !launch.isUITesting)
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

        // Offline, storage and notifications (plans/02 I7). A UI test gets a notification center that needs no system dialog.
        var center: any NotificationCenterClient = SystemNotificationCenter()
        var sharedDefaults = PushAppGroup.defaults
        var mirror: UserDefaults? = PushAppGroup.identifier == nil ? nil : sharedDefaults
        #if DEBUG
        if launch.isUITesting {
            center = UITestNotificationCenter()
            sharedDefaults = defaults
            mirror = nil
        }
        #endif
        let storagePreferences = StoragePreferences(defaults: defaults)
        let notificationPreferences = NotificationPreferences(defaults: defaults, mirror: mirror, center: center)
        let storage = StorageManager(environment: environment, preferences: storagePreferences)
        var registersForPush = PushRegistrar.isConfiguredInBuild
        #if DEBUG
        // The UI tests run against the fake server, which has no push registration.
        if launch.isUITesting { registersForPush = false }
        #endif
        let registrar = PushRegistrar(environment: environment, preferences: notificationPreferences, isConfigured: registersForPush)
        self.storagePreferences = storagePreferences
        self.storage = storage
        self.notificationPreferences = notificationPreferences
        notificationCenter = center
        pushRegistrar = registrar
        notificationPrompt = NotificationPrompt(
            preferences: notificationPreferences, registrar: registrar, isActive: !launch.isUITesting || launch.showsNotificationPrompt)
        let activityBox = ActivityBox()
        let notifier = NewMailNotifier(
            environment: environment, preferences: notificationPreferences, center: center,
            notified: NotifiedMessages(defaults: sharedDefaults), defaults: defaults,
            isForeground: { activityBox.activity?.isForeground ?? false })
        let activity = AppActivity(
            environment: environment, notifier: notifier, storage: storage, notifications: notificationPreferences,
            prefetcher: AttachmentPrefetcher(preferences: storagePreferences))
        activityBox.activity = activity
        self.activity = activity
        self.notifier = notifier
        activity.start = { [weak self] in await self?.start() }
        var cleanup = SignOutCleanup(drive: drive, compose: compose, attachments: AttachmentCache())
        cleanup.hasOtherAccounts = { [weak self] in (self?.environment.sessions.count ?? 0) > 1 }
        environment.onSignOut = { [cleanup] in await cleanup.run($0) }
    }

    /// Makes the system report taps and buttons of notifications to this container. The system keeps the delegate weakly.
    func installNotificationDelegate() {
        let delegate = NotificationDelegate { [weak self] action, info, text in
            await self?.handleNotification(action: action, info: info, text: text)
        }
        notificationDelegate = delegate
        UNUserNotificationCenter.current().delegate = delegate
    }

    /// A tap opens the conversation; a button queues its change. Both wait for the accounts to be open first.
    func handleNotification(action: String, info: [String: String], text: String?) async {
        if action == UNNotificationDefaultActionIdentifier {
            notificationRoutes.link = info[NotificationRoute.Key.link].flatMap(URL.init(string:))
            return
        }
        guard action != UNNotificationDismissActionIdentifier else { return }
        await start()
        let background = BackgroundWork("notification action")
        _ = await NotificationActionHandler(environment: environment).perform(action: action, userInfo: info, text: text)
        await notifier.updateBadge()
        background.end()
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

    /// The system relaunched the app because its background session for Drive uploads has events: opens the accounts and
    /// starts their upload queues, which pick up the parts that finished meanwhile.
    func resumeBackgroundUploads() async {
        await start()
        drive.resumeUploads(for: environment.sessions)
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

/// Lets the notifier ask the activity for the foreground state although the activity is built after the notifier.
@MainActor
private final class ActivityBox {
    var activity: AppActivity?
}
