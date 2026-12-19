import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// A step of the stack below the list of areas.
enum AdminRoute: Hashable {
    case area(AdminArea)
    case user(String)
    case mailbox(String)
    case domain(String)
    case webhook(String)
}

/// The Administration tab (plans/02 I9). Only admins who signed in with a device key get it. While locked it asks for the
/// password and a code; unlocked it lists the areas of the admin token, with the time left and the lock button.
struct AdminTab: View {
    let session: AccountSession
    @Environment(AdminHub.self) private var hub
    @State private var path: [AdminRoute] = []

    var body: some View {
        let workspace = hub.workspace(for: session)
        NavigationStack(path: $path) {
            AdminHome(workspace: workspace)
                .navigationDestination(for: AdminRoute.self) { route in
                    destination(route, workspace: workspace)
                }
        }
        .task { workspace.open() }
        .onChange(of: workspace.unlock.state) { _, _ in
            workspace.stateChanged()
            if workspace.gate != .open { path = [] }
        }
        .modifier(MXConflictDialog(workspace: workspace))
        .sheet(item: Binding(get: { workspace.webhookEditor }, set: { workspace.webhookEditor = $0 })) { target in
            WebhookEditorSheet(workspace: workspace, target: target) { workspace.webhookEditor = nil }
        }
        .sheet(
            isPresented: Binding(
                get: { workspace.system.revealedSecret != nil && workspace.webhookEditor == nil },
                set: { if !$0 { workspace.system.dismissSecret() } })
        ) {
            if let secret = workspace.system.revealedSecret { SecretSheet(workspace: workspace, secret: secret) }
        }
        .sheet(isPresented: Binding(get: { workspace.isUnlockSheetShown }, set: { if !$0 { workspace.isUnlockRequested = false } })) {
            AdminUnlockSheet(workspace: workspace)
        }
        .accessibilityIdentifier("admin")
    }

    @ViewBuilder
    private func destination(_ route: AdminRoute, workspace: AdminWorkspace) -> some View {
        switch route {
        case .area(let area): areaScreen(area, workspace: workspace)
        case .user(let id): UserDetailScreen(workspace: workspace, id: id)
        case .mailbox(let id): MailboxDetailScreen(workspace: workspace, id: id)
        case .domain(let id): DomainDetailScreen(workspace: workspace, id: id)
        case .webhook(let id): WebhookDetailScreen(workspace: workspace, id: id)
        }
    }

    @ViewBuilder
    private func areaScreen(_ area: AdminArea, workspace: AdminWorkspace) -> some View {
        if workspace.gate == .open, workspace.areas.contains(area) {
            switch area {
            case .users: UsersScreen(workspace: workspace)
            case .mailboxes: MailboxesScreen(workspace: workspace)
            case .domains: DomainsScreen(workspace: workspace)
            case .routing: RoutingScreen(workspace: workspace)
            case .system: SystemScreen(workspace: workspace)
            }
        } else {
            PermissionDeniedView(reason: "Your administrator role does not include this area.")
                .accessibilityIdentifier("admin.forbidden")
        }
    }
}

// MARK: Home

/// The root of the tab: the gate states, or the list of areas.
private struct AdminHome: View {
    let workspace: AdminWorkspace

    var body: some View {
        Group {
            switch workspace.gate {
            case .forbidden:
                PermissionDeniedView(reason: "Administration is only for administrators who signed in on this device with a device key.")
                    .accessibilityIdentifier("admin.forbidden")
            case .needsWeb(let reason):
                AdminNeedsWebView(workspace: workspace, reason: reason)
            case .locked:
                EmptyStateView(
                    title: "Administration is locked", systemImage: "lock",
                    message: "Unlock it with your password and a code from your authenticator app. It locks itself after 12 hours.",
                    action: StateAction("Unlock…") { workspace.isUnlockRequested = true })
                    .accessibilityIdentifier("admin.locked")
            case .open:
                areas
            }
        }
        .navigationTitle("Administration")
        .inlineTitleAtAccessibilitySize()
        .toolbar {
            if workspace.gate == .open {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Lock Administration", systemImage: "lock.open") { Task { await workspace.lock() } }
                        .accessibilityIdentifier("admin.lock")
                }
            }
        }
    }

    private var areas: some View {
        List {
            Section {
                ForEach(workspace.areas, id: \.self) { area in
                    NavigationLink(value: AdminRoute.area(area)) {
                        Label(area.title, systemImage: area.symbol)
                            .titleOnlyAtAccessibilitySize()
                    }
                    .accessibilityIdentifier("admin.area.\(area.rawValue)")
                }
            } footer: {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    if let left = workspace.unlock.remaining(at: timeline.date) {
                        Label {
                            Text("Locks in \(AdminCountdown.text(left))")
                                .monospacedDigit()
                        } icon: {
                            Image(systemName: "timer")
                        }
                        .foregroundStyle(left < 600 ? TMColor.warning : TMColor.secondaryLabel)
                        .accessibilityLabel(Text("Locks in \(AdminCountdown.spoken(left))"))
                        .accessibilityIdentifier("admin.expiry")
                    }
                }
            }
        }
        .accessibilityIdentifier("admin.areas")
    }
}

/// The account cannot unlock natively: the reason and the link to the web administration.
private struct AdminNeedsWebView: View {
    let workspace: AdminWorkspace
    let reason: AdminUnlockModel.Unavailable

