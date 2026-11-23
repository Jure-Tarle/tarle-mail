import Foundation
import TMFeatures
import TMMailContent
import TMModel

/// What a composer window is for: the value of `WindowGroup(for:)`, so the system restores the window after a restart
/// (plans/01 M5.1). The id names the window and its stored draft; it is new for every message.
struct ComposeRequest: Codable, Hashable {
    enum Kind: String, Codable {
        case new, reply, replyAll, forward, mailto
    }

    var id = UUID()
    var accountID: String
    var kind: Kind
    /// The message a reply or forward answers.
    var emailID: String?
    /// The `mailto:` link of `kind == .mailto`.
    var mailto: String?
    /// Text typed in the quick reply, placed above the quote.
    var seedText: String?

    static func new(accountID: String) -> ComposeRequest {
        ComposeRequest(accountID: accountID, kind: .new)
    }

    static func answering(_ kind: Kind, emailID: String, accountID: String, seedText: String? = nil) -> ComposeRequest {
        ComposeRequest(accountID: accountID, kind: kind, emailID: emailID, seedText: seedText)
    }

    static func mailto(_ components: MailtoComponents, accountID: String) -> ComposeRequest {
        var url = URLComponents()
        url.scheme = "mailto"
        url.path = components.to.joined(separator: ",")
        var items: [URLQueryItem] = []
        if !components.cc.isEmpty { items.append(URLQueryItem(name: "cc", value: components.cc.joined(separator: ","))) }
        if !components.bcc.isEmpty { items.append(URLQueryItem(name: "bcc", value: components.bcc.joined(separator: ","))) }
        if let subject = components.subject { items.append(URLQueryItem(name: "subject", value: subject)) }
        if let body = components.body { items.append(URLQueryItem(name: "body", value: body)) }
        url.queryItems = items.isEmpty ? nil : items
        return ComposeRequest(accountID: accountID, kind: .mailto, mailto: url.string)
    }
}

/// The last saved state of every open composer, in files next to the account data, one folder per account so signing
/// out removes them with ``removeAll(of:)``. The model's own draft id is not settable, so the window restores its
/// draft from here (`ComposeMode.resume`); the file goes when the message is sent.
struct ComposeSnapshotStore: Sendable {
    let directory: URL

    private func folder(_ account: String) -> URL {
        let name = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "account"
        return directory.appending(path: name.isEmpty ? "account" : name, directoryHint: .isDirectory)
    }

    private func file(_ id: UUID, _ account: String) -> URL {
        folder(account).appending(path: "\(id.uuidString).json")
    }

    func load(_ id: UUID, account: String) -> Draft? {
        guard let data = try? Data(contentsOf: file(id, account)) else { return nil }
        return try? JSONDecoder().decode(Draft.self, from: data)
    }

    func save(_ draft: Draft, for id: UUID, account: String) {
        try? FileManager.default.createDirectory(at: folder(account), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(draft) else { return }
        try? data.write(to: file(id, account), options: .atomic)
    }

    func remove(_ id: UUID, account: String) {
        try? FileManager.default.removeItem(at: file(id, account))
    }

    /// Removes every snapshot of `account`, the folder with them. For sign-out.
    func removeAll(of account: String) {
        try? FileManager.default.removeItem(at: folder(account))
    }

    /// Drops snapshots nobody restored for a month (a window that was closed unsent keeps its draft on the server).
    func prune(olderThan age: TimeInterval = 30 * 24 * 3600, now: Date = .now) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
            for url in files {
                let modified = (try? url.resourceValues(forKeys: keys))?.contentModificationDate
                if let modified, now.timeIntervalSince(modified) > age { try? FileManager.default.removeItem(at: url) }
            }
        }
    }
}

/// Builds the composer model for a window: from the stored snapshot after a restart, else from the request (the
/// message a reply answers is fetched with its `Message-ID` headers).
@MainActor
enum ComposerFactory {
    static func model(for request: ComposeRequest, session: AccountSession, snapshots: ComposeSnapshotStore) async throws -> ComposerModel {
        let mode = try await mode(for: request, session: session, snapshots: snapshots)
        let model = ComposerModel(session: session, mode: mode)
        await model.prepare()
        if case .resume = mode {} else if let seed = request.seedText, !seed.isEmpty {
            SeededBody.apply(seed, to: model)
        }
        return model
    }

    private static func mode(for request: ComposeRequest, session: AccountSession, snapshots: ComposeSnapshotStore) async throws -> ComposeMode {
        if let draft = snapshots.load(request.id, account: request.accountID) { return .resume(draft) }
        switch request.kind {
        case .new:
            return .new
        case .reply, .replyAll, .forward:
            guard let emailID = request.emailID else { throw LoadFailure.notFound }
            let detail = try await session.services.backend.detail(emailId: emailID)
            return switch request.kind {
            case .reply: .reply(detail)
            case .replyAll: .replyAll(detail)
            default: .forward(detail)
            }
        case .mailto:
            guard let link = request.mailto.flatMap(URL.init(string:)),
                case .compose(let components) = LinkPolicy(allowsCalls: false).decide(url: link)
            else { return .new }
            return .mailto(components)
        }
    }
}

/// Puts text typed above the quote of a reply: the first empty line of the model's body is where the cursor starts.
@MainActor
enum SeededBody {
    static func apply(_ text: String, to model: ComposerModel) {
        let paragraphs = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "<div>\($0.isEmpty ? "<br>" : RichText.escape(String($0)))</div>" }.joined()
        var html = model.htmlBody
        if let lead = html.range(of: "<p><br></p>") {
            html.replaceSubrange(lead, with: paragraphs)
        } else {
            html = paragraphs + html
        }
        model.setBody(html: html, text: text + model.textBody)
    }
}
