import Charts
import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

// MARK: Overview

/// M9.4: the system area of the primary administrator, as a list of its parts.
struct SystemScreen: View {
    let workspace: AdminWorkspace

    var body: some View {
        Group {
            if workspace.system.isAvailable {
                List {
                    Section {
                        link("General", "slider.horizontal.3", "general") { GeneralScreen(workspace: workspace) }
                        link("Providers", "paperplane", "providers") { ProvidersScreen(workspace: workspace) }
                        link("Usage", "chart.bar", "usage") { UsageScreen(workspace: workspace) }
                        link("AI Usage", "sparkles", "aiUsage") { AIUsageScreen(workspace: workspace) }
                    }
                    Section {
                        link("Audit Log", "list.bullet.clipboard", "audit") { AuditScreen(workspace: workspace) }
                        link("Activity", "person.badge.clock", "activity") { ActivityScreen(workspace: workspace) }
                    }
                    Section {
                        link("Webhooks", "arrow.up.forward.app", "webhooks") { WebhooksScreen(workspace: workspace) }
                        link("Backups", "externaldrive", "backups") { BackupsScreen(workspace: workspace) }
                    }
                }
                .accessibilityIdentifier("system.list")
            } else {
                PermissionDeniedView(reason: "Only the primary administrator can open the system area.")
                    .accessibilityIdentifier("system.forbidden")
            }
        }
        .navigationTitle("System")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("system.screen")
    }

    private func link<Destination: View>(
        _ title: LocalizedStringKey, _ symbol: String, _ id: String, @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            Label(title, systemImage: symbol)
        }
        .accessibilityIdentifier("system.\(id)")
    }
}

// MARK: General

private struct GeneralScreen: View {
    let workspace: AdminWorkspace
    @State private var attachmentMb = 20
    @State private var driveText = ""
    @State private var mailboxText = ""
    @State private var sendText = ""

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.generalState, retry: { Task { await system.loadGeneral() } }) {
            Form {
                Section {
                    Stepper("Largest attachment: \(attachmentMb) MB", value: $attachmentMb, in: SystemAdminModel.maxAttachmentMb)
                        .accessibilityIdentifier("system.general.attachment")
                    limitField("Drive storage per person (GB)", $driveText, "system.general.drive", .decimalPad)
                    limitField("Mailbox storage by default (GB)", $mailboxText, "system.general.mailbox", .decimalPad)
                    limitField("Messages per mailbox and day", $sendText, "system.general.send", .numberPad)
                } header: {
                    Text("Limits")
                } footer: {
                    Text("Empty means unlimited. A mailbox can have its own limit.")
                }
                if system.problem != nil {
                    Section { AdminProblemLabel(problem: system.problem, identifier: "system.general.problem") }
                }
                Section {
                    Button("Save") { Task { await save(system) } }
                        .disabled(!valid || system.isWorking)
                        .accessibilityIdentifier("system.general.save")
                }
                Section("Only in the Web Administration") {
                    ForEach(
                        [WebOnlyAction.providerCredentials, .brandingEdit, .backupRestore, .backupDownload, .primaryTransfer, .adminAPIKeys],
                        id: \.self
                    ) { action in
                        WebOnlyButton(action: action, workspace: workspace)
                    }
                }
            }
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: ObjectIdentifier(system)) {
            if system.generalState == .idle { await system.loadGeneral() }
            seed(system.general)
        }
        .onChange(of: system.general) { _, general in seed(general) }
    }

    private func limitField(_ title: LocalizedStringKey, _ text: Binding<String>, _ id: String, _ keyboard: UIKeyboardType) -> some View {
        TextField(title, text: text, prompt: Text("Unlimited"))
            .keyboardType(keyboard)
            .accessibilityIdentifier(id)
    }

    private var valid: Bool {
        LimitField(driveText).isValid && LimitField(mailboxText).isValid && LimitField(sendText).isValid
    }

    private func seed(_ general: GeneralSettings?) {
        guard let general else { return }
        attachmentMb = general.outboundAttachmentMaxMb
        driveText = general.driveStorageLimitGb?.gigabyteText ?? ""
        mailboxText = general.defaultMailboxStorageLimitGb?.gigabyteText ?? ""
        sendText = general.defaultMailboxDailySendLimit.map(String.init) ?? ""
    }

    private func save(_ system: SystemAdminModel) async {
        func gigabytes(_ text: String) -> FieldUpdate<Double> {
            if case .value(let value) = LimitField(text) { .set(value) } else { .clear }
        }
        let send: FieldUpdate<Int> = if case .value(let value) = LimitField(sendText) { .set(Int(value)) } else { .clear }
        await system.updateGeneral(
            GeneralSettingsUpdate(
                outboundAttachmentMaxMb: attachmentMb, driveStorageLimitGb: gigabytes(driveText),
                defaultMailboxStorageLimitGb: gigabytes(mailboxText), defaultMailboxDailySendLimit: send))
    }
}

