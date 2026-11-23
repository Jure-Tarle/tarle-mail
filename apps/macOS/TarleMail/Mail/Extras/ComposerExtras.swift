import SwiftUI
import TMDesign
import TMFeatures
import TMMailContent
import TMServerAPI

/// "Insert Template" in the composer (plans/01 M6.3): the templates of the account, loaded once when the composer opens.
/// Managing them is in Settings › Compose.
struct TemplatesMenu: View {
    @State private var model: TemplatesModel
    let onInsert: (MessageTemplate) -> Void
    @Environment(\.openSettings) private var openSettings

    init(session: AccountSession, onInsert: @escaping (MessageTemplate) -> Void) {
        _model = State(initialValue: TemplatesModel(session: session))
        self.onInsert = onInsert
    }

    var body: some View {
        Menu {
            switch model.loadable.state {
            case .loading:
                Text("Loading templates…")
            case .failed(let failure):
                Text(verbatim: failure.message)
                Button("Try Again") { Task { await model.loadable.load() } }
            case .loaded:
                let templates = model.loadable.value ?? []
                if templates.isEmpty {
                    Text("No templates yet")
                    Button("Open Settings…") { openSettings() }
                } else {
                    ForEach(templates) { template in
                        Button(template.subject ?? String(localized: "Untitled")) { onInsert(template) }
                            .accessibilityIdentifier("composer.template.\(template.id)")
                    }
                }
            }
        } label: {
            Label("Templates", systemImage: "doc.text")
        }
        .help("Insert a saved template")
        .task { await model.loadable.load() }
        .accessibilityIdentifier("composer.templates")
    }
}

/// "Remind If No Reply" in the composer: a reminder that comes due when nobody answered in time. It is armed once the
/// message was sent, or goes with the scheduled send.
struct FollowUpMenu: View {
    @Binding var days: Int?

    var body: some View {
        Menu {
            Picker("Remind If No Reply", selection: $days) {
                Text("Off").tag(Int?.none)
                ForEach(FollowUpChoice.allCases) { choice in
                    Text(choice.title).tag(Int?.some(choice.rawValue))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Remind If No Reply", systemImage: days == nil ? "bell" : "bell.fill")
        }
        .help(days == nil ? Text("Get a reminder if nobody replies") : Text("A reminder is set"))
        .accessibilityIdentifier("composer.followUp")
    }
}

extension MessageTemplate {
    /// The template as it goes into the editor: sanitized HTML, or the plain text when the template has no HTML.
    var insertedText: AttributedString {
        if let html = htmlBody, !html.isEmpty { return RichText.attributed(fromHTML: HTMLSanitizer.sanitize(html).html) }
        return AttributedString(textBody ?? "")
    }
}
