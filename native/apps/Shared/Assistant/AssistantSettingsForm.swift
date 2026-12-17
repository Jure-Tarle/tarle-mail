import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// Assistant settings of one mailbox: on/off, model, automatic reply drafts with their reviewer, skip rules and daily
/// limit, and writing preferences. Read-only without manage rights. The list of automatic drafts follows.
struct AssistantSettingsForm: View {
    let model: AgentSettingsModel
    let open: (AgentLink) -> Void
    @State private var draft: AgentMailboxSettings?

    var body: some View {
        Group {
            switch model.loadable.state {
            case .loading:
                LoadingStateView()
            case .failed(let failure):
                ErrorStateView(message: AssistantText.failure(failure)) { Task { await model.loadable.load() } }
            case .loaded:
                if let answer = model.loadable.value {
                    form(answer)
                }
            }
        }
        .task {
            await model.loadable.load()
            await model.jobs.load()
            draft = model.loadable.value?.settings
        }
    }

    private func form(_ answer: AgentSettingsResponse) -> some View {
        let binding = Binding(get: { draft ?? answer.settings }, set: { draft = $0 })
        let locked = !answer.canManage || model.loadable.isSaving
        return Form {
            if !answer.providerConfigured {
                Section {
                    Label("No AI provider is set up on your server yet. An administrator sets it up in the web app.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(TMColor.warning)
                }
            }
            if !answer.canManage {
                Section {
                    Text("Only people who manage this mailbox can change these settings.")
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
            if let failure = model.loadable.saveFailure {
                Section {
                    Label(AssistantText.failure(failure), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(TMColor.danger)
                }
            }
            Section {
                Toggle("Assistant", isOn: binding.enabled)
                if answer.models.count > 1 {
                    Picker("Model", selection: binding.modelID) {
                        Text("Server Default").tag(String?.none)
                        ForEach(answer.models, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
                    }
                }
            }
            .disabled(locked)
            Section {
                Toggle("Draft Replies Automatically", isOn: binding.autoDraftEnabled)
                    .disabled(answer.autoReplyEnabled)
                if !answer.reviewers.isEmpty {
                    Picker("Reviewer", selection: binding.reviewerUserID) {
                        Text("None").tag(String?.none)
                        ForEach(answer.reviewers) { Text(verbatim: $0.name.isEmpty ? $0.email : $0.name).tag(Optional($0.id)) }
                    }
                }
                Stepper(value: binding.dailyLimit, in: 1...200) {
                    LabeledContent("Drafts per Day", value: binding.wrappedValue.dailyLimit.formatted())
                }
                VStack(alignment: .leading) {
                    Text("Skip Senders")
                    TextEditor(text: binding.autoDraftSkipSenders)
                        .font(.body.monospaced())
                        .frame(minHeight: 80)
                        .accessibilityLabel("Skip Senders")
                }
            } header: {
                Text("Automatic Reply Drafts")
            } footer: {
                if answer.autoReplyEnabled {
                    Text("Turn off the out-of-office reply to draft replies automatically.")
                } else {
                    Text("New mail gets a reply draft for review; nothing is sent. One rule per line: an address, @domain, * wildcards, or /regex/.")
                }
            }
            .disabled(locked)
            Section {
                TextEditor(text: binding.instructions)
                    .frame(minHeight: 100)
                    .accessibilityLabel("Writing Preferences")
            } header: {
                Text("Writing Preferences")
            } footer: {
                Text("For example: answer briefly, use first names, sign with “Best regards”.")
            }
            .disabled(locked)
            if answer.canManage {
                Section {
                    Button("Save") {
                        if let draft { Task { await model.save(draft) } }
                    }
                    .disabled(draft == nil || draft == answer.settings || model.loadable.isSaving)
                    .accessibilityIdentifier("assistant-settings-save")
                }
            }
            jobsSection
        }
        .formStyle(.grouped)
        .onChange(of: answer.settings) { _, saved in draft = saved }
    }

    @ViewBuilder
    private var jobsSection: some View {
        if let jobs = model.jobs.value, !jobs.isEmpty {
            Section("Recent Automatic Drafts") {
                ForEach(jobs) { job in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AssistantText.jobStatus(job.status))
                            if let reason = job.reason, job.status == "failed" || job.status == "skipped" {
                                Text(verbatim: reason)
                                    .font(TMTypography.timestamp)
                                    .foregroundStyle(TMColor.secondaryLabel)
                            }
                            Text(job.createdAt, format: .dateTime.day().month().hour().minute())
                                .font(TMTypography.timestamp)
                                .foregroundStyle(TMColor.secondaryLabel)
                        }
                        Spacer()
                        if job.status == "failed" {
                            Button("Retry") { Task { await model.retry(job) } }
                        } else if let draftID = job.draftID {
                            Button("Open") { open(.draft(id: draftID)) }
                        }
                    }
                }
            }
        }
    }
}

/// Texts the assistant views share.
enum AssistantText {
    static func failure(_ failure: LoadFailure) -> String {
        switch failure {
        case .offline: String(localized: "The assistant needs an internet connection.")
        case .unauthorized: String(localized: "Sign in again to use the assistant.")
        case .forbidden: String(localized: "You are not allowed to do this in this mailbox.")
        case .notFound: String(localized: "Not found.")
        case .failed(let message): message
        }
    }

    static func jobStatus(_ status: String) -> String {
        switch status {
        case "pending": String(localized: "Waiting")
        case "running": String(localized: "Writing…")
        case "completed": String(localized: "Draft ready")
        case "skipped": String(localized: "Skipped")
        case "failed": String(localized: "Failed")
        default: status
        }
    }

    static func rewriteTitle(_ action: AgentRewriteAction) -> String {
        switch action {
        case .improve: String(localized: "Improve")
        case .shorten: String(localized: "Make Shorter")
        case .expand: String(localized: "Make Longer")
        case .formal: String(localized: "More Formal")
        case .friendly: String(localized: "Friendlier")
        case .fix: String(localized: "Fix Spelling and Grammar")
        case .translate: String(localized: "Translate")
        }
    }

    static func rewriteSymbol(_ action: AgentRewriteAction) -> String {
        switch action {
        case .improve: "wand.and.stars"
        case .shorten: "arrow.down.right.and.arrow.up.left"
        case .expand: "arrow.up.left.and.arrow.down.right"
        case .formal: "briefcase"
        case .friendly: "face.smiling"
        case .fix: "checkmark.seal"
        case .translate: "character.bubble"
        }
    }

    /// Target languages for Translate, named in English for the model.
    static let languages: [(name: String, title: LocalizedStringResource)] = [
        ("English", "English"), ("German", "German"), ("Croatian", "Croatian"), ("French", "French"),
        ("Italian", "Italian"), ("Spanish", "Spanish"),
    ]
}

/// "Rewrite with AI": the actions and, for Translate, the target language. `rewrite` gets the action and language.
struct RewriteMenuContent: View {
    let rewrite: (AgentRewriteAction, String?) -> Void

    var body: some View {
        ForEach(AgentRewriteAction.allCases.filter { $0 != .translate }, id: \.self) { action in
            Button {
                rewrite(action, nil)
            } label: {
                Label(AssistantText.rewriteTitle(action), systemImage: AssistantText.rewriteSymbol(action))
            }
        }
        Menu {
            ForEach(AssistantText.languages, id: \.name) { language in
                Button(String(localized: language.title)) { rewrite(.translate, language.name) }
            }
        } label: {
            Label(AssistantText.rewriteTitle(.translate), systemImage: AssistantText.rewriteSymbol(.translate))
        }
    }
}

/// The suggestion of a rewrite, to take or drop.
struct RewriteSuggestionView: View {
    let model: RewriteModel
    let accept: (String) -> Void

    var body: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case .working(let action):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("\(AssistantText.rewriteTitle(action))…")
                Spacer()
                Button("Cancel") { model.dismiss() }
            }
            .font(TMTypography.secondary)
            .padding(10)
            .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 12))
        case .suggestion(_, let rewritten, let action):
            VStack(alignment: .leading, spacing: 8) {
                Label(AssistantText.rewriteTitle(action), systemImage: "sparkles")
                    .font(TMTypography.secondary.weight(.semibold))
                ScrollView {
                    Text(verbatim: rewritten)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                HStack {
                    Button("Replace") {
                        if let text = model.accept() { accept(text) }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("rewrite-accept")
                    Button("Discard") { model.dismiss() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(10)
            .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 12))
        case .failed(let message):
            HStack {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(TMColor.danger)
                Spacer()
                Button("OK") { model.dismiss() }
            }
            .font(TMTypography.secondary)
            .padding(10)
            .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
