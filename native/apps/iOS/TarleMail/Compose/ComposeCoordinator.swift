import Observation
import SwiftUI
import TMFeatures
import TMMailContent
import TMModel
import UIKit

/// One composer that is open (or being sent): the model, built from a request when the composer first needs it.
@MainActor
@Observable
final class ComposeSession: Identifiable {
    let request: ComposeRequest
    let account: AccountSession
    private(set) var model: ComposerModel?
    private(set) var failure: LoadFailure?
    /// When to be reminded if nobody replies (`mail:extras`); armed on the sent message once it is out. Nil until the
    /// composer has shown and taken the default from the settings.
    var reminder: ReplyReminder?
    /// How often the composer was brought back into a window after Undo; each window gets a request of its own.
    private var reopenings = 0
    /// Files of a shared item that are added once the model is ready.
    private var sharedFiles: [URL] = []
    private let undoDelay: Duration
    private let vault: ComposeVault

    nonisolated var id: UUID { request.id }

    init(request: ComposeRequest, account: AccountSession, undoDelay: Duration, vault: ComposeVault) {
        self.request = request
        self.account = account
        self.undoDelay = undoDelay
        self.vault = vault
    }

    /// The request for a window that shows this composer again.
    func reopeningRequest() -> ComposeRequest {
        reopenings += 1
        var reopened = request
        reopened.reopened = reopenings
        return reopened
    }

    /// Builds the model for the request and prepares it (identities, fields, signature). Safe to call again.
    func load() async {
        guard model == nil else { return }
        do {
            let mode = try await mode()
            let model = ComposerModel(session: account, mode: mode, undoDelay: undoDelay)
            await model.prepare()
            self.model = model
            for file in sharedFiles { await attach(file, to: model) }
            sharedFiles = []
        } catch {
            failure = LoadFailure(error)
        }
    }

    private func mode() async throws -> ComposeMode {
        let backend = account.services.backend
        switch request.kind {
        case .new:
            return .new
        case .reply(let id):
            return .reply(try await backend.detail(emailId: id))
        case .replyAll(let id):
            return .replyAll(try await backend.detail(emailId: id))
        case .forward(let id):
            return .forward(try await backend.detail(emailId: id))
        case .mailto(let text):
            return .mailto(try Self.components(of: text))
        case .resume:
            guard let stored = vault.read(request.id) else { throw LoadFailure.notFound }
            return .resume(stored.draft)
        case .shared(let id):
            guard let directory = SharedHandoff.directory(createIfNeeded: false),
                let item = SharedHandoff.pending(in: directory).first(where: { $0.id == id })
            else { throw LoadFailure.notFound }
            sharedFiles = SharedHandoff.files(of: item, in: directory)
            var body = [item.text].compactMap { $0 } + item.urls
            body = body.filter { !$0.isEmpty }
            var components = URLComponents()
            components.scheme = "mailto"
            components.queryItems = [URLQueryItem(name: "subject", value: item.title), URLQueryItem(name: "body", value: body.joined(separator: "\n\n"))]
            return .mailto(try Self.components(of: components.url?.absoluteString ?? "mailto:"))
        }
    }

    private static func components(of text: String) throws -> MailtoComponents {
        guard let url = URL(string: text), case .compose(let components) = LinkPolicy(allowsCalls: false).decide(url: url) else {
            throw LoadFailure.failed(String(localized: "This link cannot be opened as a message."))
        }
        return components
    }

    /// Reads a shared or picked file into the composer. Shared files are removed with their folder afterwards.
    private func attach(_ url: URL, to model: ComposerModel) async {
        guard let data = try? Data(contentsOf: url) else { return }
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.preferredMIMEType ?? "application/octet-stream"
        await model.addAttachment(name: url.lastPathComponent, type: type, data: data)
    }
}

/// Opens composers, keeps the ones that were sent until the send is over, and carries the undo toast and the
/// background task of a send (plans/02 I5.1, I5.4). One per process: scenes and the iPad composer windows share it.
@MainActor
@Observable
final class ComposeCoordinator {
    /// The composer shown as a sheet (iPhone).
    var presented: ComposeSession?
    /// A composer for which a window has to open (iPad); the scene that sees it opens the window and clears it.
    var windowRequest: ComposeRequest?
    private(set) var sessions: [UUID: ComposeSession] = [:]

    let vault: ComposeVault
    let undoDelay: Duration
    private let toasts: ToastCenter

    init(toasts: ToastCenter, vault: ComposeVault = ComposeVault(), undoDelay: Duration = .seconds(10)) {
        self.toasts = toasts
        self.vault = vault
        self.undoDelay = undoDelay
    }

    /// The composer for the sheet. Nothing while the app is locked: a sheet would be shown above the lock screen, so the
    /// composer waits and appears after the unlock.
    func presentedSession(isLocked: Bool) -> ComposeSession? {
        isLocked ? nil : presented
    }

    /// What the sheet binding writes back. While the app is locked the binding reads nil, so SwiftUI dismisses the sheet
    /// and writes nil: that is not the user closing the composer, which comes back after the unlock.
    func setPresentedSession(_ session: ComposeSession?, isLocked: Bool) {
        if session == nil, isLocked { return }
        presented = session
    }

    /// The request for a composer window, taken once; it stays while the app is locked.
    func takeWindowRequest(isLocked: Bool) -> ComposeRequest? {
        guard !isLocked, let request = windowRequest else { return nil }
        windowRequest = nil
        return request
    }

