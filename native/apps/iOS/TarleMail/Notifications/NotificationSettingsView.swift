import SwiftUI
import TMDesign
import TMFeatures

/// Settings, Notifications (plans/02 I7.3): new-mail notifications on or off, previews, the icon badge, and what the
/// system and the server currently allow.
struct NotificationSettingsView: View {
    let session: AccountSession
    @Environment(NotificationPreferences.self) private var preferences
    @Environment(PushRegistrar.self) private var registrar
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Toggle(
                    "New Mail",
                    isOn: Binding(
                        get: { preferences.isEnabled },
                        set: { value in
                            Task {
                                if value {
                                    await preferences.enable()
                                    await registrar.syncAtLaunch()
                                } else {
                                    preferences.disable()
                                    await registrar.unregisterAll()
                                }
                            }
                        })
                )
                .accessibilityIdentifier("notif-enabled")
                if preferences.authorization == .denied {
                    Button("Open System Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .accessibilityIdentifier("notif-open-settings")
                }
            } footer: {
                Text(authorizationFooter)
                    .accessibilityIdentifier("notif-footer")
            }
            Section {
                Toggle("Show Previews", isOn: $preferences.showsPreviews)
                    .accessibilityIdentifier("notif-previews")
                Toggle("Badge on the App Icon", isOn: $preferences.showsBadge)
                    .accessibilityIdentifier("notif-badge")
            } footer: {
                Text("Without previews a notification says only “New message”. The badge counts unread mail in all inboxes.")
            }
            Section {
                LabeledContent("Push") {
                    Text(pushStatus)
                        .accessibilityIdentifier("notif-push-status")
                }
            } footer: {
                Text(
                    registrar.isAvailable
                        ? "Previews are encrypted on the server and decrypted on this device."
                        : "Until the server supports push, new mail is announced when the app syncs: in the foreground, on a background refresh the system grants, or when it opens.")
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task { await preferences.refreshAuthorization() }
    }

    private var authorizationFooter: LocalizedStringKey {
        switch preferences.authorization {
        case .denied: "Notifications are turned off for Tarle Mail in the system settings."
        case .notDetermined: "The system asks for permission when you turn this on."
        case .authorized: "Archive, Mark as Read and Reply are available from the notification."
        }
    }

    private var pushStatus: LocalizedStringKey {
        guard registrar.isAvailable else { return "Not Available" }
        switch registrar.deliverable[session.id] {
        case true?: return "On"
        case false?: return "Off on the Server"
        case nil: return "Waiting"
        }
    }
}