// MARK: Providers

private struct ProvidersScreen: View {
    let workspace: AdminWorkspace

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.providersState, retry: { Task { await system.loadProviders() } }) {
            Form {
                ForEach(system.providers) { provider in
                    ProviderSection(provider: provider, system: system)
                }
                Section {
                    WebOnlyButton(action: .providerCredentials, workspace: workspace)
                }
            }
            .accessibilityIdentifier("system.providers")
        }
        .navigationTitle("Providers")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: ObjectIdentifier(system)) {
            if system.providersState == .idle { await system.loadProviders() }
        }
    }
}

private struct ProviderSection: View {
    let provider: ProviderStatus
    let system: SystemAdminModel
    @State private var daily = ""
    @State private var monthly = ""

    var body: some View {
        Section {
            LabeledContent(provider.configured ? "Configured" : "Not configured") {
                Text("Today \(provider.usage.today) · This month \(provider.usage.month)")
                    .font(TMTypography.secondary)
            }
            .foregroundStyle(provider.configured ? Color.green : TMColor.secondaryLabel)
            if let summary = provider.summary {
                Text(verbatim: summary).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            }
            TextField("Per day", text: $daily, prompt: Text("No cap"))
                .keyboardType(.numberPad)
                .accessibilityIdentifier("system.provider.daily.\(provider.provider.rawValue)")
            TextField("Per month", text: $monthly, prompt: Text("No cap"))
                .keyboardType(.numberPad)
                .accessibilityIdentifier("system.provider.monthly.\(provider.provider.rawValue)")
            Button("Save Caps") { Task { await system.setProviderLimit(provider.provider, daily: Int(daily), monthly: Int(monthly)) } }
                .disabled((!daily.isEmpty && Int(daily) == nil) || (!monthly.isEmpty && Int(monthly) == nil) || system.isWorking)
                .accessibilityIdentifier("system.provider.save.\(provider.provider.rawValue)")
        } header: {
            Text(verbatim: provider.provider.title)
        }
        .onAppear(perform: seed)
        .onChange(of: provider.limit) { _, _ in seed() }
        .accessibilityIdentifier("system.provider.\(provider.provider.rawValue)")
    }

    private func seed() {
        daily = provider.limit.daily.map(String.init) ?? ""
        monthly = provider.limit.monthly.map(String.init) ?? ""
    }
}

// MARK: Usage charts

private struct FlowPoint: Identifiable {
    let date: Date
    let name: String
    let count: Int
    var id: String { "\(date.timeIntervalSince1970)-\(name)" }
}

private extension String {
    /// `YYYY-MM-DD` of the usage routes.
    var usageDay: Date? { try? Date(self, strategy: .iso8601.year().month().day()) }
}

