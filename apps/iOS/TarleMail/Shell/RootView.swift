import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// One window: opens the accounts, then shows the onboarding or the tabs, with the lock and the privacy cover on top.
struct RootView: View {
    let container: AppContainer
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppLock.self) private var lock
    @Environment(ComposeCoordinator.self) private var composer
    @Environment(\.scenePhase) private var scenePhase
    @State private var router = AppRouter()
    @State private var isReady = false
    @State private var pendingCompose: ComposeRequest.Kind?
    @State private var sharedDrive = SharedDriveImporter()
    /// Tells `AppActivity` which scene a phase change belongs to; the app is in the foreground while one scene is.
    @State private var sceneID = UUID()
    @SceneStorage("tm.router") private var storedRouter = ""

    var body: some View {
        content
            .environment(router)
            .overlay {
                if lock.isLocked || (lock.isEnabled && scenePhase != .active) {
                    LockView(lock: lock, isLocked: lock.isLocked)
                }
            }
            .fullScreenCover(isPresented: $router.isAddingAccount) {
                OnboardingView(model: container.accountsModel, canCancel: true) {
                    router.isAddingAccount = false
                }
            }
            .onOpenURL { open($0) }
            .discardingRestoredScenes(container.launch.discardsRestoredScenes)
            .onChange(of: scenePhase, initial: true) {
                Task { await container.activity.scenePhaseChanged(scene: sceneID, phase: scenePhase) }
            }
            .onChange(of: scenePhase) {
                lock.scenePhaseChanged(scenePhase)
                // Items the Share Extension left while the app was in the background.
                if scenePhase == .active, isReady, let session = environment.activeSession { composer.resumeUnfinished(in: session) }
                if scenePhase == .active, isReady { Task { await importSharedDriveItems() } }
            }
            .onChange(of: environment.sessions.isEmpty) { _, isEmpty in
                // The last account signed out: the settings sheet goes with the tabs and must not come back.
                if isEmpty { router.isSettingsPresented = false }
            }
            .onChange(of: router.snapshot(account: environment.activeAccountID)) { _, value in storedRouter = value }
            .onChange(of: environment.sessions.map(\.id), initial: true) { container.activity.observe(environment.sessions) }
            .onChange(of: container.notificationRoutes.link, initial: true) { _, link in
                // A tap on a notification: the account may still be opening, `open` keeps the link until it is.
                guard let link else { return }
                container.notificationRoutes.link = nil
                open(link)
            }
            .task { await start() }
    }

    @ViewBuilder
    private var content: some View {
        if !isReady {
            LoadingStateView()
        } else if environment.sessions.isEmpty {
            OnboardingView(model: container.accountsModel, canCancel: false) {}
        } else {
            MainTabView(accountsModel: container.accountsModel)
        }
    }

    private func start() async {
        await container.start()
        router.restore(from: storedRouter, in: environment)
        if let url = container.launch.deepLink { open(url) }
        router.applyPending(in: environment)
        router.discardPending()
        isReady = true
        await container.pushRegistrar.syncAtLaunch()
        // Drafts the system ended with the app, and what the Share Extension left, open again (plans/02 I5.3, I5.5).
        if let session = environment.activeSession {
            if let kind = pendingCompose { composer.open(kind, in: session) }
            composer.resumeUnfinished(in: session)
        }
        pendingCompose = nil
        await importSharedDriveItems()
    }

    /// Files the Share Extension saved for Drive go into the upload queue of their account (plans/02 I5.5).
    private func importSharedDriveItems() async {
        guard let directory = SharedHandoff.directory(createIfNeeded: false) else { return }
        await sharedDrive.run(in: directory) { files, account, folder in
            let session = account.flatMap { environment.session(for: AccountID(rawValue: $0)) } ?? environment.activeSession
            guard let session, session.account.scopes.contains(AccountFeatures.Scope.drive) else { return false }
            let transfers = container.drive.transfers(for: session)
            guard let staged = try? await transfers.stage(files) else { return false }
            await transfers.upload(staged, into: folder)
            return true
        }
    }

    /// `mailto:` and `tarlemail://compose` open the composer; the other links (`AppLink`) navigate.
    private func open(_ url: URL) {
        guard let link = AppLink.parse(url) else { return }
        if case .compose(let kind) = link {
            if let session = environment.activeSession { composer.open(kind, in: session) } else { pendingCompose = kind }
        } else {
            router.handle(link, in: environment)
        }
    }
}

/// The lock screen, and the plain cover that hides the mail in the app switcher.
private struct LockView: View {
    let lock: AppLock
    let isLocked: Bool

    var body: some View {
        ZStack {
            TMColor.background.ignoresSafeArea()
            if isLocked {
                VStack(spacing: 16) {
                    Image(systemName: "lock.fill")
                        .font(.largeTitle)
                        .foregroundStyle(TMColor.accent)
                        .accessibilityHidden(true)
                    Text("Tarle Mail is locked")
                        .font(TMTypography.screenTitle)
                    Button("Unlock") { Task { await lock.unlock() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(lock.isAuthenticating)
                        .accessibilityIdentifier("unlock-button")
                    if let failure = lock.lastFailure {
                        Text(failure)
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding()
            } else {
                Image(systemName: "envelope.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(TMColor.accent)
                    .accessibilityHidden(true)
            }
        }
        .task(id: isLocked) {
            if isLocked { await lock.unlock() }
        }
    }
}
