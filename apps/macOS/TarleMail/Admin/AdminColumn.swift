import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

// MARK: Sidebar

/// The "Administration" section of the sidebar (plans/01 M9 "Sichtbarkeit"). While locked it is one row that opens the
/// unlock sheet; unlocked it lists the areas of the token, with the time left in the header.
struct AdminSidebarSection: View {
    let workspace: AdminWorkspace
    /// The area on show, so the locked row stays selected while the administration is locked.
    var current: AdminArea = .users

    var body: some View {
        if workspace.isOffered {
            Section {
                switch workspace.gate {
                case .open:
                    ForEach(workspace.areas, id: \.self) { area in
                        Label(area.title, systemImage: area.symbol)
                            .tag(SidebarItem.admin(area))
                            .accessibilityIdentifier("sidebar.admin.\(area.rawValue)")
                    }
                default:
                    Label("Administration", systemImage: "lock")
                        .tag(SidebarItem.admin(current))
                        .accessibilityIdentifier("sidebar.admin")
                }
            } header: {
                AdminSectionHeader(workspace: workspace)
            }
        }
    }
}

/// "Administration" with the time the unlock has left, and the lock button.
private struct AdminSectionHeader: View {
    let workspace: AdminWorkspace

    var body: some View {
        HStack(spacing: 6) {
            Text("Administration")
            Spacer(minLength: 0)
            if workspace.gate == .open {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    if let left = workspace.unlock.remaining(at: timeline.date) {
                        Text(AdminCountdown.text(left))
                            .monospacedDigit()
                            .font(.caption)
                            .foregroundStyle(left < 600 ? TMColor.warning : TMColor.secondaryLabel)
                            .help("Time until the administration locks itself")
                            .accessibilityLabel(Text("Locks in \(AdminCountdown.spoken(left))"))
                            .accessibilityIdentifier("admin.expiry")
                    }
                }
                Button("Lock Administration", systemImage: "lock.open") { Task { await workspace.lock() } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Lock Administration")
                    .accessibilityIdentifier("admin.lock")
            }
        }
    }
}

enum AdminCountdown {
    /// `H:MM:SS` for the section header.
    static func text(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
    }

    static func spoken(_ seconds: TimeInterval) -> String {
        Duration.seconds(Int(seconds)).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }
}

// MARK: Content and detail columns

/// The content column while an admin area is open: the gate states, the area, and the unlock sheet.
struct AdminColumn: View {
    let workspace: AdminWorkspace
    let area: AdminArea
    var focus: FocusState<MailColumn?>.Binding

    var body: some View {
        Group {
            switch workspace.gate {
            case .forbidden:
                PermissionDeniedView(reason: "Administration is only for administrators who signed in on this Mac with a device key.")
                    .accessibilityIdentifier("admin.forbidden")
            case .needsWeb(let reason):
                AdminNeedsWebView(workspace: workspace, reason: reason)
            case .locked:
                AdminLockedView(workspace: workspace)
            case .open:
                if workspace.areas.contains(area) {
                    areaContent
                } else {
                    PermissionDeniedView(reason: "Your administrator role does not include this area.")
                        .accessibilityIdentifier("admin.forbidden")
                }
            }
        }
        .task { workspace.open() }
        .onChange(of: workspace.unlock.state) { _, _ in workspace.stateChanged() }
        .sheet(isPresented: Binding(get: { workspace.isUnlockSheetShown }, set: { if !$0 { workspace.isUnlockRequested = false } })) {
            AdminUnlockSheet(workspace: workspace)
        }
        .accessibilityIdentifier("admin.column")
    }

    @ViewBuilder
    private var areaContent: some View {
        switch area {
        case .users: UsersColumn(workspace: workspace, focus: focus)
        case .mailboxes: MailboxesColumn(workspace: workspace, focus: focus)
        case .domains: DomainsColumn(workspace: workspace, focus: focus)
        case .routing: RoutingColumn(workspace: workspace, focus: focus)
        case .system: SystemColumn(workspace: workspace)
        }
    }
}

/// The detail column of an admin area (the inspector).
struct AdminDetail: View {
    let workspace: AdminWorkspace
    let area: AdminArea

    var body: some View {
        Group {
            if workspace.gate == .open, workspace.areas.contains(area) {
                switch area {
                case .users: UserInspector(workspace: workspace)
                case .mailboxes: MailboxInspector(workspace: workspace)
                case .domains: DomainInspector(workspace: workspace)
                case .routing: RuleInspector(workspace: workspace)
                case .system: SystemDetail(workspace: workspace)
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("admin.inspector")
    }
}

private struct AdminLockedView: View {
    let workspace: AdminWorkspace

    var body: some View {
        EmptyStateView(
            title: "Administration is locked", systemImage: "lock",
            message: "Unlock it with your password and a code from your authenticator app. It locks itself after 12 hours.",
            action: StateAction("Unlock…") { workspace.isUnlockRequested = true })
            .accessibilityIdentifier("admin.locked")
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
            Text(reason == .passkeyOnly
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

/// Password and authenticator code for the 12-hour admin token. A rate limit shows the seconds left.
struct AdminUnlockSheet: View {
    let workspace: AdminWorkspace
    @State private var password = ""
    @State private var code = ""
    @FocusState private var field: Field?

    private enum Field { case password, code }

    var body: some View {
        let unlock = workspace.unlock
        AdminSheet(title: "Unlock Administration") {
            if unlock.state == .relocked {
                Label("The administration was locked: the time ran out, or you signed in somewhere else.", systemImage: "lock.trianglebadge.exclamationmark")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("admin.unlock.relocked")
            }
            Text("Enter your password and a code from your authenticator app. The administration stays unlocked for 12 hours.")
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .focused($field, equals: .password)
                .onSubmit { field = .code }
                .accessibilityIdentifier("admin.unlock.password")
            TextField("Code", text: $code)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .focused($field, equals: .code)
                .onSubmit { Task { await submit() } }
                .help("The 6-digit code of your authenticator app, or a recovery code")
                .accessibilityIdentifier("admin.unlock.code")
            AdminProblemLabel(problem: unlock.problem, identifier: "admin.unlock.problem")
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let wait = unlock.retryRemaining(at: timeline.date)
                VStack(alignment: .leading, spacing: 8) {
                    if let wait {
                        Label("Try again in \(Int(wait.rounded(.up))) seconds.", systemImage: "hourglass")
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                            .accessibilityIdentifier("admin.unlock.countdown")
                    }
                    HStack {
                        if unlock.isUnlocking { ProgressView().controlSize(.small) }
                        Spacer()
                        Button("Cancel", role: .cancel) { workspace.isUnlockRequested = false }
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("admin.unlock.cancel")
                        Button("Unlock") { Task { await submit() } }
                            .keyboardShortcut(.defaultAction)
                            .disabled(password.isEmpty || code.isEmpty || unlock.isUnlocking || wait != nil)
                            .accessibilityIdentifier("admin.unlock.submit")
                    }
                }
            }
        }
        .onAppear { field = .password }
    }

    private func submit() async {
        guard await workspace.performUnlock(password: password, code: code) else {
            code = ""
            field = .code
            return
        }
        password = ""
        code = ""
    }
}