private struct UsageScreen: View {
    let workspace: AdminWorkspace
    @State private var billingDay = 1

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.usageState, retry: { Task { await system.loadUsage() } }) {
            if let usage = system.usage {
                List {
                    flowChart(usage)
                    totals(usage)
                    forecast(usage, system)
                    meters(usage)
                }
            }
        }
        .navigationTitle("Usage")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: ObjectIdentifier(system)) {
            if system.usageState == .idle { await system.loadUsage() }
            billingDay = system.usage?.billing.day ?? 1
        }
        .accessibilityIdentifier("system.usage")
    }

    private func flowChart(_ usage: UsageOverview) -> some View {
        let names = [String(localized: "Received"), String(localized: "Sent"), String(localized: "Spam"), String(localized: "Failed")]
        let points = usage.daily.compactMap { day -> [FlowPoint]? in
            guard let date = day.date.usageDay else { return nil }
            return [
                FlowPoint(date: date, name: names[0], count: day.received),
                FlowPoint(date: date, name: names[1], count: day.sent),
                FlowPoint(date: date, name: names[2], count: day.spam),
                FlowPoint(date: date, name: names[3], count: day.failed),
            ]
        }.flatMap { $0 }
        return Section("Messages per Day") {
            Chart(points) { point in
                BarMark(x: .value("Day", point.date, unit: .day), y: .value("Messages", point.count))
                    .foregroundStyle(by: .value("Kind", point.name))
            }
            .chartForegroundStyleScale(domain: names, range: [Color.blue, Color.green, Color.orange, Color.red])
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: 7)) }
            .chartLegend(position: .bottom)
            .frame(height: 220)
            .accessibilityLabel("Messages per day over the last 30 days")
            .accessibilityIdentifier("system.usage.chart")
        }
    }

    private func totals(_ usage: UsageOverview) -> some View {
        Section("Last 30 Days") {
            LabeledContent("Received") { Text("\(usage.totals.received)").monospacedDigit() }
            LabeledContent("Sent") { Text("\(usage.totals.sent)").monospacedDigit() }
            LabeledContent("Spam") { Text("\(usage.totals.spam)").monospacedDigit() }
            LabeledContent("Failed") { Text("\(usage.totals.failed)").monospacedDigit() }
        }
    }

    private func forecast(_ usage: UsageOverview, _ system: SystemAdminModel) -> some View {
        Section {
            Text("Expected \(usage.forecast.total.formatted(.currency(code: "USD"))): \(usage.forecast.base.formatted(.currency(code: "USD"))) base, \(usage.forecast.overage.formatted(.currency(code: "USD"))) over the included amounts.")
            Stepper("Billing day: \(billingDay)", value: $billingDay, in: SystemAdminModel.billingDays)
                .accessibilityIdentifier("system.usage.billingDay")
            Button("Save Billing Day") { Task { await system.setBillingDay(billingDay) } }
                .disabled(billingDay == usage.billing.day || system.isWorking)
                .accessibilityIdentifier("system.usage.billingSave")
        } header: {
            Text("Cost This Period")
        }
    }

    private func meters(_ usage: UsageOverview) -> some View {
        Section("Included Amounts") {
            ForEach(usage.meters) { meter in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: meter.id).font(TMTypography.secondary)
                    if let figures = meter.figures {
                        if let included = figures.included, included > 0 {
                            ProgressView(value: min(1, figures.used / included))
                                .tint(figures.level == .over ? TMColor.danger : figures.level == .warn ? TMColor.warning : TMColor.accent)
                        }
                        Group {
                            if meter.unit == "bytes" {
                                Text("\(Int64(figures.used).fileSizeText) used, \(Int64(figures.projected).fileSizeText) expected")
                            } else {
                                Text("\(Int(figures.used)) used, \(Int(figures.projected)) expected")
                            }
                        }
                        .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    } else {
                        Text(verbatim: meter.reason ?? String(localized: "Not available."))
                            .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct AIUsageScreen: View {
    let workspace: AdminWorkspace

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.aiUsageState, retry: { Task { await system.loadAIUsage() } }) {
            if let usage = system.aiUsage {
                List {
                    Section("Requests per Day") {
                        Chart(usage.daily, id: \.date) { day in
                            if let date = day.date.usageDay {
                                BarMark(x: .value("Day", date, unit: .day), y: .value("Requests", day.requests))
                                    .foregroundStyle(TMColor.accent)
                            }
                        }
                        .chartXAxis { AxisMarks(values: .stride(by: .day, count: 7)) }
                        .frame(height: 180)
                        .accessibilityLabel("AI requests per day over the last 30 days")
                        .accessibilityIdentifier("system.ai.chart")
                    }
                    Section("Last 30 Days") {
                        LabeledContent("Requests") { Text(usage.totals.requests.formatted()).monospacedDigit() }
                        LabeledContent("Input tokens") { Text(usage.totals.inputTokens.formatted()).monospacedDigit() }
                        LabeledContent("Output tokens") { Text(usage.totals.outputTokens.formatted()).monospacedDigit() }
                        LabeledContent("Cost") {
                            Text((Double(usage.totals.costUsdMicros) / 1_000_000).formatted(.currency(code: "USD"))).monospacedDigit()
                        }
                    }
                    Section {
                        ForEach(usage.rows) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(verbatim: row.model)
                                    Spacer()
                                    Text((row.inputTokens ?? 0) + (row.outputTokens ?? 0), format: .number)
                                        .monospacedDigit()
                                }
                                HStack {
                                    Text(verbatim: row.source)
                                    Spacer()
                                    row.createdAt.adminDateTime
                                }
                                .font(TMTypography.secondary)
                                .foregroundStyle(TMColor.secondaryLabel)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    } header: {
                        Text("Requests")
                    } footer: {
                        HStack {
                            Button("Previous", systemImage: "chevron.left") { Task { await system.previousAIUsagePage() } }
                                .disabled(!system.hasPreviousAIUsagePage)
                                .accessibilityIdentifier("system.ai.previous")
                            Spacer()
                            Text("Page \(usage.page) of \(usage.totalPages)").monospacedDigit()
                            Spacer()
                            Button("Next", systemImage: "chevron.right") { Task { await system.nextAIUsagePage() } }
                                .labelStyle(.titleAndIcon)
                                .disabled(!system.hasNextAIUsagePage)
                                .accessibilityIdentifier("system.ai.next")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .navigationTitle("AI Usage")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: ObjectIdentifier(system)) {
            if system.aiUsageState == .idle { await system.loadAIUsage() }
        }
        .accessibilityIdentifier("system.aiUsage")
    }
}

// MARK: Logs

/// A row of the audit log or the activity log, in the one shape the filterable list shows.
private struct LogRow: Identifiable, Hashable {
    let id: String
    let date: Date
    let action: String
    let actor: String
    let target: String
}

/// The audit log and the activity log: a list, newest first, with a search for a person and a filter sheet.
private struct LogScreen: View {
    let title: LocalizedStringKey
    let rows: [LogRow]
    let state: AdminLoadState
    let hasMore: Bool
    let isLoadingMore: Bool
    let identifier: String
    let reload: @MainActor () -> Void
    let loadMore: @MainActor () -> Void
    @State private var query = ""
    @State private var kind = Kind.all
    @State private var isFiltering = false

    enum Kind: Hashable { case all, login, logout }

    var body: some View {
        AdminStateView(state: state, retry: reload) {
            List {
                Section {
                    ForEach(filtered) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(verbatim: row.action.hasSuffix("logout") ? String(localized: "Signed out") : String(localized: "Signed in"))
                                    .fontWeight(.medium)
                                Spacer()
                                row.date.adminDateTime
                                    .font(TMTypography.secondary)
                                    .foregroundStyle(TMColor.secondaryLabel)
                            }
                            Text(verbatim: row.actor)
                            if !row.target.isEmpty, row.target != "—" {
                                Text(verbatim: row.target).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                } footer: {
                    Text("\(filtered.count) of \(rows.count) entries")
                }
                if hasMore {
                    Section {
                        Button("Load 100 More", action: loadMore)
                            .disabled(isLoadingMore)
                            .accessibilityIdentifier("\(identifier).more")
                        if isLoadingMore { ProgressView() }
                    }
                }
            }
            .accessibilityIdentifier("\(identifier).list")
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Person or address")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Filter", systemImage: kind == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") {
                    isFiltering = true
                }
                .accessibilityIdentifier("\(identifier).filter")
            }
        }
        .sheet(isPresented: $isFiltering) {
            NavigationStack {
                Form {
                    Picker("Action", selection: $kind) {
                        Text("All").tag(Kind.all)
                        Text("Sign-ins").tag(Kind.login)
                        Text("Sign-outs").tag(Kind.logout)
                    }
                    .pickerStyle(.inline)
                    .accessibilityIdentifier("\(identifier).kind")
                }
                .navigationTitle("Filter")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { isFiltering = false } }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private var filtered: [LogRow] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            switch kind {
            case .all: true
            case .login: !row.action.hasSuffix("logout")
            case .logout: row.action.hasSuffix("logout")
            }
        }
        .filter { needle.isEmpty || $0.actor.localizedStandardContains(needle) || $0.target.localizedStandardContains(needle) }
    }
}

private struct AuditScreen: View {
    let workspace: AdminWorkspace

    var body: some View {
        let system = workspace.system
        LogScreen(
            title: "Audit Log",
            rows: system.audit.entries.map {
                LogRow(id: $0.id, date: $0.createdAt, action: $0.action, actor: $0.actorEmail ?? "—", target: $0.targetEmail ?? "—")
            },
            state: system.audit.state, hasMore: system.audit.hasMore, isLoadingMore: system.audit.isLoadingMore,
            identifier: "system.audit", reload: { Task { await system.loadAudit() } }, loadMore: { Task { await system.loadMoreAudit() } }
        )
        .task(id: ObjectIdentifier(system)) {
            if system.audit.state == .idle { await system.loadAudit() }
        }
    }
}

private struct ActivityScreen: View {
    let workspace: AdminWorkspace

    var body: some View {
        let system = workspace.system
        LogScreen(
            title: "Activity",
            rows: system.activity.entries.map {
                LogRow(id: $0.id, date: $0.createdAt, action: $0.action, actor: $0.actorEmail ?? "—", target: "")
            },
            state: system.activity.state, hasMore: system.activity.hasMore, isLoadingMore: system.activity.isLoadingMore,
            identifier: "system.activity", reload: { Task { await system.loadActivity() } },
            loadMore: { Task { await system.loadMoreActivity() } }
        )
        .task(id: ObjectIdentifier(system)) {
            if system.activity.state == .idle { await system.loadActivity() }
        }
    }
}

// MARK: Backups

private struct BackupsScreen: View {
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
                            Text("No backups yet.").foregroundStyle(TMColor.secondaryLabel)
                        }
                        ForEach(overview.backups) { backup in
                            BackupRow(backup: backup)
                                .swipeActions(edge: .trailing) {
                                    if backup.status != .queued, backup.status != .running {
                                        Button("Delete…", systemImage: "trash", role: .destructive) { pendingDelete = backup }
                                            .accessibilityIdentifier("system.backup.delete.\(backup.id)")
                                    }
                                }
                        }
                    } footer: {
                        Text("A running backup cannot be deleted.")
                    }
                    Section("Only in the Web Administration") {
                        WebOnlyButton(action: .backupRestore, workspace: workspace)
                        WebOnlyButton(action: .backupDownload, workspace: workspace)
                    }
                }
                .accessibilityIdentifier("system.backups")
            }
        }
        .navigationTitle("Backups")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Create Backup", systemImage: "externaldrive.badge.plus") { Task { await system.createBackup() } }
                    .disabled(system.isWorking || system.backups?.configuration.configured == false)
                    .accessibilityIdentifier("system.backup.create")
            }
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

    var body: some View {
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
        .accessibilityElement(children: .combine)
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
