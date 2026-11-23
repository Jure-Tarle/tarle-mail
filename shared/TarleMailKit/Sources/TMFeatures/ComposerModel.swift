import Foundation
import Observation
import TMJMAP
import TMMailContent
import TMModel
import TMServerAPI
import TMStore
import TMSync

public enum ComposeMode: Sendable {
    case new
    case reply(EmailDetail)
    case replyAll(EmailDetail)
    case forward(EmailDetail)
    /// A `mailto:` link (`LinkPolicy` decided to compose).
    case mailto(MailtoComponents)
    /// A saved draft, for example from the outbox after a crash or from the Drafts folder.
    case resume(Draft)
}

public enum RecipientField: Sendable {
    case to, cc, bcc
}

public struct Recipient: Hashable, Identifiable, Sendable {
    public var address: EmailAddress
    /// False for text that is not an address; the token shows as an error and blocks sending.
    public var isValid: Bool

    public var id: String { address.email.lowercased() }

    public init(address: EmailAddress, isValid: Bool = true) {
        self.address = address
        self.isValid = isValid
    }
}

public struct ComposerAttachment: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case uploading
        case uploaded(BlobRef)
        /// Above the account's attachment limit (or the server's upload limit). With Drive (`canUseDrive`) it can go
        /// as a link instead; ``ComposerAttachment/sendAsDriveLink`` records that choice.
        case overLimit(canUseDrive: Bool)
        case failed(LoadFailure)
    }

    public var id: UUID
    public var name: String
    public var type: String
    public var size: Int
    public var state: State
    /// Above the policy's cloud threshold but still allowed: the UI may suggest a Drive link.
    public var suggestsDriveLink: Bool
    public var sendAsDriveLink: Bool
}

public enum ComposerIssue: Equatable, Sendable {
    case noIdentity
    case noRecipient
    case invalidRecipient(String)
    case attachmentUploading(String)
    /// Over the limit and not marked for a Drive link: remove it or send it as a link.
    case attachmentOverLimit(String)
}

public enum SendState: Equatable, Sendable {
    case editing
    /// Queued; ``ComposerModel/cancelSend()`` takes it back until `sendAfter`.
    case sending(outboxID: UUID, sendAfter: Date)
    case sent
    case scheduled(Date)
    /// The server or a rights check refused the send. ``ComposerModel/retrySend()`` repeats it with the
    /// idempotency check of the outbox; ``ComposerModel/discardFailedSend()`` returns to editing.
    case failed(LoadFailure)
}

/// One message being written: sender, recipients with contact suggestions, body, attachments, signature, autosave to
/// the outbox, send with undo, scheduled send (plans/01 M5).
@MainActor
@Observable
public final class ComposerModel {
    public let session: AccountSession
    public let mode: ComposeMode
    public private(set) var identities: [Identity] = []
    public private(set) var selectedIdentityID: IdentityID?
    public var to: [Recipient] = []
    public var cc: [Recipient] = []
    public var bcc: [Recipient] = []
    public var subject = ""
    /// The editor content as HTML and as plain text; the view keeps both in step (`setBody(html:text:)`).
    public private(set) var htmlBody = ""
    public private(set) var textBody = ""
    public private(set) var attachments: [ComposerAttachment] = []
    public private(set) var contactSuggestions: [Recipient] = []
    public private(set) var sendState: SendState = .editing
    /// Why the last attempt to queue a send or a save failed.
    public private(set) var sendFailure: LoadFailure?
    public private(set) var saveFailure: LoadFailure?
    public private(set) var identityFailure: LoadFailure?
    public private(set) var lastSavedAt: Date?
    public var undoDelay: Duration

    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let autosaveInterval: Duration
    private let debounce: Duration
    private let dateText: @Sendable (Date) -> String

    /// Identifies the draft in the outbox and on the server; stable across saves. A resumed draft keeps its own id.
    public let draftID: UUID
    private var serverEmailId: String?
    private var messageID: String?
    private var messageIDLocked = false
    private var inReplyTo: [String] = []
    private var references: [String] = []
    private var attachmentData: [UUID: Data] = [:]
    private var insertedHTMLSignature = ""
    private var insertedTextSignature = ""
    private var prepared = false
    private var initialFingerprint = 0
    private var savedFingerprint: Int?
    private var saveOutboxIDs: Set<UUID> = []
    private var sendOutboxID: UUID?
    private var autosaveTask: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    private var contactTask: Task<Void, Never>?
    private var contactGeneration = 0

