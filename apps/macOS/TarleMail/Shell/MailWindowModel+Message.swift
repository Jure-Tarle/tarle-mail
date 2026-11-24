import Foundation
import TMFeatures
import TMModel

/// The View menu's list settings that every window shares and that stay after a restart.
enum ListPreference {
    static let showsConversationsKey = "list.showConversations"
    /// The choices of View > Preview Lines; Settings › General offers the same.
    static let previewLineChoices = [0, 1, 2, 3]
}

/// What the "Open in New Window" window is for: the value of `WindowGroup(for:)`, so the system restores the window
/// after a restart (plans/01 M1). The same message always opens the same window.
struct MessageWindowRequest: Codable, Hashable {
    var accountID: String
    var emailID: String
}

/// The raw source of a message on its way to the View Original sheet.
struct OriginalMessage: Identifiable, Equatable {
    enum State: Equatable {
        case loading
        case loaded(OriginalSource)
        case failed(LoadFailure)
    }

    /// The id of the message.
    var id: String
    var state: State
}

/// The message a command addresses, and what View Original, Save Attachments and Open in New Window do with it.
extension MailWindowModel {
    /// The message Reply, View Original and the like address: the one last touched in the conversation, else the open one.
    var activeEmailID: String? {
        guard let openID = openEmailID else { return nil }
        guard let conversation, conversation.openedID == openID else { return openID }
        return conversation.activeMessageID ?? openID
    }

    /// The reader that holds the active message.
    private var activeReader: ReaderModel? {
        guard let id = activeEmailID else { return nil }
        guard let conversation, conversation.openedID == openEmailID else { return reader }
        return conversation.reader(for: id)
    }

    /// The files of the active message, without the inline images of its body.
    var activeAttachments: [Attachment] {
        guard let reader = activeReader, reader.emailId == activeEmailID else { return [] }
        return reader.detail?.attachments.filter { !$0.isInline } ?? []
    }

    var messageWindowRequest: MessageWindowRequest? {
        guard let session, let id = activeEmailID else { return nil }
        return MessageWindowRequest(accountID: session.id.rawValue, emailID: id)
    }

    // MARK: View Original

    /// Opens the sheet with the source of the active message and loads it.
    func showOriginal() {
        guard let id = activeEmailID, let reader else { return }
        originalTask?.cancel()
        original = OriginalMessage(id: id, state: .loading)
        originalTask = Task { [weak self] in
            let state: OriginalMessage.State
            do {
                state = .loaded(try await reader.loadOriginalSource(emailId: id))
            } catch is CancellationError {
                return
            } catch {
                state = .failed(LoadFailure(error))
            }
            guard !Task.isCancelled, self?.original?.id == id else { return }
            self?.original?.state = state
        }
    }

    /// Writes the whole source of the message in the sheet to `destination`; says so when that fails.
    func saveOriginal(to destination: URL) async {
        guard let id = original?.id, let reader else { return }
        do {
            try await reader.saveOriginalSource(emailId: id, to: destination)
        } catch {
            show(.failure(String(localized: "The message could not be saved.")))
        }
    }

    func closeOriginal() {
        originalTask?.cancel()
        original = nil
    }

    // MARK: Save Attachments

    /// Saves every file of the active message into `directory`. A name that is taken keeps the file already there and
    /// gets a number. Says what happened in the window's notice.
    @discardableResult
    func saveAttachments(to directory: URL) async -> SavedAttachments {
        guard let session else { return SavedAttachments(saved: [], failed: []) }
        let result = await AttachmentLoader(session: session).saveAll(activeAttachments, to: directory)
        if result.failed.isEmpty {
            show(WindowNotice(message: String(localized: "Attachments saved to “\(directory.lastPathComponent)”.")))
        } else {
            show(.failure(String(localized: "Some attachments could not be saved.")))
        }
        return result
    }

    // MARK: Preloading

    /// The row below `id` in the list: the message that is likely to be opened next.
    func nextRowID(after id: String) -> String? {
        guard let rows = list?.rows, !isSearching, let index = rows.firstIndex(where: { $0.id == id }),
            rows.indices.contains(index + 1)
        else { return nil }
        return rows[index + 1].id
    }

    /// Fetches the body of the row below `id` into the cache while the user reads (plans/01 M3.3).
    func prefetchNext(after id: String) async {
        guard let next = nextRowID(after: id) else { return }
        await reader?.prefetchBody(emailId: next)
    }
}
