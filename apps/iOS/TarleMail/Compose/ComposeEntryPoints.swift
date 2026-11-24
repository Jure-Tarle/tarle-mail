import SwiftUI
import TMDesign
import TMFeatures
import TMMailContent
import UIKit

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
        .accessibilityLabel("New Message")
        .accessibilityIdentifier("compose-button")
    }
}

extension View {
    /// Puts the floating compose button in a bottom inset of the scrolling content, so the last row can scroll clear of
    /// it. The `footer` (the sync status line) sits under the button in the same inset and is never covered by it.
    func floatingComposeButton<Footer: View>(
        session: AccountSession, isShown: Bool, @ViewBuilder footer: () -> Footer
    ) -> some View {
        let footer = footer()
        return safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if isShown {
                    FloatingComposeButton(session: session)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 20)
                        .padding(.vertical, 12)
                }
                footer
            }
        }
    }

    func floatingComposeButton(session: AccountSession, isShown: Bool) -> some View {
        floatingComposeButton(session: session, isShown: isShown) { EmptyView() }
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
    /// Set when the composer was closed: the window renders nothing while the system takes it away, and does not build the
    /// session of its request again (the coordinator has released it).
    @State private var isClosed = false
    @State private var sceneID = UUID()
    @State private var sceneSession: UISceneSession?
    #if DEBUG
    /// UI tests: this window was restored by the system from a previous launch, not opened by this process.
    @State private var isStaleForTests: Bool
    #endif

    init(container: AppContainer, request: ComposeRequest) {
        self.container = container
        self.request = request
        #if DEBUG
        _isStaleForTests = State(initialValue: container.launch.isUITesting && container.compose.sessions[request.id] == nil)
        #endif
    }

    private var isDiscardedForTests: Bool {
        #if DEBUG
        isStaleForTests && container.launch.discardsRestoredScenes
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            if isClosed || isDiscardedForTests {
                // Blank until the system has taken the window away (and, in a test, until the main window has destroyed a
                // restored session): nothing here may match a test's query.
                Color.clear
            } else if !isReady {
                LoadingStateView()
            } else if let account = environment.session(for: request.account) {
                ComposerView(session: container.compose.session(for: request, account: account)) { close() }
            } else {
                EmptyStateView(
                    title: "Account not available", systemImage: "person.crop.circle.badge.exclamationmark",
                    message: "Sign in again to write this message.")
            }
        }
        .overlay {
            if lock.isLocked { TMColor.background.ignoresSafeArea() }
        }
        .background { SceneSessionReader { sceneSession = $0 } }
        .onChange(of: scenePhase, initial: true) {
            Task { await container.activity.scenePhaseChanged(scene: sceneID, phase: scenePhase) }
        }
        #if DEBUG
        .task(id: sceneSession?.persistentIdentifier) { await activateMainWindowIfStaleForTests() }
        #endif
        .task {
            await container.start()
            isReady = true
        }
    }

    /// Closes the window. Another window of the app is brought forward first: when the front scene goes away alone,
    /// the system leaves the app for the Home Screen instead of showing the mail window again. The scene session is
    /// destroyed with UIKit: `dismissWindow` left the scene alive in the background, and once the coordinator released the
    /// composer it showed "Preparing message…" as a window of its own.
    private func close() {
        isClosed = true
        bringAnotherSceneForward()
        if let sceneSession {
            UIApplication.shared.requestSceneSessionDestruction(sceneSession, options: nil, errorHandler: nil)
        } else {
            dismissWindow(id: "compose", value: request)
        }
    }

    /// Activates another window of the app: a connected one, else a restored main window that is not connected yet (at
    /// a launch the restored composer can be the only scene). A composer window is never the choice, and a new window is
    /// opened only when nothing else exists.
    private func bringAnotherSceneForward() {
        let application = UIApplication.shared
        let others = application.openSessions.filter {
            $0.role == .windowApplication && $0.persistentIdentifier != sceneSession?.persistentIdentifier
                && $0.stateRestorationActivity?.userInfo?["com.apple.SwiftUI.sceneID"] as? String != "compose"
        }
        let other = others.first { $0.scene != nil } ?? others.first
        application.requestSceneSessionActivation(other, userActivity: nil, options: nil, errorHandler: nil)
    }

    #if DEBUG
    /// UI tests (`-uiTesting`) only: the system restores the composer windows of the previous run at the next launch, in
    /// front of the main window, and at a launch only the scene that was in front is connected. A restored composer
    /// therefore brings the main window forward; the main window then discards the restored sessions
    /// (`UITestScenes.discardOtherSessions`, `-uiDiscardScenes`). Closing the front scene alone would end the app.
    private func activateMainWindowIfStaleForTests() async {
        guard isStaleForTests else { return }
        bringAnotherSceneForward()
    }
    #endif
}

/// Hands the scene session of the window it sits in to `onSession`.
struct SceneSessionReader: UIViewRepresentable {
    let onSession: (UISceneSession) -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.onSession = onSession
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.onSession = onSession
    }

    final class Probe: UIView {
        var onSession: (UISceneSession) -> Void = { _ in }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let session = window?.windowScene?.session else { return }
            Task { @MainActor in onSession(session) }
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
