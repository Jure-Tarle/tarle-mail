import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The section at the end of a conversation: the notes, and the buttons to add, edit and delete them.
struct NotesSection: View {
    @State private var model: NotesModel
    @State private var editor: NoteEditorTarget?
    @State private var deleting: ConversationNote?

    init(session: AccountSession, messageID: String) {
        _model = State(initialValue: NotesModel(session: session, messageID: messageID))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Notes", systemImage: "note.text")
                    .font(TMTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    editor = .new
                } label: {
                    Label("Add Note", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.state != .loaded)
                .accessibilityIdentifier("add-note")
            }
            content
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notes-section")
        .task { await model.load() }
        .sheet(item: $editor) { target in
            NoteEditorSheet(target: target) { text in
                switch target {
                case .new: await model.add(text: text)
                case .edit(let note): await model.update(note, text: text)
                }
            }
        }
        .confirmationDialog(
            "Delete this note?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { note in
            Button("Delete Note", role: .destructive) { Task { await model.delete(note) } }
        }
        .alert(
            "Action failed", isPresented: Binding(get: { model.actionFailure != nil }, set: { if !$0 { model.dismissActionFailure() } })
        ) {
            Button("OK") { model.dismissActionFailure() }
        } message: {
            Text(verbatim: model.actionFailure?.userMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Loading notes…")
        case .failed(.forbidden):
            Label("Your account has no access to notes.", systemImage: "lock")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 8) {
                Label(failure == .offline ? String(localized: "Notes need a connection.") : failure.userMessage, systemImage: failure == .offline ? "wifi.slash" : "exclamationmark.triangle")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                Button("Try Again") { Task { await model.load() } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        case .loaded where model.notes.isEmpty:
            Text("No notes on this conversation yet. Notes are shared with everyone who can open the mailbox.")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
        case .loaded:
            ForEach(model.notes) { note in
                NoteCard(note: note, edit: { editor = .edit(note) }, delete: { deleting = note })
            }
        }
    }
}

enum NoteEditorTarget: Identifiable {
    case new
    case edit(ConversationNote)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let note): note.id
        }
    }
}

private struct NoteCard: View {
    let note: ConversationNote
    let edit: () -> Void
    let delete: () -> Void

    /// The server's HTML goes through the same sanitizer as mail before it is shown.
    private var text: AttributedString {
        RichText.attributed(fromHTML: NotesModel.displayHTML(of: note))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: note.authorName ?? String(localized: "Someone"))
                    .font(TMTypography.secondary.weight(.semibold))
                Spacer()
                Text(verbatim: note.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(TMTypography.timestamp)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            Text(text)
                .font(TMTypography.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            if note.canEdit || note.canDelete {
                HStack(spacing: 16) {
                    if note.canEdit {
                        Button("Edit", action: edit)
                            .accessibilityIdentifier("note-edit-\(note.id)")
                    }
                    if note.canDelete {
                        Button("Delete", role: .destructive, action: delete)
                            .accessibilityIdentifier("note-delete-\(note.id)")
                    }
                }
                .font(TMTypography.secondary)
                .buttonStyle(.borderless)
            }
        }
        .padding(12)
        .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note-\(note.id)")
    }
}

private struct NoteEditorSheet: View {
    let target: NoteEditorTarget
    let save: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSaving = false
    @FocusState private var focused: Bool

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .focused($focused)
                .padding(.horizontal)
                .accessibilityLabel("Note")
                .accessibilityIdentifier("note-editor")
                .navigationTitle(isNew ? "New Note" : "Edit Note")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            isSaving = true
                            Task {
                                if await save(text) { dismiss() }
                                isSaving = false
                            }
                        }
                        .disabled(isEmpty || isSaving || text.count > NotesModel.maxLength)
                        .accessibilityIdentifier("note-save")
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            if case .edit(let note) = target {
                text = RichText.plainText(from: RichText.attributed(fromHTML: NotesModel.displayHTML(of: note)))
            }
            focused = true
        }
    }

    private var isNew: Bool {
        if case .new = target { true } else { false }
    }
}
