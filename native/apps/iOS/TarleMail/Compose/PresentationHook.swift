import ObjectiveC
import SwiftUI
import UIKit

/// Tells the composer that the user tried to swipe the sheet away while it is held in place
/// (`interactiveDismissDisabled`): the composer then asks whether to save or delete the draft (plans/02 I5.1).
/// SwiftUI has no callback for this; the presentation controller's delegate has.
private struct DismissAttemptHook: UIViewControllerRepresentable {
    let isActive: Bool
    let onAttempt: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onAttempt = onAttempt
        controller.isActive = isActive
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onAttempt = onAttempt
        controller.isActive = isActive
        controller.attach()
    }

    final class Controller: UIViewController {
        var onAttempt: () -> Void = {}
        var isActive = false
        private var proxy: Proxy?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attach()
        }

        /// Puts the proxy in front of SwiftUI's own delegate, which still gets every call it knows.
        func attach() {
            // The hook is a child deep in the sheet's hosting controller; the presentation belongs to the root of that tree.
            var root: UIViewController = self
            while let parent = root.parent { root = parent }
            guard let presentation = root.presentationController else { return }
            // The sheet is held in place as well as reported, whatever SwiftUI does with `interactiveDismissDisabled`.
            presentation.presentedViewController.isModalInPresentation = isActive
            if let proxy, presentation.delegate === proxy {
                proxy.onAttempt = onAttempt
                return
            }
            let proxy = Proxy(original: presentation.delegate, onAttempt: onAttempt)
            self.proxy = proxy
            presentation.delegate = proxy
        }
    }

    final class Proxy: NSObject, UIAdaptivePresentationControllerDelegate {
        nonisolated(unsafe) weak var original: UIAdaptivePresentationControllerDelegate?
        var onAttempt: () -> Void

        init(original: UIAdaptivePresentationControllerDelegate?, onAttempt: @escaping () -> Void) {
            self.original = original
            self.onAttempt = onAttempt
        }

        nonisolated override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (original as AnyObject?)?.responds(to: selector) == true
        }

        nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
            original
        }

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            onAttempt()
            original?.presentationControllerDidAttemptToDismiss?(presentationController)
        }
    }
}

extension View {
    /// Calls `action` when the user tries to swipe the sheet away while it cannot be dismissed.
    func onDismissAttempt(isActive: Bool, _ action: @escaping () -> Void) -> some View {
        background { DismissAttemptHook(isActive: isActive, onAttempt: action).frame(width: 0, height: 0).accessibilityHidden(true) }
    }
}
