import AppKit
import SwiftUI
import TMFeatures
import TMModel

/// Settings › Notifications (plans/01 M7.3): which accounts and mailboxes notify about new mail, whether the
/// notification shows sender and subject, and the Dock badge. These settings stay on this Mac.
struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(NotificationPreferences.previewKey) private var showsPreview = true
    @AppStorage(NotificationPreferences.badgeKey) private var showsBadge = true
    @State private var isAuthorized: Bool?

    var body: some View {
        Form {
            if isAuthorized == false {
                Section {
                    LabeledContent("Notifications are off for Tarle Mail in System Settings.") {
                        Button("Open System Settings") { Self.openSystemSettings() }
                            .accessibilityIdentifier("settings.notifications.system")
                    }
                }
            }
            Section {
                ForEach(app.environment.sessions) { session in
                    AccountNotificationRows(session: session)
                        .id(session.id)
                }
            } header: {
                Text("New mail")
            } footer: {
                Text("A notification offers Archive, Mark as Read and Reply. A click opens the conversation.")
            }
            Section {
                Toggle("Show sender and subject", isOn: $showsPreview)
                    .accessibilityIdentifier("settings.notifications.preview")
                Toggle("Show unread count on the Dock icon", isOn: $showsBadge)
                    .accessibilityIdentifier("settings.notifications.badge")
            } header: {
                Text("Content")
            } footer: {
                Text("Without the preview a notification only says that a message arrived.")
            }
        }
        .formStyle(.grouped)
        .task { isAuthorized = await app.background?.center.isAuthorized() }
        .onChange(of: showsBadge) { Task { await app.background?.notifier.updateBadge() } }
        .accessibilityIdentifier("settings.notifications")
    }

    private static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// The switch of one account and, when it has several mailboxes with an inbox, one for each.
private struct AccountNotificationRows: View {
    let session: AccountSession
    @AppStorage private var accountOn: Bool
    @State private var mailboxes: [NotifiableMailbox] = []

    init(session: AccountSession) {
        self.session = session
        _accountOn = AppStorage(wrappedValue: true, NotificationPreferences.accountPrefix + session.id.rawValue)
    }

    var body: some View {
        Group {
            Toggle(isOn: $accountOn) {
                Text(verbatim: session.account.email)
            }
            .accessibilityIdentifier("settings.notifications.account")
            if mailboxes.count > 1 {
                ForEach(mailboxes) { mailbox in
                    MailboxToggle(account: session.id, mailbox: mailbox)
                        .disabled(!accountOn)
                }
            }
        }
        .task { mailboxes = NotifiableMailbox.list(in: (try? await session.services.store.mailboxes()) ?? []) }
    }
}

private struct MailboxToggle: View {
    let mailbox: NotifiableMailbox
    @AppStorage private var isOn: Bool

    init(account: AccountID, mailbox: NotifiableMailbox) {
        self.mailbox = mailbox
        _isOn = AppStorage(
            wrappedValue: true, NotificationPreferences.mailboxPrefix + account.rawValue + "." + mailbox.id)
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(verbatim: mailbox.name)
        }
        .padding(.leading, 18)
        .accessibilityIdentifier("settings.notifications.mailbox")
    }
}
