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

// MARK: Webhooks tab

struct WebhooksTab: View {
    let workspace: AdminWorkspace

    var body: some View {
        @Bindable var workspace = workspace
        let system = workspace.system
        AdminStateView(state: system.webhooksState, retry: { Task { await system.loadWebhooks() } }) {
            if system.webhooks.isEmpty {
                EmptyStateView(
                    title: "No webhooks", systemImage: "arrow.up.forward.app",
                    message: "A webhook tells another service when mail arrives, leaves or fails.",
                    action: StateAction("New Webhook…") { workspace.webhookEditor = .new })
            } else {
                List(system.webhooks, selection: $workspace.selectedWebhookID) { hook in
                    WebhookRow(hook: hook).tag(hook.id)
                }
                .accessibilityIdentifier("system.webhooks")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button("New Webhook…", systemImage: "plus") {
                    system.clearProblem()
                    workspace.webhookEditor = .new
                }
                .accessibilityIdentifier("system.webhook.new")
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .task(id: ObjectIdentifier(system)) {
            if system.webhooksState == .idle { await system.loadWebhooks() }
        }
        .sheet(item: $workspace.webhookEditor) { target in
            WebhookEditorSheet(workspace: workspace, target: target)
        }
        .sheet(
            isPresented: Binding(
                get: { system.revealedSecret != nil && workspace.webhookEditor == nil }, set: { if !$0 { system.dismissSecret() } })
        ) {
            if let secret = system.revealedSecret { SecretSheet(workspace: workspace, secret: secret) }
        }
    }
}

private struct WebhookRow: View {
    let hook: Webhook

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: hook.url).lineLimit(1).truncationMode(.middle)
                if !hook.enabled { Text("Off").font(.caption).foregroundStyle(.secondary) }
            }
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
        .accessibilityIdentifier("system.webhook.\(hook.id)")
    }
}

/// Create or change a webhook.
struct WebhookEditorSheet: View {
    let workspace: AdminWorkspace
    let target: WebhookEditorTarget
    @State private var url = ""
    @State private var details = ""
    @State private var events: Set<WebhookEvent> = [.messageInbound]
    @State private var attempts = 5
    @State private var enabled = true