    var body: some View {
        ContentUnavailableView {
            Label("Administration needs the web app", systemImage: "globe")
        } description: {
            Text(
                reason == .passkeyOnly
                    ? "This account has no password, so the administration cannot be unlocked in the app. Use the web administration."
                    : "Set up an authenticator app (TOTP) for this account in the web app. After that you can unlock the administration here.")
        } actions: {
            WebOnlyButton(action: .administration, workspace: workspace)
                .buttonStyle(.borderedProminent)
        }
        .accessibilityIdentifier("admin.needsWeb")
    }
}

// MARK: Unlock sheet

/// The account a password form is for, as its username field. Password AutoFill pairs a password with a username
/// field; a form without one takes the next text field (the code) for the username and fills the e-mail address in
/// there. With this field the address lands here, the password in the password field, and the code field is left to
/// the one-time code suggestion. It is read-only: the form is always for the signed-in account.
struct AccountUsernameField: View {
    let email: String
    let identifier: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the accessibility sizes a one-line field cuts the address off; there it wraps.
        TextField("Account", text: .constant(email), axis: typeSize.isAccessibilitySize ? .vertical : .horizontal)
            .textContentType(.username)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .foregroundStyle(TMColor.secondaryLabel)
            .accessibilityLabel(Text("Account"))
            .accessibilityIdentifier(identifier)
    }
}

/// Password and authenticator code for the 12-hour admin token, in two steps: first the password, then the code.
/// On one form Password AutoFill took the code field for the username; with the code on a step of its own, the code
/// field is left to the one-time code suggestion. Both go to the server together once the code is in. A rate limit
/// shows the seconds left.
struct AdminUnlockSheet: View {
    let workspace: AdminWorkspace
    @State private var password = ""
    @State private var code = ""
    @State private var step = Step.password
    @FocusState private var field: Step?

    private enum Step { case password, code }

    var body: some View {
        let unlock = workspace.unlock
        NavigationStack {
            Form {
                switch step {
                case .password: passwordStep(unlock)
                case .code: codeStep(unlock)
                }
                if unlock.problem != nil {
                    Section { AdminProblemLabel(problem: unlock.problem, identifier: "admin.unlock.problem") }
                }
            }
            .navigationTitle("Unlock Administration")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { workspace.isUnlockRequested = false }
                        .accessibilityIdentifier("admin.unlock.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    switch step {
                    case .password:
                        Button("Next", action: showCodeStep)
                            .disabled(password.isEmpty)
                            .accessibilityIdentifier("admin.unlock.next")
                    case .code:
                        // Re-read every second, so the button comes back when a rate limit has run out.
                        TimelineView(.periodic(from: .now, by: 1)) { timeline in
                            HStack {
                                if unlock.isUnlocking { ProgressView() }
                                Button("Unlock") { Task { await submit() } }
                                    .disabled(code.isEmpty || unlock.isUnlocking || unlock.retryRemaining(at: timeline.date) != nil)
                                    .accessibilityIdentifier("admin.unlock.submit")
                            }
                        }
                    }
                }
            }
            .onAppear { field = step }
            .onChange(of: step) { _, step in field = step }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private func passwordStep(_ unlock: AdminUnlockModel) -> some View {
        if unlock.state == .relocked {
            Section {
                Label(
                    "The administration was locked: the time ran out, or you signed in somewhere else.",
                    systemImage: "lock.trianglebadge.exclamationmark"
                )
                .foregroundStyle(TMColor.warning)
                .accessibilityIdentifier("admin.unlock.relocked")
            }
        }
        Section {
            AccountUsernameField(email: workspace.session.account.email, identifier: "admin.unlock.account")
            SecureField("Password", text: $password)
                .textContentType(.password)
                .focused($field, equals: .password)
                .submitLabel(.next)
                .onSubmit(showCodeStep)
                .accessibilityIdentifier("admin.unlock.password")
        } footer: {
            Text("Enter your password. Next you enter a code.")
        }
    }

    @ViewBuilder
    private func codeStep(_ unlock: AdminUnlockModel) -> some View {
        Section {
            // As on the second step of the sign-in: the account as the username, so AutoFill leaves the code field
            // to the verification code Passwords keeps for this account.
            AccountUsernameField(email: workspace.session.account.email, identifier: "admin.unlock.account")
            TextField("Code", text: $code)
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($field, equals: .code)
                .submitLabel(.go)
                .onSubmit { Task { await submit() } }
                .accessibilityIdentifier("admin.unlock.code")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("Enter the 6-digit code of your authenticator app, or a recovery code. The administration stays unlocked for 12 hours.")
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    if let wait = unlock.retryRemaining(at: timeline.date) {
                        Label("Try again in \(Int(wait.rounded(.up))) seconds.", systemImage: "hourglass")
                            .accessibilityIdentifier("admin.unlock.countdown")
                    }
                }
            }
        }
        Section {
            Button("Enter Password Again") {
                code = ""
                password = ""
                unlock.clearProblem()
                step = .password
            }
            .accessibilityIdentifier("admin.unlock.back")
        }
    }

    private func showCodeStep() {
        guard !password.isEmpty else { return }
        workspace.unlock.clearProblem()
        step = .code
    }

    private func submit() async {
        guard !code.isEmpty else { return }
        guard await workspace.performUnlock(password: password, code: code) else {
            code = ""
            field = .code
            return
        }
        password = ""
        code = ""
        step = .password
    }
}
