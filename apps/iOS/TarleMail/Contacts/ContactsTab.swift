import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The Contacts tab (plans/02 I6.6): the address book of a mailbox with search, detail, edit and block. A split
/// view on the iPad and a stack on the iPhone.
struct ContactsTab: View {
    let session: AccountSession
    @State private var model: ContactsModel
    @State private var query = ""
    @State private var selected: String?
    @State private var editor: ContactEditorTarget?

    init(session: AccountSession) {
        self.session = session
        _model = State(initialValue: ContactsModel(session: session))
    }

    var body: some View {
        NavigationSplitView {
            list
                .navigationTitle("Contacts")
        } detail: {
            if let address = selected, let contact = model.contact(address: address) {
                NavigationStack {
                    ContactDetailView(model: model, contact: contact) { selected = nil }
                }
                .id(address)
            } else {
                EmptyStateView(title: "No contact selected", systemImage: "person.crop.circle", message: "Choose a contact to see the details.")
            }
        }
        .sheet(item: $editor) { target in
            ContactEditorSheet(target: target, model: model) { selected = $0 }
        }
        .task(id: query) {
            // The list follows the typing a moment after the last letter.
            guard !query.isEmpty else {
                await model.load()
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await model.load(query: query)
        }
        .accessibilityIdentifier("contacts")
    }

    @ViewBuilder
    private var list: some View {
        Group {
            switch model.state {
            case .loading:
                LoadingStateView("Loading contacts…")
            case .failed(let failure):
                LoadFailureView(failure: failure) { Task { await model.load(query: query) } }
            case .loaded where model.contacts.isEmpty:
                if query.isEmpty {
                    EmptyStateView(
                        title: "No contacts", systemImage: "person.crop.circle",
                        message: "People you write to and hear from are saved here.",
                        action: model.canManage ? StateAction("Add Contact") { editor = .new } : nil)
                } else {
                    ContentUnavailableView.search(text: query)
                }
            case .loaded:
                List(model.contacts, id: \.email, selection: $selected) { contact in
                    ContactRow(contact: contact)
                        .tag(contact.email)
                        .accessibilityIdentifier("contact-\(contact.email)")
                }
                .listStyle(.plain)
                .refreshable { await model.load(query: query) }
            }
        }
        .searchable(text: $query, prompt: "Search Contacts")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                mailboxMenu
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editor = .new
                } label: {
                    Label("Add Contact", systemImage: "plus")
                }
                .disabled(!model.canManage)
                .accessibilityIdentifier("contact-add")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !model.canManage, model.state == .loaded, model.currentMailbox != nil {
                Label("Read only. You need full access to this mailbox to change contacts.", systemImage: "lock")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TMColor.secondaryBackground)
                    .accessibilityIdentifier("contacts-read-only")
            }
        }
    }

    @ViewBuilder
    private var mailboxMenu: some View {
        if model.mailboxes.count > 1 {
            Menu {
                Picker("Mailbox", selection: Binding(get: { model.mailboxID ?? "" }, set: { id in Task { await model.select(mailbox: id, query: query) } })) {
                    ForEach(model.mailboxes) { mailbox in
                        Text(verbatim: mailbox.displayName ?? mailbox.address).tag(mailbox.id)
                    }
                }
            } label: {
                Label("Mailbox", systemImage: "tray.2")
            }
            .accessibilityIdentifier("contacts-mailbox")
        }
    }
}

