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
    @Environment(AppLock.self) private var lock
    @Environment(ToastCenter.self) private var toasts
    @Environment(DriveHub.self) private var drive
    @Environment(NotificationPrompt.self) private var notificationPrompt
    @State private var keyboard = KeyboardActions()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var router = router
        if let session = environment.activeSession {
            let features = session.features
            TabView(selection: Binding(
                get: { router.tab },
                set: { tab in
                    // The compose button stays a button: it opens a new message and the tab that was open stays selected.
                    if tab == .compose {
                        composer.open(.new, in: session)
                    } else {
                        router.tab = tab
                    }
                })
            ) {
                Tab("Mail", systemImage: "envelope", value: AppTab.mail) {
                    MailTab(session: session)
                        .id(session.id)
                        .overlay { ToastOverlay(center: toasts) }
                }
                if features.drive {
                    Tab("Drive", systemImage: "externaldrive", value: AppTab.drive) {
                        DriveTab(session: session)
                            .id(session.id)
                            .overlay { ToastOverlay(center: toasts) }
                    }
                }
                if features.contacts {
                    Tab("Contacts", systemImage: "person.crop.circle", value: AppTab.contacts) {
                        ContactsTab(session: session)
                            .id(session.id)
                            .overlay { ToastOverlay(center: toasts) }
                    }
                }
                if features.admin {
                    Tab("Administration", systemImage: "gearshape.2", value: AppTab.admin) {
                        AdminTab(session: session)
                            .id(session.id)
                            .overlay { ToastOverlay(center: toasts) }
                    }
                }
                if sizeClass == .compact {
                    // "New Message" as the round button the tab bar sets apart at its trailing end, as Mail does. It
                    // never shows its content: selecting it opens the composer (see the selection binding above).
                    Tab("New Message", systemImage: "square.and.pencil", value: AppTab.compose, role: .prominent) {
                        Color.clear
                    }
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            // Sheets are presented above the lock screen, so they wait while the app is locked; the dismissal the lock causes is
            // not written back, so an open sheet comes back after the unlock.
            .sheet(isPresented: Binding(get: { router.isSettingsPresented && !lock.isLocked }, set: { if $0 || !lock.isLocked { router.isSettingsPresented = $0 } })) {
                SettingsView(accountsModel: accountsModel)
            }
            .sheet(isPresented: Binding(
                get: { router.isAssistantPresented && features.agent && !lock.isLocked },
                set: { if $0 || !lock.isLocked { router.isAssistantPresented = $0 } })
            ) {
                AssistantSheet(session: session, currentMessageID: router.emailID, question: router.assistantQuestion)
                    .onAppear { router.assistantQuestion = nil }
            }
            .onChange(of: IntentHandoff.shared.pending, initial: true) { runIntent(in: session) }
            .onChange(of: router.emailID) { if IntentHandoff.shared.waitsForMail { runIntent(in: session) } }
            .sheet(isPresented: Binding(get: { notificationPrompt.isPresented && !lock.isLocked }, set: { if $0 || !lock.isLocked { notificationPrompt.isPresented = $0 } })) {
                NotificationPromptView(prompt: notificationPrompt)
            }
            .onChange(of: router.selection) { _, selection in
                // The first time an inbox opens, the app explains what notifications are for (plans/02 I7.3).
                if selection?.isInbox == true { Task { await notificationPrompt.inboxOpened() } }
            }
            .sheet(item: Binding(get: { composer.presentedSession(isLocked: lock.isLocked) }, set: { composer.setPresentedSession($0, isLocked: lock.isLocked) })) { session in
                ComposerView(session: session) { composer.presented = nil }
                    .presentationDetents([.large])
            }
            .onChange(of: composer.windowRequest, initial: true) { openPendingComposerWindow() }
            .onChange(of: lock.isLocked) { openPendingComposerWindow() }
            .task(id: features.drive ? session.id : nil) {
                // The upload queue of the account comes back and runs at launch, whichever tab is open.
                if features.drive { _ = drive.transfers(for: session) }
            }
            .onChange(of: scenePhase) { _, phase in drive.scenePhaseChanged(phase) }
            .focusedSceneValue(\.mailShortcuts, shortcuts(for: session))
            .confirmationDialog(
                "Delete this conversation?", isPresented: Binding(get: { keyboard.pendingDelete != nil }, set: { if !$0 { keyboard.cancelDelete() } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { keyboard.confirmDelete(router: router, toasts: toasts) }
            }
            .onShake(isActive: toasts.current?.action != nil) { toasts.performAction() }
            .onChange(of: features, initial: true) { _, features in
                // A Drive link that came before the profile did.
                if router.driveItem != nil { router.openDrive(for: features) }
                // The account lost the feature (or another account became active): do not stay on a tab that is gone.
                switch router.tab {
                case .drive where !features.drive, .contacts where !features.contacts, .admin where !features.admin:
                    router.tab = .mail
                default: break
                }
            }
        }
    }

    /// What the hardware keyboard can do in this scene (``MailCommands``). The actions on a message need one to be open.
    /// A composer window waits for the unlock too.
    /// Runs what Siri or a shortcut asked for. Without the assistant on the account, a new mail opens plain.
    private func runIntent(in session: AccountSession) {
        let handoff = IntentHandoff.shared
        if case .reply = handoff.pending, session.features.agent, router.emailID == nil {
            // Siri was asked to reply but no mail is open: the reply opens with the next mail the user opens.
            if !handoff.waitsForMail {
                handoff.wait()
                toasts.show(Toast(message: String(localized: "Open the mail you want to reply to.")))
            }
            return
        }
        guard let request = handoff.take() else { return }
        switch request {
        case .ask(let question):
            guard session.features.agent else { return }
            router.assistantQuestion = question
            router.isAssistantPresented = true
        case .write(let instruction):
            composer.open(.new, in: session, writesWithAI: session.features.agent, aiInstruction: instruction)
        case .reply(let instruction):
            guard session.features.agent else { return }
            keyboard.compose(
                { .reply($0) }, session: session, router: router, composer: composer, writesWithAI: true, aiInstruction: instruction)
        }
    }

    private func openPendingComposerWindow() {
        guard let request = composer.takeWindowRequest(isLocked: lock.isLocked) else { return }
        openWindow(id: "compose", value: request)
    }

    private func shortcuts(for session: AccountSession) -> MailShortcuts {
        let hasMessage = router.tab == .mail && router.emailID != nil
        func onMessage(_ action: @escaping () -> Void) -> (() -> Void)? { hasMessage ? action : nil }
        let router = router
        let composer = composer
        let toasts = toasts
        let keyboard = keyboard
        return MailShortcuts(
            newMessage: { composer.open(.new, in: session) },
            search: {
                router.tab = .mail
                router.searchRequests += 1
            },
            refresh: { Task { await session.refresh() } },
            reply: onMessage { keyboard.compose({ .reply($0) }, session: session, router: router, composer: composer) },
            replyAll: onMessage { keyboard.compose({ .replyAll($0) }, session: session, router: router, composer: composer) },
            forward: onMessage { keyboard.compose({ .forward($0) }, session: session, router: router, composer: composer) },
            archive: onMessage { keyboard.perform(.archive, session: session, router: router, toasts: toasts) },
            delete: onMessage { keyboard.perform(.delete, session: session, router: router, toasts: toasts) },
            markSpam: onMessage { keyboard.perform(.markSpam, session: session, router: router, toasts: toasts) },
            toggleRead: onMessage { keyboard.perform(.toggleRead, session: session, router: router, toasts: toasts) },
            toggleFlag: onMessage { keyboard.perform(.toggleFlag, session: session, router: router, toasts: toasts) },
            nextMessage: hasMessage && keyboard.canMove(by: 1, router: router) ? { keyboard.move(by: 1, router: router) } : nil,
            previousMessage: hasMessage && keyboard.canMove(by: -1, router: router) ? { keyboard.move(by: -1, router: router) } : nil)
    }
}
