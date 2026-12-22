import Foundation
import Observation
import TMMailContent
import TMModel
import TMNetworking
import TMServerAPI
import TMStore
import TMSync

/// When opening a message marks it read (plans/01 M3.3: immediately, after a time, never).
public enum MarkReadPolicy: Equatable, Sendable {
    case immediately
    case after(Duration)
    case never
}

/// What happens to the remote content (images) of the open message.
public enum RemoteContentDecision: Equatable, Sendable {
    /// The message references nothing remote.
    case notNeeded
    /// Blocked; the banner offers "load once" and "always for this sender".
    case blocked
    case allowedOnce
    /// The user allowed this sender, or the account setting allows it for new senders.
    case allowedForSender
    /// The account setting allows remote content for everybody.
    case allowedAlways
}

public enum ReaderError: Error, Equatable, Sendable {
    /// Only http(s) image URLs go to the proxy.
    case unsupportedImageURL
    /// The proxy answered with something that is not an image.
    case notAnImage(mimeType: String?)
}

/// Loads and renders one message: the body from the cache or the server, sanitized HTML from `TMMailContent` rendered
/// off the main actor, the remote content decision, the image proxy loader and the mark-as-read policy.
@MainActor
@Observable
public final class ReaderModel {
    public enum State: Equatable {
        case idle
        case loading
        case loaded
        /// Offline without a cached body, 404, 403 or another failure.
        case failed(LoadFailure)
    }

    /// Largest proxied image the loader returns.
    public static let maxImageBytes = 10 * 1024 * 1024

    /// The URL scheme both apps register for the mail web view: remote images (`tmimg://i/?url=…`) and inline
    /// images (`tmimg://c/<n>`) go through ``loadProxiedImage(url:)``. Pass it as `imageScheme`.
    public nonisolated static let imageScheme = "tmimg"

    public let session: AccountSession
    public var markReadPolicy: MarkReadPolicy
    public let linkPolicy: LinkPolicy
    /// The app scheme the web view serves images through; nil renders plain proxy URLs and local file URLs.
    public let imageScheme: String?
    public private(set) var state: State = .idle
    public private(set) var emailId: String?
    public private(set) var detail: EmailDetail?
    public private(set) var rendered: RenderedMail?
    public private(set) var remoteDecision: RemoteContentDecision = .notNeeded
    /// Why saving "always for this sender" failed.
    public private(set) var settingsFailure: LoadFailure?
    public private(set) var isMarkedRead = false

    private struct InlinePart {
        var file: URL
        var type: String
    }

    private let sleep: @Sendable (Duration) async throws -> Void
    private let inlineCacheRoot: URL
    private var generation = 0
    private var markReadTask: Task<Void, Never>?
    private var markReadIsTimed = false
    /// Inline parts of the open message by Content-ID, as the renderer references them.
    private var inlineImages: [String: URL] = [:]
    private var inlineParts: [InlinePart] = []
    private var inlineDirectory: URL?

    public init(
        session: AccountSession, markReadPolicy: MarkReadPolicy = .after(.seconds(1)),
        linkPolicy: LinkPolicy = LinkPolicy(allowsCalls: false), imageScheme: String? = nil,
        inlineCacheRoot: URL = FileManager.default.temporaryDirectory.appending(path: "TarleMailInline", directoryHint: .isDirectory),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.session = session
        self.markReadPolicy = markReadPolicy
        self.linkPolicy = linkPolicy
        self.imageScheme = imageScheme?.lowercased()
        self.inlineCacheRoot = inlineCacheRoot
        self.sleep = sleep
    }

    // MARK: Opening

    /// Loads in a task of its own. SwiftUI cancels a view's task when the view goes away for a moment; the cancelled
    /// read then showed as a failure of the message. ``close()`` or another ``open(emailId:)`` still ends the load.
    public func open(emailId: String) async {
        await Task { await self.load(emailId: emailId) }.value
    }

    private func load(emailId: String) async {
        close()
        generation += 1
        let current = generation
        self.emailId = emailId
        state = .loading
        let store = session.services.store
        do {
            let summary = try await store.email(id: emailId)
            // Marking read starts when the message is opened, not once it has loaded and rendered: a message that was
            // opened and left at once counts as read.
            if let summary { await scheduleMarkRead(summary: summary, generation: current) }
            let loaded: EmailDetail
            if let summary, let body = try? await store.body(emailId: emailId) {
                loaded = EmailDetail(
                    summary: summary, cc: body.cc, textBody: body.text, htmlBody: body.html, attachments: body.attachments)
            } else {
                loaded = try await session.services.backend.detail(emailId: emailId)
                if summary != nil { try? await store.storeBody(Self.body(of: loaded)) }
            }
            guard current == generation else { return }
            if summary == nil { await scheduleMarkRead(summary: loaded.summary, generation: current) }
            detail = loaded
            await loadInlineImages(of: loaded, generation: current)
            guard current == generation else { return }
            await render(allowRemote: false, generation: current)
            guard current == generation else { return }
            state = .loaded
            await decideRemoteContent(generation: current)
        } catch {
            guard current == generation else { return }
            state = .failed(LoadFailure(error))
        }
    }

