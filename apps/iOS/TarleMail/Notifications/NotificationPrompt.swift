import Observation
import SwiftUI
import TMDesign

/// A tap on a notification: the link waits here until a window picks it up (the app may still be starting).
@MainActor
@Observable
final class NotificationRouteInbox {
    var link: URL?
}

/// The explanation before the system's notification dialog (plans/02 I7.3). It appears once, after the user opened an
/// inbox for the first time: asking at the first launch would be asking before the app has shown what it is for.
@MainActor
@Observable
final class NotificationPrompt {
    var isPresented = false

    @ObservationIgnored private let preferences: NotificationPreferences
    @ObservationIgnored private let registrar: PushRegistrar
    /// The UI tests turn it off, so the sheet does not cover the screens they test.
    @ObservationIgnored private let isActive: Bool

    init(preferences: NotificationPreferences, registrar: PushRegistrar, isActive: Bool = true) {
        self.preferences = preferences
        self.registrar = registrar
        self.isActive = isActive
    }

    /// Call when the user opens an inbox. Shows the explanation if it was never shown and the system has not been asked.
    func inboxOpened() async {
        guard isActive, !preferences.hasPrompted else { return }
        await preferences.refreshAuthorization()
        guard preferences.authorization == .notDetermined else {
            preferences.hasPrompted = true
            return
        }
        isPresented = true
    }

    func accept() async {
        preferences.hasPrompted = true
        isPresented = false
        await preferences.enable()
        await registrar.syncAtLaunch()
    }

    func decline() {
        preferences.hasPrompted = true
        isPresented = false
    }
}

struct NotificationPromptView: View {
    let prompt: NotificationPrompt

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "bell.badge")
                .font(.system(size: 56))
                .foregroundStyle(TMColor.accent)
                .accessibilityHidden(true)
            Text("Stay Up to Date")
                .font(TMTypography.screenTitle)
            Text(
                "Tarle Mail can tell you when new mail arrives and show the number of unread messages on its icon. You choose next whether to allow it, and you can change this in Settings at any time."
            )
            .multilineTextAlignment(.center)
            .foregroundStyle(TMColor.secondaryLabel)
            Text("Previews of the sender and the subject are encrypted for this device.")
                .font(TMTypography.secondary)
                .multilineTextAlignment(.center)
                .foregroundStyle(TMColor.secondaryLabel)
            Button {
                Task { await prompt.accept() }
            } label: {
                Text("Turn On Notifications").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("notification-prompt-accept")
            Button("Not Now") { prompt.decline() }
                .accessibilityIdentifier("notification-prompt-decline")
        }
        .padding(24)
        .presentationDetents([.medium])
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notification-prompt")
    }
}
