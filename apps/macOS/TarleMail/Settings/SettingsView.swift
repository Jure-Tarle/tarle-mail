import SwiftUI
import TMFeatures

/// The tabs of the settings window (plans/01 section 2 and M6.7). What the key of the active account cannot reach is
/// not offered: an app password (`legacy`) keeps Accounts, General, Reading and Keyboard, whose settings stay on this Mac.
enum SettingsTab: String, CaseIterable, Identifiable {
    case accounts, general, notifications, reading, compose, signatures, autoReply, rules, assistant, forwarding, spamAndTrash, devices, security, keyboard, storage

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .accounts: "Accounts"
        case .general: "General"
        case .notifications: "Notifications"
        case .reading: "Reading"
        case .compose: "Compose"
        case .signatures: "Signatures"
        case .autoReply: "Auto-Reply"
        case .rules: "Rules"
        case .assistant: "Assistant"
        case .forwarding: "Forwarding"
        case .spamAndTrash: "Spam & Trash"
        case .devices: "Devices"
        case .security: "Security"
        case .keyboard: "Keyboard"
        case .storage: "Storage"
        }
    }

    var symbol: String {
        switch self {
        case .accounts: "person.crop.circle"
        case .general: "gearshape"
        case .notifications: "bell"
        case .reading: "envelope.open"
        case .compose: "square.and.pencil"
        case .signatures: "signature"
        case .autoReply: "arrowshape.turn.up.left.circle"
        case .rules: "arrow.triangle.branch"
        case .assistant: "sparkles"
        case .forwarding: "arrowshape.turn.up.right"
        case .spamAndTrash: "xmark.bin"
        case .devices: "laptopcomputer.and.iphone"
        case .security: "lock.shield"
        case .keyboard: "keyboard"
        case .storage: "internaldrive"
        }
    }

    /// The tabs the account can use; without an account only the ones that stay on this Mac.
    static func visible(for features: AccountFeatures?) -> [SettingsTab] {
        let features = features ?? .mailOnly
        return allCases.filter { tab in
            switch tab {
            case .accounts, .general, .notifications, .reading, .keyboard, .storage: true
            case .compose: features.settings || features.extras
            case .signatures, .autoReply, .rules, .forwarding, .spamAndTrash, .devices: features.settings
            case .security: !features.isMailOnly
            case .assistant: features.agent
            }
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var selection = SettingsTab.accounts

    var body: some View {
        let session = app.environment.activeSession
        let tabs = SettingsTab.visible(for: session?.features)
        TabView(selection: Binding(get: { tabs.contains(selection) ? selection : .accounts }, set: { selection = $0 })) {
            ForEach(tabs) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab) {
                    pane(tab, session: session)
                        .safeAreaInset(edge: .top, spacing: 0) { caption(tab, session: session) }
                }
            }
        }
        .scenePadding()
        .frame(width: 720, height: 500)
        .accessibilityIdentifier("settings")
    }

    /// With several accounts, the panes that belong to one say which.
    @ViewBuilder
    private func caption(_ tab: SettingsTab, session: AccountSession?) -> some View {
        if let session, app.environment.sessions.count > 1, ![.accounts, .keyboard, .notifications, .storage].contains(tab) {
            Text("Settings for \(session.account.email)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 6)
                .accessibilityIdentifier("settings.account")
        }
    }

    @ViewBuilder
    private func pane(_ tab: SettingsTab, session: AccountSession?) -> some View {
        switch tab {
        case .accounts: AccountsSettingsView()
        case .keyboard: KeyboardSettingsView()
        case .notifications: NotificationSettingsView()
        case .storage: StorageSettingsView()
        case .general: GeneralSettingsView(session: session)
        case .reading: ReadingSettingsView(session: session)
        default:
            if let session {
                serverPane(tab, session: session)
                    .id(session.id)
            }
        }
    }

    @ViewBuilder
    private func serverPane(_ tab: SettingsTab, session: AccountSession) -> some View {
        switch tab {
        case .compose: ComposeSettingsView(session: session)
        case .signatures: SignatureSettingsPane(session: session)
        case .autoReply: AutoReplySettingsPane(session: session)
        case .rules: RoutingRulesPane(session: session)
        case .assistant: AssistantSettingsPane(session: session)
        case .forwarding: ForwardingSettingsPane(session: session)
        case .spamAndTrash: SpamAndTrashSettingsPane(session: session)
        case .devices: DevicesSettingsPane(session: session)
        case .security: SecuritySettingsPane(session: session)
        case .accounts, .general, .notifications, .reading, .keyboard, .storage: EmptyView()
        }
    }
}
