import AppKit
import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI

/// Sharing of one item (plans/01 M8.4): people with their role, adding by address with suggestions, and the public
/// link with its notice that it never expires.
struct SharingSheet: View {
    let model: SharingModel
    let onDone: () -> Void
    @State private var email = ""
    @State private var role = DriveShareRole.view

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: model.item.symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Share “\(model.item.name)”")
                    .font(TMTypography.sectionTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            switch model.state {
            case .loading:
                LoadingStateView("Loading sharing…")
                    .frame(height: 200)
            case .notOwner:
                EmptyStateView(
                    title: "Only the owner can share", systemImage: "lock",
                    message: "This item belongs to someone else, or it is an email attachment.")
                    .frame(height: 200)
            case .offline:
                ErrorStateView(message: LoadFailure.offline.message) { Task { await model.load() } }
                    .frame(height: 200)
            case .failed(let failure):
                ErrorStateView(message: failure.message) { Task { await model.load() } }
                    .frame(height: 200)
            case .loaded:
                people
                Divider()
                link
            }
            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("sharing.done")
            }
        }
        .padding(20)
        .frame(width: 440)
        .task { await model.load() }
        .accessibilityIdentifier("sharing.sheet")
    }

    // MARK: People

    private var people: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("People")
                .font(.subheadline.weight(.semibold))
            if model.shares.isEmpty {
                Text("Not shared with anyone yet.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            } else {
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
                            .foregroundStyle(TMColor.secondaryLabel)
                        Button("Remove", systemImage: "minus.circle") { Task { await model.remove(share) } }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .disabled(model.isWorking)
                            .help("Stop sharing with \(share.name)")
                            .accessibilityIdentifier("sharing.remove.\(share.email)")
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sharing.person.\(share.email)")
                }
            }
            addRow
            if !model.suggestions.isEmpty {
                suggestions
            }
            if let problem = model.problem {
                Label(problemText(problem), systemImage: "exclamationmark.triangle")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.danger)
                    .accessibilityIdentifier("sharing.problem")
            }
        }
    }

    private var addRow: some View {
        HStack {
            TextField("Add people by email", text: $email)
                .textContentType(.emailAddress)
                .onSubmit(add)
                .onChange(of: email) { _, text in Task { await model.searchContacts(text) } }
                .accessibilityIdentifier("sharing.email")
            Picker("Access", selection: $role) {
                Text(DriveShareRole.view.title).tag(DriveShareRole.view)
                Text(DriveShareRole.edit.title).tag(DriveShareRole.edit)
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("sharing.role")
            Button("Add", action: add)
                .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty || model.isWorking)
                .accessibilityIdentifier("sharing.add")
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.suggestions.prefix(5), id: \.email) { contact in
                Button {
                    email = contact.email
                    Task { await model.searchContacts("") }
                } label: {
                    HStack {
                        Text(verbatim: contact.displayName ?? contact.email)
                        Text(verbatim: contact.email)
                            .foregroundStyle(TMColor.secondaryLabel)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sharing.suggestion.\(contact.email)")
            }
        }
        .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 6))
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
        case .failed(let failure): failure.message
        }
    }

    // MARK: Public link

    private var link: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(
                "Anyone with the link can open this",
                isOn: Binding(get: { model.isLinkEnabled }, set: { enabled in Task { await model.setLink(enabled: enabled) } })
            )
            .disabled(model.isWorking)
            .accessibilityIdentifier("sharing.linkToggle")
            if model.isLinkEnabled, let url = model.linkURL {
                HStack {
                    Text(url.absoluteString)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("sharing.linkURL")
                    Spacer(minLength: 0)
                    Button("Copy Link", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                    .labelStyle(.iconOnly)
                    .help("Copy Link")
                    .accessibilityIdentifier("sharing.copyLink")
                    ShareLink(item: url) {
                        Label("Share Link", systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly)
                    }
                    .help("Share Link")
                    .accessibilityIdentifier("sharing.shareLink")
                }
            }
            if model.linkNeverExpires {
                Label {
                    Text("This link never expires. Anyone who has it can open the item until you turn the link off.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(TMColor.warning)
                }
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TMColor.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("sharing.neverExpires")
            }
        }
    }
}

extension DriveShareRole {
    var title: LocalizedStringResource {
        switch self {
        case .view: "Can view"
        case .edit: "Can edit"
        }
    }
}
