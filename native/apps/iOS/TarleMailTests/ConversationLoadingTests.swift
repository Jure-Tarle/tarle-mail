import Testing
import TMFeatures
@testable import TarleMail

@MainActor
@Suite("Conversation loading", .serialized)
struct ConversationLoadingTests {
    /// SwiftUI cancels a view's task when the view goes away for a moment. That is no failure to show.
    @Test func aCancelledLoadStillShowsTheConversation() async throws {
        let (_, session, _) = try await signedInEnvironment()
        let model = ConversationModel(session: session, emailID: "e1")
        let load = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await model.load()
        }
        await load.value
        #expect(model.state == .loaded)
        #expect(model.messages.contains { $0.id == "e1" })
    }
}
