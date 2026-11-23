import SwiftUI
import TMDesign
import TMFeatures
import TMMailContent

/// The "New Message" button of the Mail tab: in the bottom bar on the iPhone, in the toolbar on the iPad.
struct ComposeButton: View {
    let session: AccountSession
    @Environment(ComposeCoordinator.self) private var composer

    var body: some View {
        Button {
            composer.open(.new, in: session)
        } label: {
            Label("New Message", systemImage: "square.and.pencil")
        }
        .accessibilityIdentifier("compose-button")
    }
}

/// The "New Message" button on the iPhone: a round button at the bottom right above the tab bar. A bottom toolbar
/// would sit under the tab bar, which the Mail tab always shows.
struct FloatingComposeButton: View {
    let session: AccountSession
    @Environment(ComposeCoordinator.self) private var composer

    var body: some View {
        Button {
            composer.open(.new, in: session)
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.title2)
                .foregroundStyle(TMColor.onAccent)
                .frame(width: 56, height: 56)
                .background(TMColor.accent, in: Circle())
                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
        .padding(.trailing, 20)
        .padding(.bottom, 16)
        .accessibilityLabel("New Message")
        .accessibilityIdentifier("compose-button")
    }
}

/// The root of an iPad composer window: waits for the accounts to open, then shows the composer of its request.
struct ComposeWindowRoot: View {
    let container: AppContainer
    let request: ComposeRequest
    @Environment(AppEnvironment.self) private var environment
    @Environment(AppLock.self) private var lock
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.scenePhase) private var scenePhase
    @State private var isReady = false
    @State private var sceneID = UUID()

    var body: some View {
        Group {
            if !isReady {
                LoadingStateView()
            } else if let account = environment.session(for: request.account) {
                ComposerView(session: container.compose.session(for: request, account: account)) {
                    dismissWindow(id: "compose", value: request)
                }
            } else {
                EmptyStateView(
                    title: "Account not available", systemImage: "person.crop.circle.badge.exclamationmark",
                    message: "Sign in again to write this message.")
            }
        }
        .overlay {
            if lock.isLocked { TMColor.background.ignoresSafeArea() }
        }
        .onChange(of: scenePhase, initial: true) {
            Task { await container.activity.scenePhaseChanged(scene: sceneID, phase: scenePhase) }
        }
        .task {
            await container.start()
            isReady = true
        }
    }
}

extension MailtoComponents {
    /// The link the components came from, to open the composer with them.
    var url: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = to.joined(separator: ",")
        var items: [URLQueryItem] = []
        if !cc.isEmpty { items.append(URLQueryItem(name: "cc", value: cc.joined(separator: ","))) }
        if !bcc.isEmpty { items.append(URLQueryItem(name: "bcc", value: bcc.joined(separator: ","))) }
        if let subject { items.append(URLQueryItem(name: "subject", value: subject)) }
        if let body { items.append(URLQueryItem(name: "body", value: body)) }
        components.queryItems = items.isEmpty ? nil : items
        return components.url
    }
}