    public init(
        session: AccountSession, mode: ComposeMode = .new, undoDelay: Duration = .seconds(10),
        autosaveInterval: Duration = .seconds(5), contactDebounce: Duration = .milliseconds(250),
        draftID: UUID? = nil, now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        dateText: @escaping @Sendable (Date) -> String = { $0.formatted(date: .abbreviated, time: .shortened) }
    ) {
        self.session = session
        self.mode = mode
        if let draftID {
            self.draftID = draftID
        } else if case .resume(let draft) = mode {
            self.draftID = draft.id
        } else {
            self.draftID = UUID()
        }
        self.undoDelay = undoDelay
        self.autosaveInterval = autosaveInterval
        debounce = contactDebounce
        self.now = now
        self.sleep = sleep
        self.dateText = dateText
    }

    // MARK: State

    /// Id of the draft email on the server once a save went through; nil before.
    public var serverDraftEmailID: String? { serverEmailId }

    public var selectedIdentity: Identity? {
        identities.first { $0.id == selectedIdentityID }
    }

    /// The sender sends on behalf of the mailbox: the view shows a notice (plans/01 M5.1).
    public var sendsOnBehalf: Bool {
        guard let id = selectedIdentityID else { return false }
        return session.services.permissions.permission(for: id.mailboxId) == .sendOnBehalf
    }

    public var issues: [ComposerIssue] {
        var result: [ComposerIssue] = []
        if selectedIdentity == nil { result.append(.noIdentity) }
        let recipients = to + cc + bcc
        if recipients.isEmpty { result.append(.noRecipient) }
        for recipient in recipients where !recipient.isValid { result.append(.invalidRecipient(recipient.address.email)) }
        for attachment in attachments {
            switch attachment.state {
            case .uploading: result.append(.attachmentUploading(attachment.name))
            case .overLimit where !attachment.sendAsDriveLink: result.append(.attachmentOverLimit(attachment.name))
            case .failed: result.append(.attachmentOverLimit(attachment.name))
            case .overLimit, .uploaded: break
            }
        }
        return result
    }

    public var canSend: Bool {
        issues.isEmpty && sendState == .editing
    }

    /// Attachments the user chose to send as a Drive link; the Drive model uploads them and adds the links.
    public var driveLinkAttachments: [ComposerAttachment] {
        attachments.filter { $0.sendAsDriveLink }
    }

    // MARK: Preparing

    /// Loads the identities that may send, fills the fields for the mode, inserts the signature and starts autosave.
    public func prepare() async {
        guard !prepared else { return }
        prepared = true
        await loadIdentities()
        selectedIdentityID = defaultIdentity()
        apply(mode)
        await loadPreferences()
        initialFingerprint = fingerprint
        await startBackgroundWork()
    }

    private func loadIdentities() async {
        let store = session.services.store
        do {
            let all = try await store.identities()
            let mailboxes = try await store.mailboxes()
            identities = all.filter { identity in
                let owner = mailboxes.first { $0.id == identity.id.mailboxId }
                return session.services.capabilities(of: owner, id: identity.id.mailboxId).canSend
            }
        } catch {
            identityFailure = LoadFailure(error)
        }
    }

    /// The identity the original was addressed to, else the first one that may send.
    private func defaultIdentity() -> IdentityID? {
        switch mode {
        case .reply(let detail), .replyAll(let detail), .forward(let detail):
            let addressed = Set((detail.summary.to + detail.cc).map { $0.email.lowercased() })
            if let match = identities.first(where: { addressed.contains($0.email.lowercased()) }) { return match.id }
        case .resume(let draft):
            if let id = draft.identityId, identities.contains(where: { $0.id == id }) { return id }
        case .new, .mailto:
            break
        }
        return identities.first?.id
    }

    private var ownAddresses: Set<String> {
        Set(identities.map { $0.email.lowercased() } + [session.account.email.lowercased()])
    }

