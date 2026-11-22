import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// A filter chip in the search field. Each one is a piece of the query syntax `SearchQuery` parses, so the typed
/// text and the tokens are one query.
enum SearchToken: Hashable, Identifiable {
    case from(String)
    case to(String)
    case hasAttachment
    case unread
    case flagged
    case newer(String)
    case older(String)

    var id: Self { self }

    var queryText: String {
        switch self {
        case .from(let value): "from:" + Self.quoted(value)
        case .to(let value): "to:" + Self.quoted(value)
        case .hasAttachment: "has:attachment"
        case .unread: "is:unread"
        case .flagged: "is:starred"
        case .newer(let age): "newer:" + age
        case .older(let age): "older:" + age
        }
    }

    var title: String {
        switch self {
        case .from(let value): String(localized: "From: \(value)")
        case .to(let value): String(localized: "To: \(value)")
        case .hasAttachment: String(localized: "Has Attachment")
        case .unread: String(localized: "Unread")
        case .flagged: String(localized: "Flagged")
        case .newer(let age): Self.rangeTitle(age, newer: true)
        case .older(let age): Self.rangeTitle(age, newer: false)
        }
    }

    var systemImage: String {
        switch self {
        case .from: "person"
        case .to: "person.2"
        case .hasAttachment: "paperclip"
        case .unread: "envelope.badge"
        case .flagged: "flag"
        case .newer, .older: "calendar"
        }
    }

    private static func quoted(_ value: String) -> String {
        value.contains(where: \.isWhitespace) ? "\"" + value.replacingOccurrences(of: "\"", with: "") + "\"" : value
    }

    private static func rangeTitle(_ age: String, newer: Bool) -> String {
        switch (age, newer) {
        case ("7d", true): String(localized: "Last 7 days")
        case ("30d", true): String(localized: "Last 30 days")
        case ("1y", true): String(localized: "Last year")
        case ("1y", false): String(localized: "Older than a year")
        default: newer ? String(localized: "Newer than \(age)") : String(localized: "Older than \(age)")
        }
    }

    /// The tokens offered without typing anything: flags and date ranges.
    static let presets: [SearchToken] = [
        .unread, .flagged, .hasAttachment, .newer("7d"), .newer("30d"), .newer("1y"), .older("1y"),
    ]
}

private enum ScopeChoice: Hashable {
    case all
    case mailbox
}

/// The Search tab (plans/02 I4.3): tokens through the suggestions, a scope bar (all mailboxes or the open one), local
/// matches at once, the server's after Return, recent searches.
struct SearchTabView: View {
    let session: AccountSession
    @Environment(AppRouter.self) private var router
    @State private var model: SearchModel
    @State private var text = ""
    @State private var tokens: [SearchToken] = []
    @State private var scope: ScopeChoice = .all

    init(session: AccountSession) {
        self.session = session
        _model = State(
            initialValue: SearchModel(
                session: session, recents: DefaultsRecentSearchStore(key: "tm.recentSearches.\(session.id.rawValue)")))
    }

    /// The mailbox the Mail tab has open, when it is a folder the search can be limited to.
    private var openMailbox: String? {
        if case .mailbox(let id)? = router.selection { return id }
        return nil
    }

    /// The whole query: the tokens as syntax, then the typed text.
    private var composedQuery: String {
        (tokens.map(\.queryText) + [text]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Search")
                .navigationDestination(for: String.self) { id in
                    ConversationView(session: session, emailID: id)
                }
        }
        .searchable(text: $text, tokens: $tokens, placement: .automatic, prompt: "Search mail") { token in
            Label(token.title, systemImage: token.systemImage)
        }
        .searchScopes($scope) {
            Text("All Mailboxes").tag(ScopeChoice.all)
            if openMailbox != nil {
                Text("This Mailbox").tag(ScopeChoice.mailbox)
            }
        }
        .searchSuggestions { suggestions }
        .onSubmit(of: .search) {
            model.queryText = composedQuery
            Task { await model.submit() }
        }
        .onChange(of: scope) { _, _ in applyScope() }
        .onChange(of: openMailbox) { _, _ in applyScope() }
        .task(id: composedQuery) {
            model.queryText = composedQuery
            await model.queryChanged()
        }
    }

    private func applyScope() {
        if scope == .mailbox, let id = openMailbox {
            model.scope = .mailbox(id)
        } else {
            scope = .all
            model.scope = .allMailboxes
        }
        Task {
            model.queryText = composedQuery
            await model.queryChanged()
        }
    }

    // MARK: Suggestions

    @ViewBuilder
    private var suggestions: some View {
        let typed = text.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty {
            suggestion(.from(typed))
            suggestion(.to(typed))
        }
        ForEach(SearchToken.presets.filter { !tokens.contains($0) }) { token in
            suggestion(token)
        }
    }

    private func suggestion(_ token: SearchToken) -> some View {
        Label(token.title, systemImage: token.systemImage)
            .searchCompletion(token)
            .accessibilityIdentifier("suggestion-\(token.queryText)")
    }

    // MARK: Results

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            if model.recentSearches.isEmpty {
                EmptyStateView(
                    title: "Search your mail", systemImage: "magnifyingglass",
                    message: "Search by word, or add filters for sender, attachments, unread and dates.")
            } else {
                recents
            }
        case .searching:
            LoadingStateView("Searching…")
        case .empty:
            ContentUnavailableView.search(text: model.queryText)
        case .failed(let failure):
            LoadFailureView(failure: failure) { Task { await model.submit() } }
        case .results:
            results
        }
    }

    private var recents: some View {
        List {
            Section("Recent searches") {
                ForEach(model.recentSearches, id: \.self) { search in
                    Button {
                        tokens = []
                        text = search
                    } label: {
                        Label(search, systemImage: "clock.arrow.circlepath")
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { model.removeRecent(search) }
                    }
                }
            }
            Button("Clear Recent Searches", role: .destructive) { model.clearRecents() }
        }
    }

    private var results: some View {
        List {
            ForEach(model.results) { email in
                NavigationLink(value: email.id) {
                    MessageRowView(email: email)
                }
                .accessibilityIdentifier("search-result-\(email.id)")
            }
            if case .pending = model.serverState {
                ProgressView("Asking the server…")
                    .frame(maxWidth: .infinity)
            } else if case .unavailable(let failure) = model.serverState {
                Text("Only saved messages are shown. \(failure.userMessage)")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
        }
        .listStyle(.plain)
    }
}
