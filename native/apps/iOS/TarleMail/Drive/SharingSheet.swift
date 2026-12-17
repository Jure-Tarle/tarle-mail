import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI
import UIKit

/// Sharing of one item (plans/02 I8.4): people with their role, adding by address with suggestions, and the public
/// link with Copy Link, the share sheet and the notice that it never expires.
struct SharingSheet: View {
    let model: SharingModel
    let onDone: () -> Void
    @State private var email = ""
    @State private var role = DriveShareRole.view
    @FocusState private var isEmailFocused: Bool

    var body: some View {
        NavigationStack {
            Group {
                switch model.state {
                case .loading:
                    LoadingStateView("Loading sharing…")
                case .notOwner:
                    EmptyStateView(
                        title: "Only the owner can share", systemImage: "lock",
                        message: "This item belongs to someone else, or it is an email attachment.")
                case .offline:
                    ErrorStateView(message: LoadFailure.offline.userMessage) { Task { await model.load() } }
                case .failed(let failure):
                    ErrorStateView(message: failure.userMessage) { Task { await model.load() } }
                case .loaded:
                    form
                }
            }
            .navigationTitle("Share “\(model.item.name)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("sharing-done")
                }
            }
        }
        .task { await model.load() }
        .presentationDetents([.large])
        .accessibilityIdentifier("sharing-sheet")
    }

    private var form: some View {
        Form {
            peopleSection
            addSection
            linkSection
        }
    }

    // MARK: People

    private var peopleSection: some View {
        Section("People") {
            if model.shares.isEmpty {
                Text("Not shared with anyone yet.")
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            ForEach(model.shares) { share in
                HStack {
                    VStack(alignment: .leading) {
                        Text(verbatim: share.name)
                        Text(verbatim: share.email)
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                    }
                    Spacer()
                    Text(share.role.title)
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("sharing-person-\(share.email)")
                .swipeActions {
                    Button("Remove", systemImage: "person.badge.minus", role: .destructive) { Task { await model.remove(share) } }
                }
                .accessibilityAction(named: Text("Stop sharing with \(share.name)")) { Task { await model.remove(share) } }
            }
        }
    }

    private var addSection: some View {
        Section {
            TextField("Add people by email", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isEmailFocused)
                .onSubmit(add)
                .onChange(of: email) { _, text in Task { await model.searchContacts(text) } }
                .accessibilityIdentifier("sharing-email")
            ForEach(model.suggestions.prefix(5), id: \.email) { contact in
                Button {
                    email = contact.email
                    Task { await model.searchContacts("") }
                } label: {
                    VStack(alignment: .leading) {
                        Text(verbatim: contact.title)
                        if contact.title != contact.email {
                            Text(verbatim: contact.email)
                                .font(TMTypography.secondary)
                                .foregroundStyle(TMColor.secondaryLabel)
                        }
                    }
                }
                .foregroundStyle(TMColor.primaryLabel)
                .accessibilityIdentifier("sharing-suggestion-\(contact.email)")
            }
            Picker("Access", selection: $role) {
                Text(DriveShareRole.view.title).tag(DriveShareRole.view)
                Text(DriveShareRole.edit.title).tag(DriveShareRole.edit)
            }
            .accessibilityIdentifier("sharing-role")
            Button("Add", action: add)
                .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty || model.isWorking)
                .accessibilityIdentifier("sharing-add")
            if let problem = model.problem {
                Label(problemText(problem), systemImage: "exclamationmark.triangle")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.danger)
                    .accessibilityIdentifier("sharing-problem")
            }
        }
    }

    private func add() {
        let address = email
        Task {
            if await model.add(email: address, role: role) {
                email = ""
                await model.searchContacts("")
            }
        }
    }

    private func problemText(_ problem: SharingModel.Problem) -> String {
        switch problem {
        case .invalidEmail: String(localized: "Enter a complete email address.")
        case .rejected(let message): message
        case .failed(let failure): failure.userMessage
        }
    }

    // MARK: Public link

    private var linkSection: some View {
        Section {
            Toggle(
                "Anyone with the link can open this",
                isOn: Binding(get: { model.isLinkEnabled }, set: { enabled in Task { await model.setLink(enabled: enabled) } })
            )
            .disabled(model.isWorking)
            .accessibilityIdentifier("sharing-link-toggle")
            if model.isLinkEnabled, let url = model.linkURL {
                Text(url.absoluteString)
                    .font(.callout.monospaced())
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("sharing-link-url")
                HStack {
                    Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = url }
                        .accessibilityIdentifier("sharing-copy-link")
                    Spacer()
                    ShareLink(item: url) {
                        Label("Share Link", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("sharing-share-link")
                }
                .buttonStyle(.borderless)
            }
            if model.linkNeverExpires {
                Label {
                    Text("This link never expires. Anyone who has it can open the item until you turn the link off.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(TMColor.warning)
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("sharing-never-expires")
            }
        } header: {
            Text("Public Link")
        }
    }
}
