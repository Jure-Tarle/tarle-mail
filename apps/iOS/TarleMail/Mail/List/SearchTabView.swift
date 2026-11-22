import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// The Search tab (plans/02 I4.3, minimal here): a query field, local matches at once, the server's after Return.
/// Tokens, scopes and suggestions come with I4.
struct SearchTabView: View {
    let session: AccountSession
    @State private var model: SearchModel

    init(session: AccountSession) {
        self.session = session
        _model = State(
            initialValue: SearchModel(
                session: session, recents: DefaultsRecentSearchStore(key: "tm.recentSearches.\(session.id.rawValue)")))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            content
                .navigationTitle("Search")
                .navigationDestination(for: String.self) { id in
                    ConversationView(session: session, emailID: id)
                }
        }
        .searchable(text: $model.queryText, prompt: "Search mail")
        .onSubmit(of: .search) {
            Task { await model.submit() }
        }
        .task(id: model.queryText) {
            await model.queryChanged()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            if model.recentSearches.isEmpty {
                EmptyStateView(
                    title: "Search your mail", systemImage: "magnifyingglass",
                    message: "Search by word, or use from:, to:, has:attachment and is:unread.")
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
                        model.queryText = search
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
