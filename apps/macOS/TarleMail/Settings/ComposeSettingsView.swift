import SwiftUI
import TMDesign
import TMFeatures
import TMMailContent
import TMServerAPI

/// Settings › Compose (plans/01 M6.7, M6.3): the undo delay and open tracking of the account, the format of a new
/// message on this Mac, and the templates.
struct ComposeSettingsView: View {
    let session: AccountSession
    @AppStorage(LocalPreference.composeFormatKey) private var format = ComposeFormatSetting.rich

    var body: some View {
        Form {
            if session.features.settings {
                SendingSection(session: session)
            }
            Section {
                Picker("Default format", selection: $format) {
                    ForEach(ComposeFormatSetting.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .accessibilityIdentifier("settings.composeFormat")
            } header: {
                Text("Format")
            } footer: {
                Text("A new message starts in this format. This stays on this Mac.")
            }
            if session.features.extras {
                TemplatesSection(session: session)
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings.compose")
    }
}

private struct SendingSection: View {
    @State private var model: ComposeSettingsModel

    init(session: AccountSession) {
        _model = State(initialValue: ComposeSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { settings in
            Section {
                Picker(
                    "Undo send",
                    selection: Binding(get: { settings.undoSendSeconds }, set: { seconds in Task { await model.setUndoSend(seconds: seconds) } })
                ) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                }
                .accessibilityIdentifier("settings.undoDelay")
                Toggle(
                    "Track opens by default",
                    isOn: Binding(get: { settings.trackOpensDefault }, set: { enabled in Task { await model.setTrackOpensDefault(enabled) } })
                )
                .accessibilityIdentifier("settings.trackOpens")
            } header: {
                Text("Sending")
            } footer: {
                Text("A sent message waits for the undo delay, so you can still take it back. Tracking adds a small image to the messages you send and tells you when it was loaded.")
            }
        }
    }
}

// MARK: Templates

private enum TemplateEditorTarget: Identifiable {
    case new
    case edit(MessageTemplate)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let template): template.id
        }
    }
}

/// The message templates: create, edit and delete. The composer inserts them from its menu.
private struct TemplatesSection: View {
    @State private var model: TemplatesModel
    @State private var editor: TemplateEditorTarget?
    @State private var deleting: MessageTemplate?

    init(session: AccountSession) {
        _model = State(initialValue: TemplatesModel(session: session))
    }

    var body: some View {
        Section {
            LoadablePane(model: model.loadable) { templates in
                if templates.isEmpty {
                    Text("No templates yet. Save text you write often and insert it from the composer.")
                        .font(.footnote)
                        .foregroundStyle(TMColor.secondaryLabel)
                        .accessibilityIdentifier("settings.templates.empty")
                }
                ForEach(templates) { template in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: template.subject ?? String(localized: "Untitled"))
                            Text(verbatim: Self.preview(of: template))
                                .font(.footnote)
                                .foregroundStyle(TMColor.secondaryLabel)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("Edit…") { editor = .edit(template) }
                            .accessibilityIdentifier("settings.template.edit.\(template.id)")
                        Button("Delete…", role: .destructive) { deleting = template }
                            .accessibilityIdentifier("settings.template.delete.\(template.id)")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("settings.template.\(template.id)")
                }
            }
            HStack {
                Spacer()
                Button("Add Template…", systemImage: "plus") { editor = .new }
                    .disabled(model.home == nil || model.loadable.state != .loaded)
                    .accessibilityIdentifier("settings.template.add")
            }
        } header: {
            Text("Templates")
        }
        .sheet(item: $editor) { target in
            TemplateEditorSheet(target: target) { title, html in
                let text = RichText.plain(from: RichText.attributed(fromHTML: html))
                switch target {
                case .new: return await model.create(title: title, html: html, text: text)
                case .edit(let template): return await model.update(template, title: title, html: html, text: text)
                }
            }
        }
        .confirmationDialog(
            "Delete this template?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { template in
            Button("Delete Template", role: .destructive) { Task { await model.delete(template) } }
                .accessibilityIdentifier("settings.template.confirmDelete")
        }
    }

    private static func preview(of template: MessageTemplate) -> String {
        if let text = template.textBody, !text.isEmpty { return text }
        return RichText.plain(from: RichText.attributed(fromHTML: HTMLSanitizer.sanitize(template.htmlBody ?? "").html))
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

    private var isNew: Bool {
        if case .new = target { true } else { false }
    }

    private var canSave: Bool {
        !isSaving && !title.trimmingCharacters(in: .whitespaces).isEmpty && !html.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New Template" : "Edit Template")
                .font(.headline)
            TextField("Title", text: $title)
                .accessibilityIdentifier("settings.template.title")
            RichHTMLEditor(html: $html)
                .frame(minHeight: 200)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(TMColor.separator))
                .accessibilityLabel("Template text")
                .accessibilityIdentifier("settings.template.body")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    isSaving = true
                    Task {
                        let ok = await save(title.trimmingCharacters(in: .whitespaces), html)
                        isSaving = false
                        if ok { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
                .accessibilityIdentifier("settings.template.save")
            }
        }
        .padding(16)
        .frame(width: 480)
    }

    private static func html(fromPlain text: String) -> String {
        "<p>" + RichText.escape(text).replacing("\n", with: "<br>") + "</p>"
    }
}
