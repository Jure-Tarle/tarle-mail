import SwiftUI
import TMDesign
import TMFeatures

/// The tabs of plans/02 section 2: a tab bar on the iPhone, a collapsible sidebar on the iPad. Drive, Contacts and
/// Administration only show for accounts whose key and role allow them.
struct MainTabView: View {
    let accountsModel: AccountsModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router
    @Environment(ComposeCoordinator.self) private var composer
    @Environment(ToastCenter.self) private var toasts
    @Environment(DriveHub.self) private var drive
    @Environment(NotificationPrompt.self) private var notificationPrompt
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var router = router
        @Bindable var composer = composer
        @Bindable var notificationPrompt = notificationPrompt
        if let session = environment.activeSession {
            let features = session.features
            TabView(selection: $router.tab) {
                Tab("Mail", systemImage: "envelope", value: AppTab.mail) {
                    MailTab(session: session)
                        .id(session.id)
                }
                if features.drive {
                    Tab("Drive", systemImage: "externaldrive", value: AppTab.drive) {
                        DriveTab(session: session)
                            .id(session.id)
                    }
                }
                if features.contacts {
                    Tab("Contacts", systemImage: "person.crop.circle", value: AppTab.contacts) {
                        ContactsTab(session: session)
                            .id(session.id)
                    }
                }
                if features.admin {
                    Tab("Administration", systemImage: "gearshape.2", value: AppTab.admin) {
                        AdminTab(session: session)
                            .id(session.id)
                    }
                }
                Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                    SearchTabView(session: session)
                        .id(session.id)
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .sheet(isPresented: $router.isSettingsPresented) {
                SettingsView(accountsModel: accountsModel)
            }
            .sheet(isPresented: $notificationPrompt.isPresented) {
                NotificationPromptView(prompt: notificationPrompt)
            }
            .onChange(of: router.selection) { _, selection in
                // The first time an inbox opens, the app explains what notifications are for (plans/02 I7.3).
                if selection?.isInbox == true { Task { await notificationPrompt.inboxOpened() } }
            }
            .sheet(item: $composer.presented) { session in
                ComposerView(session: session) { composer.presented = nil }
                    .presentationDetents([.large])
            }
            .onChange(of: composer.windowRequest, initial: true) { _, request in
                guard let request else { return }
                composer.windowRequest = nil
                openWindow(id: "compose", value: request)
            }
            .task(id: features.drive ? session.id : nil) {
                // The upload queue of the account comes back and runs at launch, whichever tab is open.
                if features.drive { _ = drive.transfers(for: session) }
            }
            .onChange(of: scenePhase) { _, phase in drive.scenePhaseChanged(phase) }
            .overlay { ToastOverlay(center: toasts) }
            .onShake(isActive: toasts.current?.action != nil) { toasts.performAction() }
            .onChange(of: features) { _, features in
                // The account lost the feature (or another account became active): do not stay on a tab that is gone.
                switch router.tab {
                case .drive where !features.drive, .contacts where !features.contacts, .admin where !features.admin:
                    router.tab = .mail
                default: break
                }
            }
        }
    }
}
