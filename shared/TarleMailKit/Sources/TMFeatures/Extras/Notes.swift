import Foundation
import Observation
import TMMailContent
import TMServerAPI

/// The notes of one conversation (`/api/v1/messages/{id}/notes`). Any message of the conversation addresses them.
@MainActor
@Observable
public final class NotesModel {
    public enum State: Equatable, Sendable {
        case loading
        case loaded
        case failed(LoadFailure)
    }

    public let session: AccountSession
    public let messageID: String
    public private(set) var state: State = .loading
    public private(set) var notes: [ConversationNote] = []
    public private(set) var actionFailure: LoadFailure?

    public init(session: AccountSession, messageID: String) {
        self.session = session
        self.messageID = messageID
    }

    public func load() async {
        do {
            notes = try await session.services.api.mailExtras.notes(messageID: messageID)
            state = .loaded
        } catch {
            if notes.isEmpty { state = .failed(LoadFailure(error)) }
        }
    }

    public func add(text: String) async -> Bool {
        await run { api in
            let note = try await api.addNote(messageID: self.messageID, html: Self.html(fromPlain: text))
            self.notes.append(note)
        }
    }

    public func update(_ note: ConversationNote, text: String) async -> Bool {
        await run { api in
            let changed = try await api.updateNote(messageID: self.messageID, noteID: note.id, html: Self.html(fromPlain: text))
            if let index = self.notes.firstIndex(where: { $0.id == note.id }) { self.notes[index] = changed }
        }
    }

    public func delete(_ note: ConversationNote) async {
        _ = await run { api in
            try await api.deleteNote(messageID: self.messageID, noteID: note.id)
            self.notes.removeAll { $0.id == note.id }
        }
    }

    public func dismissActionFailure() {
        actionFailure = nil
    }

    private func run(_ work: (MailExtrasAPI) async throws -> Void) async -> Bool {
        actionFailure = nil
        do {
            try await work(session.services.api.mailExtras)
            return true
        } catch {
            actionFailure = LoadFailure(error)
            return false
        }
    }

    /// A note is typed as plain text; the server stores HTML (1 to 40 000 characters).
    public static func html(fromPlain text: String) -> String {
        let escaped = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
        return "<p>" + escaped.replacing("\n", with: "<br>") + "</p>"
    }

    /// The server's HTML goes through the same sanitizer as mail before it is shown or edited.
    public static func displayHTML(of note: ConversationNote) -> String {
        HTMLSanitizer.sanitize(note.html).html
    }

    public static let maxLength = 40_000
}
