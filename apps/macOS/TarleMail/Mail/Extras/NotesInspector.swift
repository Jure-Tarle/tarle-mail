import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// The notes of the open conversation in the inspector of the reader (plans/01 M6.4, ⌥⌘I): list, add, edit, delete.
/// Notes are shared with everyone who can open the mailbox.
struct NotesInspector: View {
    @State private var model: NotesModel
    @State private var editor: NoteEditorTarget?
    @State private var deleting: ConversationNote?

    init(session: AccountSession, messageID: String) {
        _model = State(initialValue: NotesModel(session: session, messageID: messageID))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Notes", systemImage: "note.text")
                    .font(TMTypography.sectionTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Add Note", systemImage: "plus") { editor = .new }
                    .labelStyle(.iconOnly)
                    .help("Add a note to this conversation")
                    .disabled(model.state != .loaded)
                    .accessibilityIdentifier("notes.add")
            }
            .padding(12)
            Divider()
            content
        }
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
                .accessibilityIdentifier("notes.confirmDelete")
        }
        .alert(
            "The note could not be saved", isPresented: Binding(get: { model.actionFailure != nil }, set: { if !$0 { model.dismissActionFailure() } })
        ) {
            Button("OK", role: .cancel) { model.dismissActionFailure() }
        } message: {
            Text(verbatim: model.actionFailure?.message ?? "")
        }
        .accessibilityIdentifier("notes")
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            LoadingStateView("Loading notes…")
        case .failed(.forbidden):
            PermissionDeniedView(reason: "Your account has no access to notes.")
        case .failed(.offline):
            EmptyStateView(
                title: "You are offline", systemImage: "wifi.slash", message: "Notes need a connection.",
                action: StateAction("Try Again") { Task { await model.load() } })
        case .failed(let failure):
            ErrorStateView(message: failure.message) { Task { await model.load() } }
        case .loaded where model.notes.isEmpty:
            EmptyStateView(
                title: "No notes yet", systemImage: "note.text",
                message: "Notes on this conversation are shared with everyone who can open the mailbox.",
                action: StateAction("Add Note") { editor = .new })
        case .loaded:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.notes) { note in
                        NoteCard(note: note, edit: { editor = .edit(note) }, delete: { deleting = note })
                    }
                }
                .padding(12)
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
            // The server's HTML goes through the same sanitizer as mail before it is shown.
            Text(RichText.attributed(fromHTML: NotesModel.displayHTML(of: note)))
                .font(TMTypography.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if note.canEdit || note.canDelete {
                HStack(spacing: 14) {
                    if note.canEdit {
                        Button("Edit", action: edit)
                            .accessibilityIdentifier("note.edit.\(note.id)")
                    }
                    if note.canDelete {
                        Button("Delete", role: .destructive, action: delete)
                            .accessibilityIdentifier("note.delete.\(note.id)")
                    }
                }
                .font(TMTypography.secondary)
                .buttonStyle(.link)
            }
        }
        .padding(10)
        .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note.\(note.id)")
    }
}

private struct NoteEditorSheet: View {
    let target: NoteEditorTarget
    let save: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSaving = false
    @FocusState private var focused: Bool

    private var isNew: Bool {
        if case .new = target { true } else { false }
    }

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New Note" : "Edit Note")
                .font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .focused($focused)
                .frame(minHeight: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(TMColor.separator))
                .accessibilityLabel("Note")
                .accessibilityIdentifier("note.editor")
            HStack {
                if text.count > NotesModel.maxLength {
                    Text("A note can have \(NotesModel.maxLength) characters at most.")
                        .font(.footnote)
                        .foregroundStyle(TMColor.danger)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    isSaving = true
                    Task {
                        if await save(text) { dismiss() }
                        isSaving = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isEmpty || isSaving || text.count > NotesModel.maxLength)
                .accessibilityIdentifier("note.save")
            }
        }
        .padding(16)
        .frame(width: 420)
        .onAppear {
            if case .edit(let note) = target {
                text = RichText.plain(from: RichText.attributed(fromHTML: NotesModel.displayHTML(of: note)))
            }
            focused = true
        }
    }
}
