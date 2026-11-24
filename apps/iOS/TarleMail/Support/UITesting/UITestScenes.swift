import SwiftUI
import UIKit

/// The scene sessions of the app are kept by the system after the process ends, and the next launch gets them back: on
/// the iPad the composer windows of the previous test come back in front of the main window. A UI test must start from
/// one window (`-uiDiscardScenes`), so the main window destroys every other session once it is active.
#if DEBUG
@MainActor
enum UITestScenes {
    private static var didDiscard = false

    /// Once per process: a composer the test opens later is not a restored one.
    static func discardOtherSessions(keeping session: UISceneSession) {
        guard !didDiscard else { return }
        didDiscard = true
        let application = UIApplication.shared
        for other in application.openSessions where other.persistentIdentifier != session.persistentIdentifier {
            application.requestSceneSessionDestruction(other, options: nil, errorHandler: nil)
        }
    }
}

/// The main window destroys the restored sessions once it is active.
private struct DiscardRestoredScenes: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @State private var session: UISceneSession?

    func body(content: Content) -> some View {
        content
            .background { SceneSessionReader { session = $0 } }
            .onChange(of: scenePhase == .active && session != nil, initial: true) { _, isActive in
                if isActive, let session { UITestScenes.discardOtherSessions(keeping: session) }
            }
    }
}

extension View {
    @ViewBuilder
    func discardingRestoredScenes(_ isOn: Bool) -> some View {
        if isOn { modifier(DiscardRestoredScenes()) } else { self }
    }
}
#else
extension View {
    func discardingRestoredScenes(_ isOn: Bool) -> some View { self }
}
#endif
