import SwiftUI
import TMDesign
import TMFeatures

extension LoadFailure {
    /// One sentence for banners and alerts.
    var userMessage: String {
        switch self {
        case .offline: String(localized: "You are offline.")
        case .unauthorized: String(localized: "Your sign-in is no longer valid. Sign in again.")
        case .forbidden: String(localized: "Your account is not allowed to do this.")
        case .notFound: String(localized: "This message no longer exists.")
        case .failed(let message): message
        }
    }
}

/// A failed load as a full-screen state: offline, 401, 403 and the rest each read differently (plans/03 section 5).
struct LoadFailureView: View {
    let failure: LoadFailure
    var retry: (@MainActor () -> Void)?

    var body: some View {
        switch failure {
        case .offline:
            EmptyStateView(
                title: "You are offline", systemImage: "wifi.slash",
                message: "Nothing is saved on this device for this view yet.",
                action: retry.map { StateAction("Try Again", handler: $0) })
        case .unauthorized:
            EmptyStateView(
                title: "Sign in again", systemImage: "key",
                message: "Your sign-in is no longer valid. Open Settings from the account button and sign in again.")
        case .forbidden:
            PermissionDeniedView(reason: "Your account has no access to this.")
        case .notFound, .failed:
            ErrorStateView(message: failure.userMessage, retry: retry)
        }
    }
}
