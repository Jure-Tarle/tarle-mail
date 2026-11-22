import SwiftUI
import TMDesign
import TMFeatures

/// One window: opens the accounts, then shows the onboarding or the tabs, with the lock and the privacy cover on top.
struct RootView: View {
    let container: AppContainer
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppLock.self) private var lock
    @Environment(\.scenePhase) private var scenePhase
    @State private var router = AppRouter()
    @State private var isReady = false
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
            .onOpenURL { router.handle($0, in: environment) }
            .onChange(of: scenePhase) { lock.scenePhaseChanged(scenePhase) }
            .onChange(of: environment.sessions.isEmpty) { _, isEmpty in
                // The last account signed out: the settings sheet goes with the tabs and must not come back.
                if isEmpty { router.isSettingsPresented = false }
            }
            .onChange(of: router.snapshot(account: environment.activeAccountID)) { _, value in storedRouter = value }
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
        if let url = container.launch.deepLink { router.handle(url, in: environment) }
        router.applyPending(in: environment)
        router.discardPending()
        isReady = true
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
