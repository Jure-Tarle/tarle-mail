import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

extension WebhookEvent {
    var title: LocalizedStringKey {
        switch self {
        case .messageInbound: "Message received"
        case .messageOutbound: "Message sent"
        case .messageFailed: "Message failed"
        }
    }
}

extension WebhookDeliveryStatus {
    var title: LocalizedStringKey {
        switch self {
        case .pending: "Pending"
        case .delivered: "Delivered"
        case .failed: "Failed"
        case .retrying: "Retrying"
        case .exhausted: "Gave up"
        }
    }

    var color: Color {
        switch self {
        case .delivered: .green
        case .failed, .exhausted: TMColor.danger
        case .pending, .retrying: TMColor.warning
        }
    }
}

// MARK: List

struct WebhooksScreen: View {
    let workspace: AdminWorkspace

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.webhooksState, retry: { Task { await system.loadWebhooks() } }) {
            if system.webhooks.isEmpty {
                EmptyStateView(
                    title: "No webhooks", systemImage: "arrow.up.forward.app",
                    message: "A webhook tells another service when mail arrives, leaves or fails.",
                    action: StateAction("New Webhook…") { workspace.webhookEditor = .new })
            } else {
                List(system.webhooks) { hook in
                    NavigationLink(value: AdminRoute.webhook(hook.id)) {
                        WebhookRow(hook: hook)
                    }
                    .accessibilityIdentifier("system.webhook.\(hook.id)")
                }
                .accessibilityIdentifier("system.webhooks")
            }
        }
        .navigationTitle("Webhooks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Webhook", systemImage: "plus") {
                    system.clearProblem()
                    workspace.webhookEditor = .new
                }
                .accessibilityIdentifier("system.webhook.new")
            }
        }
        .task(id: ObjectIdentifier(system)) {
            if system.webhooksState == .idle { await system.loadWebhooks() }
        }
        .refreshable { await system.loadWebhooks() }
    }
}

private struct WebhookRow: View {
    let hook: Webhook

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: hook.url).lineLimit(2).truncationMode(.middle)
            if !hook.enabled { Text("Off").font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel) }
            if let description = hook.description, !description.isEmpty {
                Text(verbatim: description).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            }
            if let stats = hook.stats {
                Text("\(stats.delivered) of \(stats.total) delivered, \(stats.failing) failing")
                    .font(TMTypography.secondary)
                    .foregroundStyle(stats.failing > 0 ? TMColor.warning : TMColor.secondaryLabel)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Editor and secret

/// Create or change a webhook.
struct WebhookEditorSheet: View {
    let workspace: AdminWorkspace
    let target: WebhookEditorTarget
    let close: () -> Void
    @State private var url = ""
    @State private var details = ""
    @State private var events: Set<WebhookEvent> = [.messageInbound]
    @State private var attempts = 5
    @State private var enabled = true

    var body: some View {
        let system = workspace.system
        NavigationStack {
            Form {
                Section {
                    TextField("URL", text: $url, prompt: Text("https://example.com/hook"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("webhook.url")
                    TextField("Description", text: $details, prompt: Text("Optional"))
                        .accessibilityIdentifier("webhook.description")
                }
                Section("Events (1 to 3)") {
                    ForEach(WebhookEvent.allCases, id: \.self) { event in
                        Toggle(
                            event.title,
                            isOn: Binding(
                                get: { events.contains(event) },
                                set: { if $0 { events.insert(event) } else { events.remove(event) } })
                        )
                        .accessibilityIdentifier("webhook.event.\(event.rawValue)")
                    }
                }
                Section {
                    Stepper("Attempts: \(attempts)", value: $attempts, in: SystemAdminModel.webhookAttempts)
                        .accessibilityIdentifier("webhook.attempts")
                    if target != .new { Toggle("Enabled", isOn: $enabled) }
                }
                if system.problem != nil {
                    Section { AdminProblemLabel(problem: system.problem, identifier: "webhook.problem") }
                }
            }
            .navigationTitle(target == .new ? "New Webhook" : "Edit Webhook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: close)
                        .accessibilityIdentifier("webhook.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(url.isEmpty || events.isEmpty || system.isWorking)
                        .accessibilityIdentifier("webhook.save")
                }
            }
        }
        .onAppear {
            system.clearProblem()
            if case .edit(let hook) = target {
                url = hook.url
                details = hook.description ?? ""
                events = Set(hook.events)
                attempts = hook.maxAttempts
                enabled = hook.enabled
            }
        }
    }

    private func save() async {
        let system = workspace.system
        let chosen = WebhookEvent.allCases.filter(events.contains)
        let saved: Bool
        switch target {
        case .new:
            saved = await system.createWebhook(url: url, events: chosen, description: details, maxAttempts: attempts)
        case .edit(let hook):
            let text = details.trimmingCharacters(in: .whitespacesAndNewlines)
            saved = await system.updateWebhook(
                hook,
                WebhookUpdate(
                    url: url.trimmingCharacters(in: .whitespacesAndNewlines), description: text.isEmpty ? .clear : .set(text), events: chosen,
                    enabled: enabled, maxAttempts: attempts))
        }
        if saved { close() }
    }
}

/// The signing secret of a new or rotated webhook. The server shows it once; closing this sheet forgets it.
struct SecretSheet: View {
    let workspace: AdminWorkspace
    let secret: SystemAdminModel.RevealedSecret

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Copy the secret now. It is shown only once and cannot be looked up later.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(TMColor.warning)
                        .accessibilityIdentifier("webhook.secret.warning")
                }
                Section {
                    if let url = secret.url {
                        Text(verbatim: url).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    }
                    Text(verbatim: secret.secret)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("webhook.secret.value")
                    CopyButton(text: secret.secret, title: "Copy Secret", identifier: "webhook.secret.copy", isSecret: true)
                }
                Section {
                    Button("Done") { workspace.system.dismissSecret() }
                        .accessibilityIdentifier("webhook.secret.done")
                }
            }
            .navigationTitle("Signing Secret")
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled()
    }
}

