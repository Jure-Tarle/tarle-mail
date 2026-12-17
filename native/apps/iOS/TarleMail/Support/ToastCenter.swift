import Observation
import SwiftUI
import TMDesign

/// One message with an optional action at the bottom of the screen ("Archived. Undo", "Message sent. Undo").
struct Toast: Identifiable, Equatable {
    var id = UUID()
    var message: String
    var actionTitle: LocalizedStringKey?
    var action: (@MainActor () -> Void)?
    /// How long it stays; the send toast stays as long as the undo delay.
    var duration: Duration = .seconds(6)

    static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
}

/// The toast on screen, shared by every scene. A new toast replaces the old one.
@MainActor
@Observable
final class ToastCenter {
    private(set) var current: Toast?

    func show(_ toast: Toast) {
        current = toast
    }

    func dismiss(_ id: Toast.ID? = nil) {
        guard id == nil || current?.id == id else { return }
        current = nil
    }

    /// Runs the action of the toast that is on screen (Undo by shaking the device).
    func performAction() {
        guard let toast = current, let action = toast.action else { return }
        current = nil
        action()
    }
}

/// Laid out inside the safe area of its tab, so the system adds the height of the tab bar or the bottom bar.
struct ToastOverlay: View {
    let center: ToastCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            if let toast = center.current {
                ToastView(toast: toast) {
                    center.dismiss(toast.id)
                } perform: {
                    center.dismiss(toast.id)
                    toast.action?()
                }
                .id(toast.id)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        // The overlay centres its content; filling the space puts the toast at the bottom, above the tab bar.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: center.current?.id)
    }
}

private struct ToastView: View {
    let toast: Toast
    let dismiss: () -> Void
    let perform: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: toast.message)
                .font(TMTypography.banner)
                .lineLimit(2)
                .accessibilityIdentifier("toast-message")
            Spacer(minLength: 8)
            if let title = toast.actionTitle {
                Button(title, action: perform)
                    .font(TMTypography.banner.weight(.semibold))
                    .accessibilityIdentifier("toast-action")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toast")
        .task {
            try? await Task.sleep(for: toast.duration)
            dismiss()
        }
    }
}

// MARK: Shake

/// Calls `action` when the device is shaken (undo, plans/02 I4.1). Only while `isActive`.
private struct ShakeModifier: ViewModifier {
    let isActive: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content.background {
            if isActive { ShakeCatcher(action: action).frame(width: 0, height: 0).accessibilityHidden(true) }
        }
    }
}

private struct ShakeCatcher: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.action = action
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.action = action
    }

    final class Controller: UIViewController {
        var action: () -> Void = {}

        override var canBecomeFirstResponder: Bool { true }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            becomeFirstResponder()
        }

        override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
            if motion == .motionShake { action() }
        }
    }
}

extension View {
    func onShake(isActive: Bool = true, perform action: @escaping () -> Void) -> some View {
        modifier(ShakeModifier(isActive: isActive, action: action))
    }
}
