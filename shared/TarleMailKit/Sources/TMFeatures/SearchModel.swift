import Foundation
import Observation
import Synchronization
import TMModel
import TMStore

/// Keeps the recent searches. The app injects persistence (for example `UserDefaults`); the model only needs this.
public protocol RecentSearchStore: Sendable {
    func load() -> [String]
    func save(_ searches: [String])
}

/// For tests and previews.
public final class InMemoryRecentSearchStore: RecentSearchStore {
    private let items = Mutex<[String]>([])

    public init(_ searches: [String] = []) {
        items.withLock { $0 = searches }
    }

    public func load() -> [String] { items.withLock { $0 } }
    public func save(_ searches: [String]) { items.withLock { $0 = searches } }
}

/// Search as plans/01 M4.3 describes it: the typed text is parsed into a structured query; matches from the local
/// full-text index appear at once, the server's matches (`Email/query`) follow and are merged in.
@MainActor
@Observable
public final class SearchModel {
    public enum State: Equatable {
        /// Nothing typed.
        case idle
        /// The local results are in, the server's are pending.
        case searching
        case results
        case empty
        /// Nothing found locally and the server could not be asked (offline, 401, 403, other).
        case failed(LoadFailure)
    }

    public enum ServerState: Equatable {
        case notAsked
        case pending
        case done
        /// The server half failed; the local results stay.
        case unavailable(LoadFailure)
    }

    public static let maxRecentSearches = 10

    public let session: AccountSession
    public var scope: SearchScope
    public var queryText = ""
    public private(set) var query = SearchQuery()
    public private(set) var results: [EmailSummary] = []
    public private(set) var state: State = .idle
    public private(set) var serverState: ServerState = .notAsked
    public private(set) var recentSearches: [String]

    private let limit: Int
    private let recents: any RecentSearchStore
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private var generation = 0

    public init(
        session: AccountSession, scope: SearchScope = .allMailboxes, limit: Int = 50,
        recents: any RecentSearchStore = InMemoryRecentSearchStore(), calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.scope = scope
        self.limit = limit
        self.recents = recents
        self.calendar = calendar
        self.now = now
        recentSearches = recents.load()
    }

    /// Typing: parses `queryText` and shows the local matches right away.
    public func queryChanged() async {
        generation += 1
        let current = generation
        query = SearchQuery.parse(queryText, calendar: calendar)
        serverState = .notAsked
        guard !query.isEmpty else {
            results = []
            state = .idle
            return
        }
        do {
            let local = try await searchLocal()
            guard current == generation else { return }
            results = local
            state = local.isEmpty ? .empty : .results
        } catch {
            guard current == generation else { return }
            results = []
            state = .failed(LoadFailure(error))
        }
    }

    /// Return pressed: local matches, then the server's, merged; the text becomes a recent search.
    public func submit() async {
        await queryChanged()
        guard !query.isEmpty else { return }
        let current = generation
        remember(queryText)
        guard let filter = query.jmapFilter(scope: scope, now: now(), calendar: calendar) else { return }
        serverState = .pending
        if results.isEmpty { state = .searching }
        do {
            let remote = try await session.services.backend.search(filter: filter, limit: limit)
            guard current == generation else { return }
            results = Self.merge(local: results, remote: remote).prefix(limit).map { $0 }
            serverState = .done
            state = results.isEmpty ? .empty : .results
        } catch {
            guard current == generation else { return }
            let failure = LoadFailure(error)
            serverState = .unavailable(failure)
            state = results.isEmpty ? .failed(failure) : .results
        }
    }

    public func clear() {
        generation += 1
        queryText = ""
        query = SearchQuery()
        results = []
        state = .idle
        serverState = .notAsked
    }

    public func removeRecent(_ search: String) {
        recentSearches.removeAll { $0 == search }
        recents.save(recentSearches)
    }

    public func clearRecents() {
        recentSearches = []
        recents.save([])
    }

    private func remember(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        recentSearches.insert(trimmed, at: 0)
        recentSearches = Array(recentSearches.prefix(Self.maxRecentSearches))
        recents.save(recentSearches)
    }

    // MARK: Local search

    /// The index finds words (as prefixes, also in the body); the parts it cannot express (fields, flags, dates) are
    /// checked on the candidates. A query without words scans the newest cached mail instead.
    private func searchLocal() async throws -> [EmailSummary] {
        let store = session.services.store
        let candidates: [EmailSummary]
        let indexText = query.indexText
        if indexText.isEmpty {
            let mailboxes = try await store.mailboxes()
            let sources: [String]
            if case .mailbox(let id) = scope { sources = [id] } else { sources = mailboxes.map(\.id).sorted() }
            candidates = try await MessageFeed(store: store).page(sources: sources, keyword: nil, after: nil, limit: 500)
        } else {
            candidates = try await store.search(indexText, limit: limit * 4)
        }
        let moment = now()
        return candidates.filter { email in
            if case .mailbox(let id) = scope, !email.mailboxIds.contains(id) { return false }
            return query.matches(email, now: moment, calendar: calendar)
        }.prefix(limit).map { $0 }
    }

    /// The cached copy wins where both have an email: it carries the pending local changes.
    static func merge(local: [EmailSummary], remote: [EmailSummary]) -> [EmailSummary] {
        let known = Set(local.map(\.id))
        return (local + remote.filter { !known.contains($0.id) })
            .sorted { ($0.receivedAt, $0.id) > ($1.receivedAt, $1.id) }
    }
}