    var opensInWindow: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    // MARK: Opening

    func open(
        _ kind: ComposeRequest.Kind, in account: AccountSession, id: UUID = UUID(), writesWithAI: Bool = false,
        aiInstruction: String? = nil
    ) {
        let request = ComposeRequest(
            id: id, account: account.id, kind: kind, writesWithAI: writesWithAI ? true : nil, aiInstruction: aiInstruction)
        let session = self.session(for: request, account: account)
        if opensInWindow { windowRequest = request } else { presented = session }
    }

    /// The session of a request, created when the request is new to this process (a window restored by the system).
    func session(for request: ComposeRequest, account: AccountSession) -> ComposeSession {
        if let existing = sessions[request.id] { return existing }
        let session = ComposeSession(request: request, account: account, undoDelay: undoDelay, vault: vault)
        sessions[request.id] = session
        return session
    }

    /// Opens the drafts the app left unfinished the last time, and the items the Share Extension left.
    func resumeUnfinished(in account: AccountSession) {
        for entry in vault.unfinished(of: account.id) where sessions[entry.id] == nil {
            open(.resume, in: account, id: entry.id)
        }
        guard let directory = SharedHandoff.directory(createIfNeeded: false) else { return }
        for item in SharedHandoff.pending(in: directory) where !sessions.values.contains(where: { $0.request.kind == .shared(item.id) }) {
            open(.shared(item.id), in: account)
        }
    }

    func release(_ session: ComposeSession) {
        if presented?.id == session.id { presented = nil }
        sessions[session.id] = nil
    }

    /// The account signed out: its composers close without saving, and its drafts leave the device.
    func discardAll(of account: AccountID) {
        for session in sessions.values where session.request.account == account { release(session) }
        if presented?.request.account == account { presented = nil }
        if windowRequest?.account == account { windowRequest = nil }
        vault.removeAll(of: account)
    }

    /// False once the composer was closed or discarded; a closed composer writes no draft.
    func isOpen(_ session: ComposeSession) -> Bool {
        sessions[session.id] != nil
    }

    // MARK: Closing

    /// The user left the composer without sending: keep the draft (saved on the server through the outbox) or drop it.
    func finish(_ session: ComposeSession, keepDraft: Bool) async {
        if let model = session.model {
            if keepDraft {
                await model.autosaveIfNeeded()
            } else if let serverID = model.makeDraft()?.emailId {
                _ = try? await session.account.services.outbox.delete(emailId: serverID)
            }
            model.close()
            // A draft save still queued would put a server draft back after the discard.
            if !keepDraft { await model.cancelPendingSave() }
        }
        vault.remove(session.id)
        if case .shared(let id) = session.request.kind, let directory = SharedHandoff.directory(createIfNeeded: false) {
            SharedHandoff.remove(id, in: directory)
        }
        release(session)
    }

    // MARK: Sending

    /// The message is queued. Shows the undo toast for the length of the delay, keeps the app running until the
    /// submission is done and reports how it ended.
    func didQueueSend(_ session: ComposeSession) {
        guard let model = session.model else { return }
        vault.remove(session.id)
        if case .shared(let id) = session.request.kind, let directory = SharedHandoff.directory(createIfNeeded: false) {
            SharedHandoff.remove(id, in: directory)
        }
        if presented?.id == session.id { presented = nil }
        let sendAfter: Date? = if case .sending(_, let date) = model.sendState { date } else { nil }
        let delay = sendAfter.map { max($0.timeIntervalSinceNow, 1) } ?? 5
        toasts.show(
            Toast(
                message: String(localized: "Sending message…"), actionTitle: "Undo",
                action: { [weak self] in Task { await self?.undoSend(session) } }, duration: .seconds(delay)))
        Task { await track(session) }
    }

    private func undoSend(_ session: ComposeSession) async {
        guard let model = session.model else { return }
        if await model.cancelSend() {
            // Back to editing: the composer opens again with everything as it was.
            if opensInWindow { windowRequest = session.reopeningRequest() } else { presented = session }
        } else {
            toasts.show(Toast(message: String(localized: "The message was already sent.")))
        }
    }

    /// Watches the send until it is over. The background task keeps the process alive while the submission runs.
    private func track(_ session: ComposeSession) async {
        guard let model = session.model else { return }
        let work = BackgroundWork("tm.send")
        defer { work.end() }
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            switch model.sendState {
            case .sent:
                var message = String(localized: "Message sent")
                if let days = session.reminder?.days(from: .now), let emailID = model.makeDraft()?.emailId {
                    let armed = (try? await session.account.services.api.mailExtras.armFollowUp(messageID: emailID, days: days)) != nil
                    message += " " + (armed ? String(localized: "Reminder set.") : String(localized: "The reminder could not be set."))
                }
                toasts.show(Toast(message: message))
                model.close()
                release(session)
                // The sent copy is on the server: pull it into the cache so Sent shows it without waiting for a push.
                await session.account.refresh()
                return
            case .scheduled:
                model.close()
                release(session)
                return
            case .failed(let failure):
                toasts.show(
                    Toast(
                        message: String(localized: "Message not sent. \(failure.userMessage)"), actionTitle: "Retry",
                        action: { [weak self] in
                            Task {
                                await model.retrySend()
                                await self?.track(session)
                            }
                        }, duration: .seconds(15)))
                return
            case .editing:
                // Taken back by the undo: the composer owns it again.
                return
            case .sending:
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}