    private func apply(_ mode: ComposeMode) {
        let signatureHTML = selectedIdentity.map(ComposeBuilder.signatureHTML(for:)) ?? ""
        let signatureText = selectedIdentity.map(ComposeBuilder.signatureText(for:)) ?? ""
        insertedHTMLSignature = signatureHTML
        insertedTextSignature = signatureText
        let lead = "<p><br></p>"
        switch mode {
        case .new:
            htmlBody = lead + signatureHTML
            textBody = signatureText.isEmpty ? "" : "\n\n" + signatureText
        case .reply(let detail), .replyAll(let detail):
            let recipients = ComposeBuilder.recipients(for: detail, replyAll: isReplyAll(mode), own: ownAddresses)
            to = recipients.to.map { Recipient(address: $0) }
            cc = recipients.cc.map { Recipient(address: $0) }
            subject = ComposeBuilder.replySubject(detail.summary.subject)
            let threading = ComposeBuilder.threading(for: detail)
            inReplyTo = threading.inReplyTo
            references = threading.references
            htmlBody = lead + signatureHTML + ComposeBuilder.quoteHTML(for: detail, date: dateText)
            textBody = "\n\n" + (signatureText.isEmpty ? "" : signatureText + "\n\n")
                + ComposeBuilder.quoteText(for: detail, date: dateText)
        case .forward(let detail):
            subject = ComposeBuilder.forwardSubject(detail.summary.subject)
            htmlBody = lead + signatureHTML + ComposeBuilder.forwardHTML(for: detail, date: dateText)
            textBody = "\n\n" + (signatureText.isEmpty ? "" : signatureText + "\n\n")
                + ComposeBuilder.forwardText(for: detail, date: dateText)
            attachments = detail.attachments.filter { !$0.isInline }.map {
                ComposerAttachment(
                    id: UUID(), name: $0.name ?? "attachment", type: $0.type, size: $0.size, state: .uploaded($0.blobId),
                    suggestsDriveLink: false, sendAsDriveLink: false)
            }
        case .mailto(let components):
            to = components.to.map(Self.recipient(from:))
            cc = components.cc.map(Self.recipient(from:))
            bcc = components.bcc.map(Self.recipient(from:))
            subject = components.subject ?? ""
            let body = components.body ?? ""
            textBody = body + (signatureText.isEmpty ? "" : "\n\n" + signatureText)
            htmlBody = (body.isEmpty ? lead : "<p>\(ComposeBuilder.escape(body).replacingOccurrences(of: "\n", with: "<br>"))</p>")
                + signatureHTML
        case .resume(let draft):
            serverEmailId = draft.emailId
            messageID = draft.messageId
            messageIDLocked = true
            to = draft.to.map { Recipient(address: $0) }
            cc = draft.cc.map { Recipient(address: $0) }
            bcc = draft.bcc.map { Recipient(address: $0) }
            subject = draft.subject
            textBody = draft.textBody
            htmlBody = draft.htmlBody ?? ""
            inReplyTo = draft.inReplyTo
            references = draft.references
            insertedHTMLSignature = ""
            insertedTextSignature = ""
            attachments = draft.attachments.map {
                ComposerAttachment(
                    id: UUID(), name: $0.name ?? "attachment", type: $0.type, size: $0.size, state: .uploaded($0.blobId),
                    suggestsDriveLink: false, sendAsDriveLink: false)
            }
        }
    }

    private func isReplyAll(_ mode: ComposeMode) -> Bool {
        if case .replyAll = mode { return true }
        return false
    }

    private static func recipient(from text: String) -> Recipient {
        guard let address = EmailAddress(parsing: text) else {
            return Recipient(address: EmailAddress(email: text), isValid: false)
        }
        return Recipient(address: address)
    }

    /// The undo delay from the account's compose settings (`settings` scope). A failure keeps the default.
    public func loadPreferences() async {
        guard session.features.settings,
            let settings = try? await session.services.api.settings.compose()
        else { return }
        undoDelay = .seconds(min(max(settings.undoSendSeconds, 0), 30))
    }

    // MARK: Editing

    public func setBody(html: String, text: String) {
        htmlBody = html
        textBody = text
    }

