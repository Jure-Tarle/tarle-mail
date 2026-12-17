import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// The second column while the search field has text: the parsed tokens as chips, then the matches in the same rows as
/// the message list (plans/01 M4.3).
struct SearchResultsView: View {
    @Bindable var model: MailWindowModel
    let search: SearchModel
    @AppStorage("list.previewLines") private var previewLines = 2

    var body: some View {
        VStack(spacing: 0) {
            chips
            content
        }
        .accessibilityIdentifier("searchResults")
    }

    @ViewBuilder
    private var chips: some View {
        let chips = SearchChips.chips(for: search.query)
        if !chips.isEmpty {
            FlowLayout(spacing: 6) {
                ForEach(chips) { SearchChipView(chip: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("search.chips")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch search.state {
        case .idle:
            EmptyStateView(title: "Search", systemImage: "magnifyingglass", message: "Type words, or from:, to:, subject:, has:attachment, is:unread.")
        case .searching:
            LoadingStateView("Searching…")
        case .empty:
            EmptyStateView(title: "No results", systemImage: "magnifyingglass", message: "Nothing matches this search.")
        case .failed(let failure):
            ErrorStateView(message: failure.message) { Task { await search.submit() } }
        case .results:
            results
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            serverStatus
            List(selection: $model.searchSelection) {
                ForEach(search.results) { email in
                    MessageRowView(email: email, showsRecipient: false, previewLines: previewLines)
                        .tag(email.id)
                }
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder
    private var serverStatus: some View {
        switch search.serverState {
        case .pending:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Searching the server…")
                    .font(.footnote)
                    .foregroundStyle(TMColor.secondaryLabel)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        case .unavailable(let failure):
            OfflineBanner(detail: LocalizedStringKey(failure == .offline ? "Showing matches saved on this Mac." : "The server could not be searched."))
        case .notAsked, .done:
            EmptyView()
        }
    }
}

private struct SearchChipView: View {
    let chip: SearchChip

    var body: some View {
        Label {
            Text(verbatim: chip.title)
                .strikethrough(chip.isExcluded)
        } icon: {
            Image(systemName: chip.isExcluded ? "minus.circle" : chip.systemImage)
        }
        .labelStyle(.titleAndIcon)
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .foregroundStyle(chip.kind == .invalid ? TMColor.warning : Color.primary)
        .background(TMColor.accent.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chip.isExcluded ? Text("Not \(chip.title)") : Text(verbatim: chip.title))
        .accessibilityIdentifier("search.chip.\(chip.id)")
    }
}
