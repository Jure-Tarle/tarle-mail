import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The detail column while Contacts is open: who the selected contact is, and the actions on them.
struct ContactDetailView: View {
    let workspace: ContactsWorkspace

    var body: some View {
        Group {
            if let item = workspace.selectedItem {
                details(of: item)
            } else if workspace.selectedIDs.count > 1 {
                EmptyStateView(title: "\(workspace.selectedIDs.count) contacts selected", systemImage: "person.2")
            } else {
                EmptyStateView(title: "No contact selected", systemImage: "person.crop.circle", message: "Choose a contact to see the details.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("contacts.detail")
    }

    private func details(of item: ContactItem) -> some View {
        let contact = item.contact
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 8) {
                    AvatarView(name: contact.displayName, email: contact.email, size: 72)
                        .accessibilityHidden(true)
                    Text(verbatim: contact.title)
                        .font(TMTypography.screenTitle)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.center)
                    if contact.title != contact.email {
                        Text(verbatim: contact.email)
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                            .textSelection(.enabled)
                    }
                    if contact.blocked {
                        Label("Blocked", systemImage: "nosign")
                            .font(TMTypography.secondary.weight(.semibold))
                            .foregroundStyle(TMColor.danger)
                            .accessibilityIdentifier("contacts.blockedLabel")
                    }
                }
                .frame(maxWidth: .infinity)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    if let source = contact.source {
                        line("Added", Text(ContactsPresentation.sourceTitle(source)))
                    }
                    if let seen = contact.lastSeenAt {
                        line("Last contact", Text(seen, format: .dateTime.day().month(.abbreviated).year()))
                    }
                    if contact.remoteContentAllowed {
                        line("Images", Text("Load from this sender"))
                    }
                }
                ContactActions(workspace: workspace, item: item)
            }
            .padding(16)
        }
    }

    private func line(_ title: LocalizedStringKey, _ value: Text) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(TMColor.secondaryLabel)
                .gridColumnAlignment(.trailing)
            value
        }
        .font(.callout)
    }
}

private struct ContactActions: View {
    let workspace: ContactsWorkspace
    let item: ContactItem
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Write Message", systemImage: "square.and.pencil") {
                    openWindow(value: ComposeRequest.writing(to: item.email, accountID: workspace.model.session.id.rawValue))
                }
                .disabled(item.isBlocked)
                .accessibilityIdentifier("contacts.detail.write")
                Button("Edit Name…", systemImage: "pencil") { workspace.editor = .edit(item) }
                    .disabled(!workspace.model.canManage || !item.isStored)
                    .accessibilityIdentifier("contacts.detail.edit")
            }
            HStack {
                if item.isBlocked {
                    Button("Unblock", systemImage: "checkmark.circle") { Task { await workspace.setBlocked(false, [item]) } }
                        .disabled(!workspace.model.canManage)
                        .accessibilityIdentifier("contacts.detail.unblock")
                } else {
                    Button("Block…", systemImage: "nosign") { workspace.pendingBlock = [item] }
                        .disabled(!workspace.model.canManage)
                        .accessibilityIdentifier("contacts.detail.block")
                }
                Button("Delete…", systemImage: "trash", role: .destructive) { workspace.pendingDelete = [item] }
                    .disabled(!workspace.model.canManage || !item.isStored)
                    .accessibilityIdentifier("contacts.detail.delete")
            }
            Text(workspace.model.canManage
                ? "Mail from a blocked contact goes straight to Trash." : "You need full access to this mailbox to change its contacts.")
                .font(.footnote)
                .foregroundStyle(TMColor.secondaryLabel)
        }
    }
}

/// "New Contact" and "Edit Contact": the name of an existing contact, the address and the name of a new one.
struct ContactEditorSheet: View {
    let workspace: ContactsWorkspace
    let target: ContactsWorkspace.EditorTarget
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var isSaving = false
    @State private var failure: LoadFailure?

    private var isNew: Bool {
        if case .new = target { true } else { false }
    }

    private var canSave: Bool {
        !isSaving && name.count <= 100 && (isNew ? address.contains("@") && address.count >= 3 : !name.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New Contact" : "Edit Contact")
                .font(.headline)
            Form {
                if isNew {
                    TextField("Email address", text: $address)
                        .textContentType(.emailAddress)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("contacts.editor.address")
                } else {
                    LabeledContent("Email address", value: address)
                }
                TextField("Name", text: $name)
                    .textContentType(.name)
                    .accessibilityIdentifier("contacts.editor.name")
            }
            .formStyle(.columns)
            if let failure {
                Text(verbatim: failure.message)
                    .font(.footnote)
                    .foregroundStyle(TMColor.danger)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .accessibilityIdentifier("contacts.editor.save")
            }
        }
        .padding(16)
        .frame(width: 380)
        .onAppear {
            if case .edit(let item) = target {
                address = item.email
                name = item.contact.displayName ?? ""
            }
        }
    }

    private func save() {
        isSaving = true
        failure = nil
        let email = address.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            failure = await workspace.save(address: email, name: name, isNew: isNew)
            isSaving = false
            if failure == nil {
                workspace.selectedIDs = [email.lowercased()]
                dismiss()
            }
        }
    }
}