    /// Adds the addresses in `text` ("a@b.c", "Name <a@b.c>", comma separated) as tokens. Text that is no address
    /// becomes an invalid token the user can see and remove.
    public func addRecipients(_ text: String, to field: RecipientField) {
        let parsed = EmailAddress.parseList(text).map { Recipient(address: $0) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let added = parsed.isEmpty && !trimmed.isEmpty ? [Recipient(address: EmailAddress(email: trimmed), isValid: false)] : parsed
        update(field) { list in
            for recipient in added where !list.contains(where: { $0.id == recipient.id }) { list.append(recipient) }
        }
    }

    public func removeRecipient(_ id: String, from field: RecipientField) {
        update(field) { $0.removeAll { $0.id == id } }
    }

    private func update(_ field: RecipientField, _ change: (inout [Recipient]) -> Void) {
        switch field {
        case .to: change(&to)
        case .cc: change(&cc)
        case .bcc: change(&bcc)
        }
    }

    /// Switches the sender and swaps the signature. A signature the user edited is left alone.
    public func selectIdentity(_ id: IdentityID) {
        guard id != selectedIdentityID, let identity = identities.first(where: { $0.id == id }) else { return }
        selectedIdentityID = id
        if !messageIDLocked { messageID = nil }
        let html = ComposeBuilder.signatureHTML(for: identity)
        let text = ComposeBuilder.signatureText(for: identity)
        if !insertedHTMLSignature.isEmpty, htmlBody.contains(insertedHTMLSignature) {
            htmlBody = htmlBody.replacingOccurrences(of: insertedHTMLSignature, with: html)
        } else if insertedHTMLSignature.isEmpty, !html.isEmpty {
            htmlBody += html
        }
        if !insertedTextSignature.isEmpty, textBody.contains(insertedTextSignature) {
            textBody = textBody.replacingOccurrences(of: insertedTextSignature, with: text)
        }
        insertedHTMLSignature = html
        insertedTextSignature = text
    }

    // MARK: Contacts

    /// Recipient suggestions from `GET /api/v1/contacts/search` (`contacts` scope) for the text typed so far, after a
    /// short pause; a newer call replaces an older one.
    public func updateContactQuery(_ text: String) {
        contactTask?.cancel()
        contactGeneration += 1
        let generation = contactGeneration
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, session.features.contacts, let mailboxId = selectedIdentityID?.mailboxId else {
            contactSuggestions = []
            contactTask = nil
            return
        }
        contactTask = Task { [weak self, debounce, sleep] in
            do { try await sleep(debounce) } catch { return }
            guard let self, self.contactGeneration == generation else { return }
            let found = try? await self.session.services.api.contacts.search(query: query, mailboxID: mailboxId, limit: 8)
            guard self.contactGeneration == generation, !Task.isCancelled else { return }
            self.contactSuggestions = (found ?? []).filter { !$0.blocked }.map {
                Recipient(address: EmailAddress(name: $0.displayName, email: $0.email))
            }
        }
    }

    /// Waits for the pending suggestion lookup.
    public func waitForContactSearch() async {
        await contactTask?.value
    }

    // MARK: Attachments

    /// Adds a file. Above the account's limit it is not uploaded (``ComposerAttachment/State/overLimit(canUseDrive:)``);
    /// otherwise it is uploaded as a blob.
    public func addAttachment(name: String, type: String, data: Data) async {
        let policy = session.profile?.attachmentPolicy
        let canUseDrive = session.features.drive
        var attachment = ComposerAttachment(
            id: UUID(), name: name, type: type, size: data.count, state: .uploading,
            suggestsDriveLink: policy.map { data.count > $0.cloudThresholdBytes } ?? false, sendAsDriveLink: false)
        if let policy, data.count > policy.maxMb * 1_048_576 {
            attachment.state = .overLimit(canUseDrive: canUseDrive)
            attachment.suggestsDriveLink = false
            attachments.append(attachment)
            return
        }
        attachments.append(attachment)
        let id = attachment.id
        let state: ComposerAttachment.State
        do {
            let blob = try await session.services.backend.upload(data, type: type, name: name)
            attachmentData[id] = data
            state = .uploaded(blob)
        } catch JMAPError.uploadTooLarge {
            state = .overLimit(canUseDrive: canUseDrive)
        } catch {
            state = .failed(LoadFailure(error))
        }
        if let index = attachments.firstIndex(where: { $0.id == id }) { attachments[index].state = state }
    }

    public func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
        attachmentData[id] = nil
    }

