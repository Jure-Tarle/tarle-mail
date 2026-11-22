import SwiftUI
import TMDesign
import TMFeatures
import TMMailContent
import TMServerAPI

/// The message templates (`mail:extras`): create, edit and delete. The composer inserts them from its menu.
struct TemplatesView: View {
    let session: AccountSession
    @State private var model: Loadable<[MessageTemplate]>
    @State private var editor: TemplateEditorTarget?
    @State private var deleting: MessageTemplate?

    init(session: AccountSession) {
        self.session = session
        _model = State(initialValue: Loadable { try await session.services.api.mailExtras.templates() })
    }

    /// New templates belong to the primary mailbox and use its address as the sender.
    private var home: MeProfileMailbox? {
        session.profile?.mailboxes.first { $0.isPrimary } ?? session.profile?.mailboxes.first
    }

    var body: some View {
        LoadablePane(model: model) { templates in
            if templates.isEmpty {
                EmptyStateView(
                    title: "No templates", systemImage: "doc.text", message: "Save text you write often and insert it from the composer.",
                    action: home == nil ? nil : StateAction("Add Template") { editor = .new })
            } else {
                List {
                    ForEach(templates) { template in
                        Button {
                            editor = .edit(template)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: template.subject ?? String(localized: "Untitled"))
                                Text(verbatim: Self.preview(of: template))
                                    .font(TMTypography.secondary)
                                    .foregroundStyle(TMColor.secondaryLabel)
                                    .lineLimit(2)
                            }
                        }
                        .foregroundStyle(TMColor.primaryLabel)
                        .swipeActions {
                            Button("Delete", role: .destructive) { deleting = template }
                        }
                        .accessibilityActions { Button("Delete") { deleting = template } }
                        .accessibilityIdentifier("template-row-\(template.id)")
                    }
                }
            }
        }
        .navigationTitle("Templates")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editor = .new
                } label: {
                    Label("Add Template", systemImage: "plus")
                }
                .disabled(home == nil || model.state != .loaded)
                .accessibilityIdentifier("template-add")
            }
        }
        .sheet(item: $editor) { target in
            TemplateEditorSheet(target: target) { title, html in
                let text = RichText.plainText(from: RichText.attributed(fromHTML: html))
                return await model.save {
                    switch target {
                    case .new:
                        guard let home else { throw LoadFailure.forbidden }
                        _ = try await session.services.api.mailExtras.createTemplate(
                            NewTemplate(mailboxID: home.id, from: home.address, title: title, html: html, text: text))
                    case .edit(let template):
                        _ = try await session.services.api.mailExtras.updateTemplate(
                            id: template.id, TemplateUpdate(title: title, html: html, text: text))
                    }
                    return try await session.services.api.mailExtras.templates()
                }
            }
        }
        .confirmationDialog(
            "Delete this template?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { template in
            Button("Delete Template", role: .destructive) {
                Task {
                    await model.save {
                        try await session.services.api.mailExtras.deleteTemplate(id: template.id)
                        return try await session.services.api.mailExtras.templates()
                    }
                }
            }
        }
    }

    private static func preview(of template: MessageTemplate) -> String {
        if let text = template.textBody, !text.isEmpty { return text }
        return RichText.plainText(from: RichText.attributed(fromHTML: HTMLSanitizer.sanitize(template.htmlBody ?? "").html))
    }
}

enum TemplateEditorTarget: Identifiable {
    case new
    case edit(MessageTemplate)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let template): template.id
        }
    }
}

private struct TemplateEditorSheet: View {
    let target: TemplateEditorTarget
    /// Saves the title and the sanitized HTML; returns whether it worked.
    let save: (String, String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var html: String
    @State private var isSaving = false

    init(target: TemplateEditorTarget, save: @escaping (String, String) async -> Bool) {
        self.target = target
        self.save = save
        switch target {
        case .new:
            _title = State(initialValue: "")
            _html = State(initialValue: "")
        case .edit(let template):
            _title = State(initialValue: template.subject ?? "")
            let stored = template.htmlBody ?? ""
            _html = State(initialValue: stored.isEmpty ? Self.html(fromPlain: template.textBody ?? "") : stored)
        }
    }

    private var canSave: Bool {
        !isSaving && !title.trimmingCharacters(in: .whitespaces).isEmpty && !html.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Title") {
                    TextField("Title", text: $title)
                        .accessibilityIdentifier("template-title")
                }
                Section("Text") {
                    RichHTMLEditor(html: $html)
                        .frame(minHeight: 200)
                        .accessibilityLabel("Template text")
                        .accessibilityIdentifier("template-body")
                }
            }
            .navigationTitle(isNew ? "New Template" : "Edit Template")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        isSaving = true
                        Task {
                            let ok = await save(title.trimmingCharacters(in: .whitespaces), html)
                            isSaving = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("template-save")
                }
            }
        }
        .presentationDetents([.large])
    }

    private var isNew: Bool {
        if case .new = target { true } else { false }
    }

    private static func html(fromPlain text: String) -> String {
        let escaped = text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
        return "<p>" + escaped.replacing("\n", with: "<br>") + "</p>"
    }
}