    /// Fetches the body of a message the user is likely to open next into the cache, so opening it needs no wait. A
    /// message already cached, not in the cache at all, or offline is left alone; nothing here changes the open message.
    public func prefetchBody(emailId: String) async {
        let store = session.services.store
        guard (try? await store.email(id: emailId)) != nil, (try? await store.body(emailId: emailId)) == nil,
            let loaded = try? await session.services.backend.detail(emailId: emailId)
        else { return }
        try? await store.storeBody(Self.body(of: loaded))
    }

    /// Cancels pending work (the mark-as-read timer) and forgets the message.
    public func close() {
        generation += 1
        // A pending timer is cancelled; marking read at once is not, it belongs to a message that was opened.
        if markReadIsTimed {
            markReadTask?.cancel()
            markReadTask = nil
        }
        emailId = nil
        detail = nil
        rendered = nil
        remoteDecision = .notNeeded
        settingsFailure = nil
        isMarkedRead = false
        state = .idle
        inlineImages = [:]
        inlineParts = []
        if let inlineDirectory { try? FileManager.default.removeItem(at: inlineDirectory) }
        inlineDirectory = nil
    }

    private static func body(of detail: EmailDetail) -> EmailBody {
        EmailBody(
            emailId: detail.id, text: detail.textBody, html: detail.htmlBody, cc: detail.cc, attachments: detail.attachments,
            fetchedAt: Date())
    }

    /// The detail with `Message-ID`, `In-Reply-To` and `References`, which a cached body does not have. For replies.
    public func completeDetail() async throws -> EmailDetail {
        guard let detail else { throw LoadFailure.notFound }
        guard detail.messageId.isEmpty else { return detail }
        return try await session.services.backend.detail(emailId: detail.id)
    }

    // MARK: Rendering and remote content

