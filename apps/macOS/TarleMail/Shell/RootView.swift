import SwiftUI
import TMDesign

/// The content of every main window: the onboarding while no account exists, the mail window afterwards.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var app = app
        Group {
            if !app.didRestore {
                LoadingStateView()
            } else if app.environment.sessions.isEmpty {
                OnboardingView(model: app.accounts, onDone: { app.accounts.beginAddAccount() })
            } else {
                MailWindow(environment: app.environment, drive: app.drive, admin: app.admin)
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .onAppear {
            app.mainWindowCount += 1
            app.openMainWindow = { openWindow(id: MainWindowID.main) }
        }
        .onDisappear { app.mainWindowCount -= 1 }
        .sheet(isPresented: $app.isAddingAccount) {
            OnboardingView(
                model: app.accounts,
                onDone: {
                    app.isAddingAccount = false
                    app.accounts.beginAddAccount()
                },
                onCancel: {
                    app.isAddingAccount = false
                    app.accounts.cancelOnboarding()
                })
        }
    }
}