// MARK: Detail

/// One webhook: its actions and its deliveries.
struct WebhookDetailScreen: View {
    let workspace: AdminWorkspace
    let id: String
    @State private var pendingDelete: Webhook?
    @State private var pendingRotate: Webhook?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let system = workspace.system
        Group {
            if let hook = system.webhooks.first(where: { $0.id == id }) {
                List {
                    Section {
                        Text(verbatim: hook.url).textSelection(.enabled)
                        Button("Send Test", systemImage: "paperplane") {
                            Task {
                                if await system.test(hook) != nil { await system.loadDeliveries(of: hook) }
                            }
                        }
                        .disabled(system.isWorking)
                        .accessibilityIdentifier("system.webhook.test")
                        if let test = system.lastTest {
                            Label("Test result: \(test.status.rawValue)", systemImage: "info.circle")
                                .font(TMTypography.secondary)
                                .accessibilityIdentifier("system.webhook.testResult")
                        }
                        Button("Edit…", systemImage: "pencil") {
                            system.clearProblem()
                            workspace.webhookEditor = .edit(hook)
                        }
                        .accessibilityIdentifier("system.webhook.edit")
                        Button("Rotate Secret…", systemImage: "key.radiowaves.forward") { pendingRotate = hook }
                            .accessibilityIdentifier("system.webhook.rotate")
                        Button("Delete…", systemImage: "trash", role: .destructive) { pendingDelete = hook }
                            .accessibilityIdentifier("system.webhook.delete")
                    }
                    Section("Deliveries") {
                        switch system.deliveriesState {
                        case .idle, .loading:
                            ProgressView()
                        case .failed(let failure):
                            AdminProblemLabel(problem: failure)
                        case .loaded:
                            if system.deliveries.isEmpty {
                                Text("No deliveries yet. Send a test to see one here.").foregroundStyle(TMColor.secondaryLabel)
                            }
                            ForEach(system.deliveries) { delivery in
                                DeliveryRow(delivery: delivery, hook: hook, system: system)
                            }
                        }
                    }
                }
                .task(id: id) { await system.loadDeliveries(of: hook) }
            } else {
                EmptyStateView(title: "No webhook selected", systemImage: "arrow.up.forward.app", message: "This webhook does not exist any more.")
            }
        }
        .navigationTitle("Webhook")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Delete the webhook “\(pendingDelete?.url ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible
        ) {
            Button("Delete Webhook", role: .destructive) {
                if let hook = pendingDelete {
                    Task {
                        if await system.deleteWebhook(hook) { dismiss() }
                    }
                }
                pendingDelete = nil
            }
            .accessibilityIdentifier("system.webhook.delete.confirm")
        } message: {
            Text("The service at this address stops getting events.")
        }
        .confirmationDialog(
            "Issue a new secret for “\(pendingRotate?.url ?? "")”?",
            isPresented: Binding(get: { pendingRotate != nil }, set: { if !$0 { pendingRotate = nil } }), titleVisibility: .visible
        ) {
            Button("Rotate Secret", role: .destructive) {
                if let hook = pendingRotate { Task { await system.rotateSecret(of: hook) } }
                pendingRotate = nil
            }
            .accessibilityIdentifier("system.webhook.rotate.confirm")
        } message: {
            Text("The old secret stops working at once. Update the receiving service with the new one.")
        }
        .adminProblemAlert(system.problem, suppressed: workspace.webhookEditor != nil) { system.clearProblem() }
        .accessibilityIdentifier("system.webhook.screen")
    }
}

private struct DeliveryRow: View {
    let delivery: WebhookDelivery
    let hook: Webhook
    let system: SystemAdminModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle().fill(delivery.status.color).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(delivery.status.title).fontWeight(.medium)
                Text(verbatim: delivery.eventType).foregroundStyle(TMColor.secondaryLabel)
            }
            Text("Attempt \(delivery.attempts) of \(delivery.maxAttempts)")
                .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            if let error = delivery.error {
                Text(verbatim: error).font(TMTypography.secondary).foregroundStyle(TMColor.danger)
            }
            delivery.createdAt.adminDateTime.font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            if delivery.status != .delivered {
                Button("Retry", systemImage: "arrow.clockwise") { Task { await system.retry(delivery, of: hook) } }
                    .disabled(system.isWorking)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("system.delivery.retry.\(delivery.id)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("system.delivery.\(delivery.id)")
    }
}