    /// Downloads the inline images (`cid:` parts) of the message into a cache directory, so the renderer can point
    /// the `cid:` references at them. A part that fails to download stays a blank image.
    private func loadInlineImages(of detail: EmailDetail, generation current: Int) async {
        let parts = detail.attachments.filter {
            $0.cid != nil && $0.type.lowercased().hasPrefix("image/") && $0.size <= Self.maxImageBytes
        }
        guard !parts.isEmpty else { return }
        let directory = inlineCacheRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return
        }
        inlineDirectory = directory
        let backend = session.services.backend
        for attachment in parts {
            guard let cid = attachment.cid else { continue }
            let file = directory.appending(path: String(inlineParts.count))
            do {
                try await backend.downloadAttachment(
                    blobId: attachment.blobId, name: attachment.name ?? "inline", type: attachment.type, to: file)
            } catch {
                continue
            }
            guard current == generation else { return }
            // With an app scheme the web view cannot read files; it asks ``loadProxiedImage(url:)`` for `<scheme>://c/<n>`.
            inlineImages[cid] = imageScheme.flatMap { URL(string: "\($0)://c/\(inlineParts.count)") } ?? file
            inlineParts.append(InlinePart(file: file, type: attachment.type.lowercased()))
        }
    }

    private func render(allowRemote: Bool, generation current: Int) async {
        guard let detail else { return }
        let api = session.services.api
        let proxy = imageScheme.flatMap { RemoteProxy(scheme: $0) }
            ?? RemoteProxy(origin: api.baseURL, rewrite: api.remoteImages.rewrite)
        let options = RenderOptions(allowRemote: allowRemote, proxy: proxy, inlineImages: inlineImages)
        let result = await Task.detached(priority: .userInitiated) { MailRenderer.render(detail, options: options) }.value
        guard current == generation else { return }
        rendered = result
    }

    /// The account's remote-content setting (`settings` scope) decides; without it everything stays blocked until the
    /// user allows it once.
    private func decideRemoteContent(generation current: Int) async {
        guard let rendered, rendered.hasRemoteContent else {
            remoteDecision = .notNeeded
            return
        }
        remoteDecision = rendered.remoteContentLoaded ? .allowedOnce : .blocked
        guard session.features.settings, let sender = senderAddress else { return }
        let api = session.services.api.settings
        guard let setting = try? await api.remoteContent(sender: sender), current == generation else { return }
        let decision: RemoteContentDecision?
        switch setting.mode {
        case .allow: decision = .allowedAlways
        case .newSender: decision = setting.senderAllowed == true ? .allowedForSender : nil
        case .ask:
            // The server reports saved senders only in "new sender" mode, but "Always for This Sender" is offered in
            // every mode; a sender saved with it loads without asking here too.
            let saved = (try? await api.remoteContentSenders().senders) ?? []
            guard current == generation else { return }
            decision = saved.contains { $0.lowercased() == sender } ? .allowedForSender : nil
        }
        if let decision {
            await render(allowRemote: true, generation: current)
            guard current == generation else { return }
            remoteDecision = decision
        }
    }

    private var senderAddress: String? {
        detail?.summary.from.first?.email.lowercased()
    }

    /// "Load once": this message only, through the image proxy.
    public func allowRemoteContentOnce() async {
        guard remoteDecision == .blocked else { return }
        await render(allowRemote: true, generation: generation)
        remoteDecision = .allowedOnce
    }

    /// "Always for this sender": saved on the server (`settings` scope), then loaded.
    public func alwaysAllowRemoteContentFromSender() async {
        guard remoteDecision == .blocked, let sender = senderAddress else { return }
        guard session.features.settings else {
            settingsFailure = .forbidden
            return
        }
        do {
            try await session.services.api.settings.allowRemoteContent(from: sender)
            settingsFailure = nil
            await render(allowRemote: true, generation: generation)
            remoteDecision = .allowedForSender
        } catch {
            settingsFailure = LoadFailure(error)
        }
    }

    // MARK: Image proxy

    /// Loads an image through the server's proxy with the account's key, for a `WKURLSchemeHandler`: the web view
    /// cannot send the bearer header itself. `url` is the remote image URL or the proxy URL the renderer produced; the
    /// key only ever goes to the account's server, never to the remote host.
    ///
    /// With an ``imageScheme``, `url` may also be what the renderer wrote for the web view: `<scheme>://i/?url=<remote>`
    /// for a remote image, `<scheme>://c/<n>` for an inline part already downloaded.
    public func loadProxiedImage(url: URL) async throws -> (Data, String) {
        let api = session.services.api
        let proxied: URL
        if let imageScheme, url.scheme?.lowercased() == imageScheme {
            if url.host()?.lowercased() == "c" { return try await inlineImage(url) }
            guard let remote = RemoteProxy.remoteURL(inRequest: url, scheme: imageScheme) else {
                throw ReaderError.unsupportedImageURL
            }
            proxied = api.remoteImages.proxiedURL(for: remote)
        } else if Self.isProxyURL(url, of: api.baseURL) {
            proxied = url
        } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil {
            proxied = api.remoteImages.proxiedURL(for: url)
        } else {
            throw ReaderError.unsupportedImageURL
        }
        let request = HTTPRequest(
            url: proxied, headers: ["Accept": "image/*"], credential: session.credential.bearer,
            maxResponseBytes: Self.maxImageBytes)
        let response: HTTPResponse
        do {
            response = try await session.services.http.send(request)
        } catch let error as HTTPError {
            throw LoadFailure(error)
        }
        let mime = response.header("content-type")?.split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let mime, mime.hasPrefix("image/") else { throw ReaderError.notAnImage(mimeType: mime) }
        return (response.body, mime)
    }

    private func inlineImage(_ url: URL) async throws -> (Data, String) {
        guard let index = Int(url.lastPathComponent), inlineParts.indices.contains(index) else {
            throw ReaderError.unsupportedImageURL
        }
        let part = inlineParts[index]
        let data = try await Task.detached { try Data(contentsOf: part.file) }.value
        return (data, part.type)
    }

    private static func isProxyURL(_ url: URL, of base: URL) -> Bool {
        url.scheme?.lowercased() == base.scheme?.lowercased() && url.host()?.lowercased() == base.host()?.lowercased()
            && url.port == base.port && url.path == "/api/v1/remote-images"
    }

    // MARK: Links

    /// What a navigation in the mail view may do (`TMMailContent.LinkPolicy`): open externally after showing the
    /// real target, compose, confirm a call, or nothing.
    public func decide(link: URL) -> LinkDecision {
        linkPolicy.decide(url: link)
    }

    // MARK: Mark as read

    private func scheduleMarkRead(summary: EmailSummary, generation current: Int) async {
        guard summary.isUnread, markReadPolicy != .never else { return }
        let mailboxId = summary.mailboxIds.sorted().first
        let record = try? await session.services.store.mailboxes().first { $0.id == mailboxId }
        let capabilities = mailboxId.map { session.services.capabilities(of: record, id: $0) } ?? .none
        guard capabilities.canMarkRead, current == generation else { return }
        let id = summary.id
        let policy = markReadPolicy
        let session = session
        markReadIsTimed = policy != .immediately
        markReadTask = Task { [weak self, sleep] in
            if case .after(let delay) = policy {
                do { try await sleep(delay) } catch { return }
                guard let self, self.generation == current else { return }
            }
            // Not tied to the reader: the change goes through even when the reader is closed or gone meanwhile.
            _ = try? await session.services.outbox.setKeywords(emailId: id, add: [.seen])
            session.notifyChanged()
            guard let self, self.generation == current else { return }
            self.isMarkedRead = true
        }
    }

    /// Waits for the mark-as-read timer, for callers that need the result (tests, shortcuts).
    public func waitForMarkRead() async {
        await markReadTask?.value
    }
}
