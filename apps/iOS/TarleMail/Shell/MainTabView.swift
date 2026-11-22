import SwiftUI
import TMDesign
import TMFeatures

/// The tabs of plans/02 section 2: a tab bar on the iPhone, a collapsible sidebar on the iPad. Drive, Contacts and
/// Administration only show for accounts whose key and role allow them.
struct MainTabView: View {
    let accountsModel: AccountsModel
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        if let session = environment.activeSession {
            let features = session.features
            TabView(selection: $router.tab) {
                Tab("Mail", systemImage: "envelope", value: AppTab.mail) {
                    MailTab(session: session)
                        .id(session.id)
                }
                if features.drive {
                    Tab("Drive", systemImage: "externaldrive", value: AppTab.drive) {
                        ComingSoonView(title: "Drive", systemImage: "externaldrive")
                    }
                }
                if features.contacts {
                    Tab("Contacts", systemImage: "person.crop.circle", value: AppTab.contacts) {
                        ComingSoonView(title: "Contacts", systemImage: "person.crop.circle")
                    }
                }
                if features.admin {
                    Tab("Administration", systemImage: "gearshape.2", value: AppTab.admin) {
                        ComingSoonView(title: "Administration", systemImage: "gearshape.2")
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

/// Placeholder of a tab that a later package fills.
private struct ComingSoonView: View {
    let title: LocalizedStringKey
    let systemImage: String

    var body: some View {
        NavigationStack {
            EmptyStateView(title: "Coming soon", systemImage: systemImage, message: "This area is not available in the app yet.")
                .navigationTitle(title)
        }
    }
}