    /// Sends an over-limit attachment as a Drive link. Only offered when the account has Drive.
    public func setDriveLink(_ enabled: Bool, for id: UUID) {
        guard let index = attachments.firstIndex(where: { $0.id == id }),
            case .overLimit(let canUseDrive) = attachments[index].state, canUseDrive || !enabled
        else { return }
        attachments[index].sendAsDriveLink = enabled
    }

    // MARK: Draft and autosave

    private var fingerprint: Int {
        var hasher = Hasher()
        hasher.combine(selectedIdentityID?.encoded)
        for recipient in to + cc + bcc { hasher.combine(recipient.id) }
        hasher.combine(to.count)
        hasher.combine(cc.count)
        hasher.combine(subject)
        hasher.combine(htmlBody)
        hasher.combine(textBody)
        for attachment in attachments where !attachment.sendAsDriveLink { hasher.combine(attachment.id) }
        return hasher.finalize()
    }

    /// The event stream exists before this returns, so nothing queued afterwards can be missed.
    private func startBackgroundWork() async {
        let events = await session.services.outbox.events()
        eventsTask?.cancel()
        eventsTask = Task { [weak self] in
            for await event in events {
                self?.handle(event)
            }
        }
        guard autosaveInterval > .zero else { return }
        autosaveTask = Task { [weak self, sleep, autosaveInterval] in
            while !Task.isCancelled {
                do { try await sleep(autosaveInterval) } catch { return }
                await self?.autosaveIfNeeded()
            }
        }
    }

    /// Stops autosave and event handling; call when the window closes, after ``autosaveIfNeeded()``.
    public func close() {
        autosaveTask?.cancel()
        eventsTask?.cancel()
        contactTask?.cancel()
        autosaveTask = nil
        eventsTask = nil
        contactTask = nil
    }

    /// Queues a draft save when something changed since the last one (every 5 s, and when the window closes).
    /// Does nothing for an untouched draft, without a sender, or once the send is queued.
    public func autosaveIfNeeded() async {
        guard sendState == .editing, selectedIdentityID != nil else { return }
        let current = fingerprint
        guard current != initialFingerprint, current != savedFingerprint, let draft = makeDraft() else { return }
        do {
            let id = try await session.services.outbox.saveDraft(draft)
            saveOutboxIDs.insert(id)
            messageIDLocked = true
            savedFingerprint = current
            lastSavedAt = now()
            saveFailure = nil
        } catch {
            saveFailure = LoadFailure(error)
        }
    }

    /// Takes back the draft saves that are still queued, for a composer that is discarded: no new server draft appears.
    /// A save that already reached the server stays (``serverDraftEmailID``). Call after ``close()``. Returns how many
    /// saves it took back.
    @discardableResult
    public func cancelPendingSave() async -> Int {
        var cancelled = 0
        for id in saveOutboxIDs where (try? await session.services.outbox.cancelPendingSave(id: id)) == true {
            cancelled += 1
        }
        saveOutboxIDs = []
        if cancelled > 0 { savedFingerprint = nil }
        return cancelled
    }

    /// The draft as it would be saved or sent now; nil without a sender.
    public func makeDraft() -> Draft? {
        guard let identity = selectedIdentity else { return nil }
        if messageID == nil {
            let domain = identity.email.split(separator: "@").last.map(String.init) ?? "localhost"
            messageID = "\(UUID().uuidString)@\(domain)"
        }
        let sent = attachments.compactMap { attachment -> Attachment? in
            guard case .uploaded(let blob) = attachment.state, !attachment.sendAsDriveLink else { return nil }
            return Attachment(blobId: blob, name: attachment.name, type: attachment.type, size: attachment.size)
        }
        return Draft(
            id: draftID, emailId: serverEmailId, identityId: identity.id, to: to.map(\.address), cc: cc.map(\.address),
            bcc: bcc.map(\.address), subject: subject, textBody: textBody,
            htmlBody: htmlBody.isEmpty ? nil : htmlBody, inReplyTo: inReplyTo, references: references, attachments: sent,
            messageId: messageID ?? "", updatedAt: now())
    }