private struct ContactRow: View {
    let contact: Contact

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(name: contact.displayName, email: contact.email, size: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: contact.title)
                    .font(TMTypography.sender)
                    .lineLimit(1)
                if contact.title != contact.email {
                    Text(verbatim: contact.email)
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if contact.blocked {
                Image(systemName: "nosign")
                    .foregroundStyle(TMColor.danger)
                    .accessibilityLabel("Blocked")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Detail

struct ContactDetailView: View {
    let model: ContactsModel
    let contact: Contact
    let didDelete: () -> Void
    @Environment(ComposeCoordinator.self) private var composer
    @Environment(ToastCenter.self) private var toasts
    @State private var editor: ContactEditorTarget?
    @State private var confirmsBlock = false
    @State private var confirmsDelete = false
    @State private var isWorking = false

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    AvatarView(name: contact.displayName, email: contact.email, size: 72)
                        .accessibilityHidden(true)
                    Text(verbatim: contact.title)
                        .font(TMTypography.screenTitle)
                        .multilineTextAlignment(.center)
                    if contact.title != contact.email {
                        Text(verbatim: contact.email)
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                    }
                    if contact.blocked {
                        Label("Blocked", systemImage: "nosign")
                            .font(TMTypography.secondary.weight(.semibold))
                            .foregroundStyle(TMColor.danger)
                            .accessibilityIdentifier("contact-blocked-label")
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                Button {
                    composer.open(.mailto("mailto:" + contact.email), in: model.session)
                } label: {
                    Label("Write Message", systemImage: "square.and.pencil")
                }
                .accessibilityIdentifier("contact-write")
            }
            Section {
                if let source = contact.source {
                    LabeledContent("Added") {
                        switch source {
                        case .manual: Text("By you")
                        case .inbound: Text("From received mail")
                        case .outbound: Text("From sent mail")
                        }
                    }
                }
                if let seen = contact.lastSeenAt {
                    LabeledContent("Last contact", value: seen.formatted(date: .abbreviated, time: .omitted))
                }
                if contact.remoteContentAllowed {
                    Label("Images load from this sender", systemImage: "photo")
                }
            }
            Section {
                Button {
                    editor = .edit(contact)
                } label: {
                    Label("Edit Name", systemImage: "pencil")
                }
                .disabled(!model.canManage || contact.id == nil)
                .accessibilityIdentifier("contact-edit")
                if contact.blocked {
                    Button {
                        change(blocked: false)
                    } label: {
                        Label("Unblock", systemImage: "checkmark.circle")
                    }
                    .disabled(!model.canManage || isWorking)
                    .accessibilityIdentifier("contact-unblock")
                } else {
                    Button(role: .destructive) {
                        confirmsBlock = true
                    } label: {
                        Label("Block", systemImage: "nosign")
                    }
                    .disabled(!model.canManage || isWorking)
                    .accessibilityIdentifier("contact-block")
                }
                Button(role: .destructive) {
                    confirmsDelete = true
                } label: {
                    Label("Delete Contact", systemImage: "trash")
                }
                .disabled(!model.canManage || contact.id == nil || isWorking)
                .accessibilityIdentifier("contact-delete")
            } footer: {
                if !model.canManage {
                    Text("You need full access to this mailbox to change its contacts.")
                } else {
                    Text("Mail from a blocked contact goes straight to Trash.")
                }
            }
        }
        .navigationTitle(contact.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editor) { target in
            ContactEditorSheet(target: target, model: model) { _ in }
        }
        .confirmationDialog("Block this contact?", isPresented: $confirmsBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) { change(blocked: true) }
                .accessibilityIdentifier("contact-block-confirm")
        } message: {
            Text("Mail from \(contact.email) will go to Trash.")
        }
        .confirmationDialog("Delete this contact?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Contact", role: .destructive) {
                Task {
                    isWorking = true
                    if let failure = await model.delete(address: contact.email) {
                        toasts.show(Toast(message: failure.userMessage))
                    } else {
                        didDelete()
                    }
                    isWorking = false
                }
            }
        }
    }

    private func change(blocked: Bool) {
        Task {
            isWorking = true
            if let failure = await model.setBlocked(blocked, address: contact.email) {
                toasts.show(Toast(message: failure.userMessage))
            } else {
                toasts.show(Toast(message: blocked ? String(localized: "Contact blocked") : String(localized: "Contact unblocked")))
            }
            isWorking = false
        }
    }
}

// MARK: Editor

enum ContactEditorTarget: Identifiable {
    case new
    case edit(Contact)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let contact): contact.email
        }
    }
}

private struct ContactEditorSheet: View {
    let target: ContactEditorTarget
    let model: ContactsModel
    let didSave: (String) -> Void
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
        NavigationStack {
            Form {
                Section {
                    if isNew {
                        TextField("Email address", text: $address)
                            .keyboardType(.emailAddress)
                            .textContentType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("contact-address")
                    } else {
                        LabeledContent("Email address", value: address)
                    }
                    TextField("Name", text: $name)
                        .textContentType(.name)
                        .accessibilityIdentifier("contact-name")
                } footer: {
                    if let failure {
                        Text(verbatim: failure.userMessage).foregroundStyle(TMColor.danger)
                    }
                }
            }
            .navigationTitle(isNew ? "New Contact" : "Edit Contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("contact-save")
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            if case .edit(let contact) = target {
                address = contact.email
                name = contact.displayName ?? ""
            }
        }
    }

    private func save() {
        isSaving = true
        failure = nil
        let email = address.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            failure = await model.save(address: email, name: name, isNew: isNew)
            isSaving = false
            if failure == nil {
                dismiss()
                didSave(email)
            }
        }
    }
}