    var body: some View {
        let system = workspace.system
        AdminSheet(title: target == .new ? "New Webhook" : "Edit Webhook", width: 480) {
            Form {
                TextField("URL", text: $url, prompt: Text("https://example.com/hook"))
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("webhook.url")
                TextField("Description", text: $details, prompt: Text("Optional"))
                    .accessibilityIdentifier("webhook.description")
                Section("Events (1 to 3)") {
                    ForEach(WebhookEvent.allCases, id: \.self) { event in
                        Toggle(
                            event.title,
                            isOn: Binding(
                                get: { events.contains(event) },
                                set: { if $0 { events.insert(event) } else { events.remove(event) } }))
                            .accessibilityIdentifier("webhook.event.\(event.rawValue)")
                    }
                }
                Stepper("Attempts: \(attempts)", value: $attempts, in: SystemAdminModel.webhookAttempts)
                    .accessibilityIdentifier("webhook.attempts")
                if target != .new { Toggle("Enabled", isOn: $enabled) }
            }
            .formStyle(.columns)
            AdminProblemLabel(problem: system.problem, identifier: "webhook.problem")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { workspace.webhookEditor = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("webhook.cancel")
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(url.isEmpty || events.isEmpty || system.isWorking)
                    .accessibilityIdentifier("webhook.save")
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
        if saved { workspace.webhookEditor = nil }
    }
}

/// The signing secret of a new or rotated webhook. The server shows it once; closing this sheet forgets it.
struct SecretSheet: View {
    let workspace: AdminWorkspace
    let secret: SystemAdminModel.RevealedSecret

    var body: some View {
        AdminSheet(title: "Signing Secret") {
            Label("Copy the secret now. It is shown only once and cannot be looked up later.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(TMColor.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("webhook.secret.warning")
            if let url = secret.url {
                Text(verbatim: url).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            }
            Text(verbatim: secret.secret)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityIdentifier("webhook.secret.value")
            HStack {
                CopyButton(text: secret.secret, title: "Copy Secret", identifier: "webhook.secret.copy", isSecret: true)
                Spacer()
                Button("Done") { workspace.system.dismissSecret() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("webhook.secret.done")
            }
        }
        .interactiveDismissDisabled()
    }
}

// MARK: Deliveries (detail column)

struct WebhookDeliveriesView: View {
    let workspace: AdminWorkspace
    @State private var pendingDelete: Webhook?
    @State private var pendingRotate: Webhook?

    var body: some View {
        let system = workspace.system
        Group {
            if let id = workspace.selectedWebhookID, let hook = system.webhooks.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 0) {
                    header(hook, system)
                    Divider()
                    AdminStateView(state: system.deliveriesState, retry: { Task { await system.loadDeliveries(of: hook) } }) {
                        if system.deliveries.isEmpty {
                            EmptyStateView(title: "No deliveries yet", systemImage: "tray", message: "Send a test to see one here.")
                        } else {
                            List(system.deliveries) { delivery in
                                DeliveryRow(delivery: delivery, hook: hook, system: system)
                            }
                            .accessibilityIdentifier("system.deliveries")
                        }
                    }
                }
                .task(id: id) { await system.loadDeliveries(of: hook) }
            } else {
                EmptyStateView(title: "No webhook selected", systemImage: "arrow.up.forward.app", message: "Select a webhook to see its deliveries.")
            }
        }
        .confirmationDialog(
            "Delete the webhook “\(pendingDelete?.url ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible
        ) {
            Button("Delete Webhook", role: .destructive) {
                if let hook = pendingDelete {
                    Task {
                        if await system.deleteWebhook(hook) { workspace.selectedWebhookID = nil }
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
    }

    private func header(_ hook: Webhook, _ system: SystemAdminModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: hook.url).font(TMTypography.sectionTitle).textSelection(.enabled).lineLimit(2)
            HStack {
                Button("Send Test", systemImage: "paperplane") {
                    Task {
                        if await system.test(hook) != nil { await system.loadDeliveries(of: hook) }
                    }
                }
                .disabled(system.isWorking)
                .accessibilityIdentifier("system.webhook.test")
                Button("Edit…", systemImage: "pencil") { workspace.webhookEditor = .edit(hook) }
                    .accessibilityIdentifier("system.webhook.edit")
                Button("Rotate Secret…", systemImage: "key.radiowaves.forward") { pendingRotate = hook }
                    .accessibilityIdentifier("system.webhook.rotate")
                Button("Delete…", systemImage: "trash", role: .destructive) { pendingDelete = hook }
                    .accessibilityIdentifier("system.webhook.delete")
            }
            .labelStyle(.titleAndIcon)
            .controlSize(.small)
            if let test = system.lastTest {
                Label("Test result: \(test.status.rawValue)", systemImage: "info.circle")
                    .font(TMTypography.secondary)
                    .accessibilityIdentifier("system.webhook.testResult")
            }
        }
        .padding(12)
    }
}

private struct DeliveryRow: View {
    let delivery: WebhookDelivery
    let hook: Webhook
    let system: SystemAdminModel

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Circle().fill(delivery.status.color).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(delivery.status.title).fontWeight(.medium)
                    Text(verbatim: delivery.eventType).foregroundStyle(.secondary)
                }
                Text("Attempt \(delivery.attempts) of \(delivery.maxAttempts)")
                    .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                if let error = delivery.error {
                    Text(verbatim: error).font(TMTypography.secondary).foregroundStyle(TMColor.danger)
                }
                delivery.createdAt.adminDateTime.font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            }
            Spacer()
            if delivery.status != .delivered {
                Button("Retry", systemImage: "arrow.clockwise") { Task { await system.retry(delivery, of: hook) } }
                    .disabled(system.isWorking)
                    .accessibilityIdentifier("system.delivery.retry.\(delivery.id)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("system.delivery.\(delivery.id)")
    }
}

// MARK: Backups

struct BackupsTab: View {
    let workspace: AdminWorkspace
    @State private var pendingDelete: Backup?

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.backupsState, retry: { Task { await system.loadBackups() } }) {
            if let overview = system.backups {
                List {
                    if !overview.configuration.configured {
                        Label("Backups are not set up on the server yet.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(TMColor.warning)
                    }
                    Section {
                        if overview.backups.isEmpty {
                            Text("No backups yet.").foregroundStyle(.secondary)
                        }
                        ForEach(overview.backups) { backup in
                            BackupRow(backup: backup) { pendingDelete = backup }
                        }
                    }
                    Section("Only in the Web Administration") {
                        WebOnlyButton(action: .backupRestore, workspace: workspace)
                        WebOnlyButton(action: .backupDownload, workspace: workspace)
                    }
                }
                .accessibilityIdentifier("system.backups")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button("Create Backup", systemImage: "externaldrive.badge.plus") { Task { await system.createBackup() } }
                    .disabled(system.isWorking || system.backups?.configuration.configured == false)
                    .accessibilityIdentifier("system.backup.create")
                if system.isWorking { ProgressView().controlSize(.small) }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .task(id: ObjectIdentifier(system)) {
            if system.backupsState == .idle { await system.loadBackups() }
        }
        .confirmationDialog(
            "Delete the backup of \(pendingDelete?.createdAt.formatted(date: .abbreviated, time: .shortened) ?? "")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible
        ) {
            Button("Delete Backup", role: .destructive) {
                if let backup = pendingDelete { Task { await system.deleteBackup(backup) } }
                pendingDelete = nil
            }
            .accessibilityIdentifier("system.backup.delete.confirm")
        } message: {
            Text("A deleted backup cannot be restored from.")
        }
        .adminProblemAlert(system.problem) { system.clearProblem() }
    }
}

private struct BackupRow: View {
    let backup: Backup
    let onDelete: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                backup.createdAt.adminDateTime.fontWeight(.medium)
                HStack(spacing: 8) {
                    Text(backup.trigger == .manual ? "Manual" : "Scheduled")
                    Text(statusText)
                    if let size = backup.size { Text(Int64(size).fileSizeText) }
                }
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
                if let error = backup.error {
                    Text(verbatim: error).font(TMTypography.secondary).foregroundStyle(TMColor.danger)
                }
            }
            Spacer()
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(backup.status == .queued || backup.status == .running)
                .help(backup.status == .queued || backup.status == .running ? Text("A running backup cannot be deleted.") : Text("Delete this backup"))
                .accessibilityIdentifier("system.backup.delete.\(backup.id)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("system.backup.\(backup.id)")
    }

    private var statusText: LocalizedStringKey {
        switch backup.status {
        case .queued: "Queued"
        case .running: "Running"
        case .completed: "Completed"
        case .failed: "Failed"
        }
    }
}