    private func handle(_ event: OutboxEvent) {
        switch event {
        case .draftSaved(_, let draftId, let emailId) where draftId == draftID:
            serverEmailId = emailId
        case .sent(_, let draftId, _) where draftId == draftID:
            sendState = .sent
        case .failed(let failure):
            if failure.id == sendOutboxID {
                sendState = .failed(failure.isForbidden ? .forbidden : .failed(failure.reason))
            } else if saveOutboxIDs.contains(failure.id) {
                saveFailure = failure.isForbidden ? .forbidden : .failed(failure.reason)
            }
        default:
            break
        }
    }

    // MARK: Sending

    /// Queues the send. It goes out after ``undoDelay``; ``cancelSend()`` takes it back until then.
    public func send() async {
        guard canSend, let draft = makeDraft() else { return }
        sendFailure = nil
        do {
            let id = try await session.services.outbox.send(draft, undoDelay: undoDelay)
            messageIDLocked = true
            sendOutboxID = id
            sendState = .sending(outboxID: id, sendAfter: now().addingTimeInterval(undoDelay.timeInterval))
            autosaveTask?.cancel()
            autosaveTask = nil
        } catch {
            sendFailure = LoadFailure(error)
        }
    }

    /// Takes the send back during the undo delay. Returns false when it already started.
    @discardableResult
    public func cancelSend() async -> Bool {
        guard case .sending(let id, _) = sendState else { return false }
        guard (try? await session.services.outbox.cancelSend(id: id)) != nil else { return false }
        sendOutboxID = nil
        sendState = .editing
        savedFingerprint = nil
        await startBackgroundWork()
        return true
    }

    public func retrySend() async {
        guard case .failed = sendState, let id = sendOutboxID else { return }
        do {
            try await session.services.outbox.retry(id: id)
            sendState = .sending(outboxID: id, sendAfter: now())
        } catch {
            sendFailure = LoadFailure(error)
        }
    }

    public func discardFailedSend() async {
        guard case .failed = sendState else { return }
        if let id = sendOutboxID { try? await session.services.outbox.discard(id: id) }
        sendOutboxID = nil
        sendState = .editing
    }

    /// Schedules the message on the server (`mail:extras`). The server sends it at `date`; until then it is in the
    /// Scheduled list and can be rescheduled or cancelled. Attachments that were not uploaded by this composer (a
    /// forwarded attachment) cannot be scheduled. `followUpDays` arms a reminder for that many days after the send.
    public func schedule(at date: Date, followUpDays: Int? = nil) async {
        guard canSend, session.features.extras, let identity = selectedIdentity else {
            sendFailure = session.features.extras ? nil : .forbidden
            return
        }
        var scheduled: [ScheduledSend.Attachment] = []
        for attachment in attachments where !attachment.sendAsDriveLink {
            guard let data = attachmentData[attachment.id] else {
                sendFailure = .failed(String(localized: "This attachment cannot be sent on a schedule."))
                return
            }
            scheduled.append(.init(filename: attachment.name, type: attachment.type, contentBase64: data.base64EncodedString()))
        }
        let request = ScheduledSend(
            from: identity.email, to: to.map(\.address.email), cc: cc.isEmpty ? nil : cc.map(\.address.email),
            bcc: bcc.isEmpty ? nil : bcc.map(\.address.email), subject: subject, text: textBody,
            html: htmlBody.isEmpty ? nil : htmlBody, mailboxID: identity.id.mailboxId,
            inReplyTo: inReplyTo.first.map { "<\($0)>" },
            references: references.isEmpty ? nil : references.map { "<\($0)>" }.joined(separator: " "),
            attachments: scheduled.isEmpty ? nil : scheduled, scheduledAt: date, followUpDays: followUpDays)
        do {
            let result = try await session.services.api.mailExtras.schedule(request)
            sendFailure = nil
            autosaveTask?.cancel()
            autosaveTask = nil
            sendState = .scheduled(result.scheduledAt ?? date)
        } catch {
            sendFailure = LoadFailure(error)
        }
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
