import SwiftUI

/// A button shown in a state view, for example "Retry".
public struct StateAction {
    public let title: LocalizedStringKey
    public let handler: @MainActor () -> Void

    public init(_ title: LocalizedStringKey, handler: @escaping @MainActor () -> Void) {
        self.title = title
        self.handler = handler
    }
}

/// Loading state. Shows a spinner, or a static symbol when Reduce Motion is on.
public struct LoadingStateView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let message: LocalizedStringKey

    public init(_ message: LocalizedStringKey = "Loading…") {
        self.message = message
    }

    public var body: some View {
        VStack(spacing: 12) {
            if reduceMotion {
                Image(systemName: "hourglass")
                    .font(.largeTitle)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .accessibilityHidden(true)
            } else {
                ProgressView()
                    .controlSize(.large)
                    .accessibilityHidden(true)
            }
            Text(message)
                .font(TMTypography.body)
                .foregroundStyle(TMColor.secondaryLabel)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Nothing to show yet, with an optional next step.
public struct EmptyStateView: View {
    private let title: LocalizedStringKey
    private let systemImage: String
    private let message: LocalizedStringKey?
    private let action: StateAction?

    public init(
        title: LocalizedStringKey,
        systemImage: String,
        message: LocalizedStringKey? = nil,
        action: StateAction? = nil
    ) {
        self.title = title
        self.systemImage = systemImage
        self.message = message
        self.action = action
    }

    public var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            if let message { Text(message) }
        } actions: {
            if let action {
                Button(action.title, action: action.handler)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// A failed load. `message` is the already-localised, user-facing error text.
public struct ErrorStateView: View {
    private let message: String
    private let retry: StateAction?

    public init(message: String, retry: (@MainActor () -> Void)? = nil) {
        self.message = message
        self.retry = retry.map { StateAction("Try Again", handler: $0) }
    }

    public var body: some View {
        ContentUnavailableView {
            Label("Something went wrong", systemImage: "exclamationmark.triangle")
        } description: {
            Text(verbatim: message)
        } actions: {
            if let retry {
                Button(retry.title, action: retry.handler)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// Banner above content that is served from the local cache because there is no connection.
public struct OfflineBanner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let detail: LocalizedStringKey?

    public init(detail: LocalizedStringKey? = nil) {
        self.detail = detail
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("You are offline")
                    .fontWeight(.semibold)
                if let detail {
                    Text(detail)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
            Spacer(minLength: 0)
        }
        .font(TMTypography.banner)
        .foregroundStyle(TMColor.primaryLabel)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TMColor.secondaryBackground)
        .overlay(alignment: .bottom) { TMColor.separator.frame(height: 1) }
        .accessibilityElement(children: .combine)
        .transition(reduceMotion ? .identity : .move(edge: .top).combined(with: .opacity))
    }
}

/// The user lacks the right for this area (server answered 403, or the mailbox right is missing).
public struct PermissionDeniedView: View {
    private let reason: LocalizedStringKey

    public init(reason: LocalizedStringKey) {
        self.reason = reason
    }

    public var body: some View {
        ContentUnavailableView {
            Label("No access", systemImage: "lock")
        } description: {
            Text(reason)
        }
    }
}

#Preview("Loading") {
    LoadingStateView()
}

#Preview("Empty") {
    EmptyStateView(
        title: "No messages",
        systemImage: "tray",
        message: "New mail shows up here.",
        action: StateAction("Refresh") {}
    )
}

#Preview("Error") {
    ErrorStateView(message: "The server did not answer.") {}
}

#Preview("Offline banner") {
    VStack(spacing: 0) {
        OfflineBanner(detail: "Showing messages saved on this device.")
        Spacer()
    }
}

#Preview("Permission denied") {
    PermissionDeniedView(reason: "Your account has no access to this mailbox.")
}
