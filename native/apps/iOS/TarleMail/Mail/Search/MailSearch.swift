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

extension View {
    /// The search of the mail list (plans/02 I4.3), in the list itself like Notes or Settings: a search field under the
    /// navigation bar with tokens, a scope bar (all mailboxes or the open one), local matches at once, the server's
    /// after Return and recent searches. The matches become the rows of `list`, so swipes, Select and the edit bar
    /// work on them like on the list itself.
    func mailSearch(session: AccountSession, selection: MailSelection, list: MessageListModel) -> some View {
        MailSearchHost(session: session, selection: selection, list: list) { self }
    }
}

private struct MailSearchHost<Content: View>: View {
    let session: AccountSession
    let selection: MailSelection
    let list: MessageListModel
    @ViewBuilder let content: Content
    @Environment(AppRouter.self) private var router
    @State private var model: SearchModel
    @State private var text = ""
    @State private var tokens: [SearchToken] = []
    @State private var scope: ScopeChoice = .all
    @FocusState private var isFocused: Bool

    init(session: AccountSession, selection: MailSelection, list: MessageListModel, @ViewBuilder content: () -> Content) {
        self.session = session
        self.selection = selection
        self.list = list
        self.content = content()
        _model = State(
            initialValue: SearchModel(
                session: session, recents: DefaultsRecentSearchStore(key: "tm.recentSearches.\(session.id.rawValue)")))
    }

    /// The open folder, when it is one the search can be limited to.
    private var openMailbox: String? {
        if case .mailbox(let id) = selection { return id }
        return nil
    }

    /// The whole query: the tokens as syntax, then the typed text.
    private var composedQuery: String {
        (tokens.map(\.queryText) + [text]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    var body: some View {
        MailSearchSwitch(model: model, list: list, hasQuery: !composedQuery.isEmpty, text: $text, tokens: $tokens) {
            content
        }
        .searchable(
            text: $text, tokens: $tokens, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search"
        ) { token in
            Label(token.title, systemImage: token.systemImage)
        }
        .searchFocused($isFocused)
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
        .onChange(of: router.searchRequests) { _, _ in isFocused = true }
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
}

/// Shows the list, or while a search is active its recents and states. Its results are shown by the list itself,
/// with the matches as its rows. `isSearching` is only set below `.searchable`, so this is a view of its own.
private struct MailSearchSwitch<Content: View>: View {
    let model: SearchModel
    let list: MessageListModel
    let hasQuery: Bool
    @Binding var text: String
    @Binding var tokens: [SearchToken]
    @ViewBuilder let content: Content
    @Environment(\.isSearching) private var isSearching

    private var isActive: Bool { isSearching || hasQuery }

    /// The matches the list shows; nil while no results are in (the list shows the selection again).
    private var shownResults: [EmailSummary]? {
        guard isActive, case .results = model.state else { return nil }
        return model.results
    }

    var body: some View {
        Group {
            if isActive, shownResults == nil {
                search
            } else {
                content
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if shownResults != nil { serverNote }
                    }
            }
        }
        .task(id: shownResults) {
            await list.showSearchResults(shownResults)
        }
    }

    @ViewBuilder
    private var search: some View {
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
            // Shown by the list; this only appears for the moment before it has taken the results.
            LoadingStateView("Searching…")
        }
    }

    /// The server's half of the search, under the matches while it runs or when it failed.
    @ViewBuilder
    private var serverNote: some View {
        switch model.serverState {
        case .pending:
            ProgressView("Asking the server…")
                .frame(maxWidth: .infinity)
                .padding(8)
                .background(.bar)
        case .unavailable(let failure):
            Text("Only saved messages are shown. \(failure.userMessage)")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.bar)
        default:
            EmptyView()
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
}
