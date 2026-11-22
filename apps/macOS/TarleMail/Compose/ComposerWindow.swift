import SwiftUI
import TMDesign
import TMFeatures

/// The content of a composer window: waits for the accounts to be restored, builds the model for the request (or
/// restores its draft after a restart) and shows the composer.
struct ComposerWindow: View {
    @Environment(AppModel.self) private var app
    let request: ComposeRequest
    @State private var phase = Phase.loading

    private enum Phase {
        case loading
        case ready(ComposerModel)
        case failed(String)
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                LoadingStateView("Preparing message…")
            case .ready(let model):
                ComposerView(model: model, request: request, snapshots: app.snapshots)
            case .failed(let message):
                ErrorStateView(message: message)
            }
        }
        .frame(minWidth: 560, minHeight: 440)
        .task {
            await app.restore()
            guard case .loading = phase else { return }
            guard let session = app.environment.sessions.first(where: { $0.id.rawValue == request.accountID }) else {
                phase = .failed(String(localized: "The account of this message is not signed in."))
                return
            }
            do {
                phase = .ready(try await ComposerFactory.model(for: request, session: session, snapshots: app.snapshots))
            } catch {
                phase = .failed(LoadFailure(error).message)
            }
        }
    }
}
