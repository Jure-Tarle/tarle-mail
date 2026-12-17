import Charts
import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

// MARK: Column

/// M9.4: the system area of the primary administrator. A picker at the top chooses the part.
struct SystemColumn: View {
    let workspace: AdminWorkspace

    var body: some View {
        @Bindable var workspace = workspace
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $workspace.systemTab) {
                    ForEach(AdminWorkspace.SystemTab.allCases) { tab in Text(tab.title).tag(tab) }
                }
                .frame(maxWidth: 260)
                .accessibilityIdentifier("system.tab")
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if workspace.system.isAvailable {
                tab
            } else {
                PermissionDeniedView(reason: "Only the primary administrator can open the system area.")
                    .accessibilityIdentifier("system.forbidden")
            }
        }
        .adminProblemAlert(workspace.system.problem, suppressed: workspace.webhookEditor != nil) { workspace.system.clearProblem() }
        .accessibilityIdentifier("system.column")
    }

    @ViewBuilder
    private var tab: some View {
        switch workspace.systemTab {
        case .general: GeneralTab(workspace: workspace)
        case .providers: ProvidersTab(workspace: workspace)
        case .usage: UsageTab(workspace: workspace)
        case .aiUsage: AIUsageTab(workspace: workspace)
        case .audit: AuditTab(workspace: workspace)
        case .activity: ActivityTab(workspace: workspace)
        case .webhooks: WebhooksTab(workspace: workspace)
        case .backups: BackupsTab(workspace: workspace)
        }
    }
}

/// The detail column of the system area: the deliveries of a selected webhook.
struct SystemDetail: View {
    let workspace: AdminWorkspace

    var body: some View {
        if workspace.systemTab == .webhooks {
            WebhookDeliveriesView(workspace: workspace)
        } else {
            EmptyStateView(title: "Nothing selected", systemImage: "gearshape.2", message: "Webhooks show their deliveries here.")
        }
    }
}

// MARK: General

private struct GeneralTab: View {
    let workspace: AdminWorkspace
    @State private var attachmentMb = 20
    @State private var driveText = ""
    @State private var mailboxText = ""
    @State private var sendText = ""

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.generalState, retry: { Task { await system.loadGeneral() } }) {
            Form {
                Section("Limits") {
                    Stepper("Largest attachment: \(attachmentMb) MB", value: $attachmentMb, in: SystemAdminModel.maxAttachmentMb)
                        .accessibilityIdentifier("system.general.attachment")
                    limitField("Drive storage per person (GB)", $driveText, "system.general.drive")
                    limitField("Mailbox storage by default (GB)", $mailboxText, "system.general.mailbox")
                    limitField("Messages per mailbox and day", $sendText, "system.general.send")
                    Text("Empty means unlimited. A mailbox can have its own limit.")
                        .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    AdminProblemLabel(problem: system.problem, identifier: "system.general.problem")
                    HStack {
                        Spacer()
                        Button("Save") { Task { await save(system) } }
                            .disabled(!valid || system.isWorking)
                            .accessibilityIdentifier("system.general.save")
                    }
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
            .formStyle(.grouped)
        }
        .task(id: ObjectIdentifier(system)) {
            if system.generalState == .idle { await system.loadGeneral() }
            seed(system.general)
        }
        .onChange(of: system.general) { _, general in seed(general) }
    }

    private func limitField(_ title: LocalizedStringKey, _ text: Binding<String>, _ id: String) -> some View {
        TextField(title, text: text, prompt: Text("Unlimited"))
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

private struct ProvidersTab: View {
    let workspace: AdminWorkspace

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.providersState, retry: { Task { await system.loadProviders() } }) {
            List {
                ForEach(system.providers) { provider in
                    ProviderRow(provider: provider, system: system)
                }
                Section {
                    WebOnlyButton(action: .providerCredentials, workspace: workspace)
                }
            }
            .accessibilityIdentifier("system.providers")
        }
        .task(id: ObjectIdentifier(system)) {
            if system.providersState == .idle { await system.loadProviders() }
        }
    }
}

private struct ProviderRow: View {
    let provider: ProviderStatus
    let system: SystemAdminModel
    @State private var daily = ""
    @State private var monthly = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(provider.provider.title).fontWeight(.medium)
                Text(provider.configured ? "Configured" : "Not configured")
                    .font(TMTypography.secondary)
                    .foregroundStyle(provider.configured ? Color.green : TMColor.secondaryLabel)
                Spacer()
                Text("Today \(provider.usage.today) · This month \(provider.usage.month)")
                    .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            }
            if let summary = provider.summary {
                Text(verbatim: summary).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            }
            HStack {
                TextField("Per day", text: $daily, prompt: Text("No cap"))
                    .frame(maxWidth: 130)
                    .accessibilityIdentifier("system.provider.daily.\(provider.provider.rawValue)")
                TextField("Per month", text: $monthly, prompt: Text("No cap"))
                    .frame(maxWidth: 130)
                    .accessibilityIdentifier("system.provider.monthly.\(provider.provider.rawValue)")
                Button("Save Caps") { Task { await system.setProviderLimit(provider.provider, daily: Int(daily), monthly: Int(monthly)) } }
                    .disabled((!daily.isEmpty && Int(daily) == nil) || (!monthly.isEmpty && Int(monthly) == nil) || system.isWorking)
                    .accessibilityIdentifier("system.provider.save.\(provider.provider.rawValue)")
            }
        }
        .padding(.vertical, 4)
        .onAppear(perform: seed)
        .onChange(of: provider.limit) { _, _ in seed() }
        .accessibilityElement(children: .contain)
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

private struct UsageTab: View {
    let workspace: AdminWorkspace
    @State private var billingDay = 1

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.usageState, retry: { Task { await system.loadUsage() } }) {
            if let usage = system.usage {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        flowChart(usage)
                        totals(usage)
                        forecast(usage, system)
                        meters(usage)
                    }
                    .padding(16)
                }
            }
        }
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
        return VStack(alignment: .leading) {
            Text("Messages per Day").font(TMTypography.sectionTitle)
            Chart(points) { point in
                BarMark(x: .value("Day", point.date, unit: .day), y: .value("Messages", point.count))
                    .foregroundStyle(by: .value("Kind", point.name))
            }
            .chartForegroundStyleScale(domain: names, range: [Color.blue, Color.green, Color.orange, Color.red])
            .chartXAxis { AxisMarks(values: .stride(by: .day, count: 7)) }
            .frame(height: 200)
            .accessibilityLabel("Messages per day over the last 30 days")
            .accessibilityIdentifier("system.usage.chart")
        }
    }

    private func totals(_ usage: UsageOverview) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 4) {
            GridRow {
                Text("Received").foregroundStyle(.secondary)
                Text("Sent").foregroundStyle(.secondary)
                Text("Spam").foregroundStyle(.secondary)
                Text("Failed").foregroundStyle(.secondary)
            }
            .font(TMTypography.secondary)
            GridRow {
                Text("\(usage.totals.received)")
                Text("\(usage.totals.sent)")
                Text("\(usage.totals.spam)")
                Text("\(usage.totals.failed)")
            }
            .font(.title3.monospacedDigit())
        }
    }

    private func forecast(_ usage: UsageOverview, _ system: SystemAdminModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Cost This Period").font(TMTypography.sectionTitle)
            Text("Expected \(usage.forecast.total.formatted(.currency(code: "USD"))): \(usage.forecast.base.formatted(.currency(code: "USD"))) base, \(usage.forecast.overage.formatted(.currency(code: "USD"))) over the included amounts.")
                .font(TMTypography.secondary)
            HStack {
                Stepper("Billing day: \(billingDay)", value: $billingDay, in: SystemAdminModel.billingDays)
                    .accessibilityIdentifier("system.usage.billingDay")
                Button("Save") { Task { await system.setBillingDay(billingDay) } }
                    .disabled(billingDay == usage.billing.day || system.isWorking)
                    .accessibilityIdentifier("system.usage.billingSave")
            }
            .frame(maxWidth: 360)
        }
    }

    private func meters(_ usage: UsageOverview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Included Amounts").font(TMTypography.sectionTitle)
            ForEach(usage.meters) { meter in
                VStack(alignment: .leading, spacing: 2) {
                    if let figures = meter.figures {
                        Text(verbatim: meter.id).font(TMTypography.secondary)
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
                        Text(verbatim: meter.id).font(TMTypography.secondary)
                        Text(verbatim: meter.reason ?? String(localized: "Not available."))
                            .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    }
                }
            }
        }
    }
}

private struct AIUsageTab: View {
    let workspace: AdminWorkspace

    var body: some View {
        let system = workspace.system
        AdminStateView(state: system.aiUsageState, retry: { Task { await system.loadAIUsage() } }) {
            if let usage = system.aiUsage {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Requests per Day").font(TMTypography.sectionTitle)
                        Chart(usage.daily, id: \.date) { day in
                            if let date = day.date.usageDay {
                                BarMark(x: .value("Day", date, unit: .day), y: .value("Requests", day.requests))
                                    .foregroundStyle(TMColor.accent)
                            }
                        }
                        .chartXAxis { AxisMarks(values: .stride(by: .day, count: 7)) }
                        .frame(height: 160)
                        .accessibilityLabel("AI requests per day over the last 30 days")
                        .accessibilityIdentifier("system.ai.chart")
                        HStack(spacing: 24) {
                            figure("Requests", usage.totals.requests.formatted())
                            figure("Input tokens", usage.totals.inputTokens.formatted())
                            figure("Output tokens", usage.totals.outputTokens.formatted())
                            figure("Cost", (Double(usage.totals.costUsdMicros) / 1_000_000).formatted(.currency(code: "USD")))
                        }
                        Table(usage.rows) {
                            TableColumn("Time") { $0.createdAt.adminDateTime }
                            TableColumn("Model") { Text(verbatim: $0.model) }
                            TableColumn("Source") { Text(verbatim: $0.source) }
                            TableColumn("Tokens") { row in
                                Text((row.inputTokens ?? 0) + (row.outputTokens ?? 0), format: .number)
                            }
                        }
                        .frame(height: 360)
                        HStack {
                            Button("Previous", systemImage: "chevron.left") { Task { await system.previousAIUsagePage() } }
                                .disabled(!system.hasPreviousAIUsagePage)
                                .accessibilityIdentifier("system.ai.previous")
                            Text("Page \(usage.page) of \(usage.totalPages)").monospacedDigit()
                            Button("Next", systemImage: "chevron.right") { Task { await system.nextAIUsagePage() } }
                                .disabled(!system.hasNextAIUsagePage)
                                .accessibilityIdentifier("system.ai.next")
                        }
                    }
                    .padding(16)
                }
            }
        }
        .task(id: ObjectIdentifier(system)) {
            if system.aiUsageState == .idle { await system.loadAIUsage() }
        }
        .accessibilityIdentifier("system.aiUsage")
    }

    private func figure(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(TMTypography.secondary).foregroundStyle(.secondary)
            Text(verbatim: value).font(.title3.monospacedDigit())
        }
    }
}

// MARK: Logs

/// A row of the audit log or the activity log, in the one shape the filterable table shows.
private struct LogRow: Identifiable, Hashable {
    let id: String
    let date: Date
    let action: String
    let actor: String
    let target: String
}

private struct LogTable: View {
    let rows: [LogRow]
    let state: AdminLoadState
    let hasMore: Bool
    let isLoadingMore: Bool
    let showsTarget: Bool
    let identifier: String
    let reload: @MainActor () -> Void
    let loadMore: @MainActor () -> Void
    @State private var filter = ""
    @State private var kind = Kind.all
    @State private var sort = [KeyPathComparator(\LogRow.date, order: .reverse)]

    enum Kind: Hashable { case all, login, logout }

    var body: some View {
        AdminStateView(state: state, retry: reload) {
            VStack(spacing: 0) {
                HStack {
                    TextField("Filter", text: $filter, prompt: Text("Person or address"))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 240)
                        .accessibilityIdentifier("\(identifier).filter")
                    Picker("Action", selection: $kind) {
                        Text("All").tag(Kind.all)
                        Text("Sign-ins").tag(Kind.login)
                        Text("Sign-outs").tag(Kind.logout)
                    }
                    .frame(maxWidth: 200)
                    .accessibilityIdentifier("\(identifier).kind")
                    Spacer()
                    Text("\(filtered.count) of \(rows.count) entries")
                        .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Table(filtered, sortOrder: $sort) {
                    TableColumn("Time", value: \.date) { $0.date.adminDateTime }
                        .width(min: 120, ideal: 150)
                    TableColumn("Action", value: \.action) { Text(verbatim: $0.action.hasSuffix("logout") ? String(localized: "Signed out") : String(localized: "Signed in")) }
                        .width(min: 80, ideal: 100)
                    TableColumn("Person", value: \.actor) { Text(verbatim: $0.actor) }
                    if showsTarget {
                        TableColumn("Target", value: \.target) { Text(verbatim: $0.target) }
                    }
                }
                .accessibilityIdentifier("\(identifier).table")
                if hasMore {
                    HStack {
                        if isLoadingMore { ProgressView().controlSize(.small) }
                        Button("Load 100 More", action: loadMore)
                            .disabled(isLoadingMore)
                            .accessibilityIdentifier("\(identifier).more")
                    }
                    .padding(8)
                }
            }
        }
    }

    private var filtered: [LogRow] {
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            switch kind {
            case .all: true
            case .login: !row.action.hasSuffix("logout")
            case .logout: row.action.hasSuffix("logout")
            }
        }
        .filter { needle.isEmpty || row($0, contains: needle) }
        .sorted(using: sort)
    }

    private func row(_ row: LogRow, contains needle: String) -> Bool {
        row.actor.localizedStandardContains(needle) || row.target.localizedStandardContains(needle)
    }
}

private struct AuditTab: View {
    let workspace: AdminWorkspace

    var body: some View {
        let system = workspace.system
        LogTable(
            rows: system.audit.entries.map {
                LogRow(id: $0.id, date: $0.createdAt, action: $0.action, actor: $0.actorEmail ?? "—", target: $0.targetEmail ?? "—")
            },
            state: system.audit.state, hasMore: system.audit.hasMore, isLoadingMore: system.audit.isLoadingMore, showsTarget: true,
            identifier: "system.audit", reload: { Task { await system.loadAudit() } }, loadMore: { Task { await system.loadMoreAudit() } }
        )
        .task(id: ObjectIdentifier(system)) {
            if system.audit.state == .idle { await system.loadAudit() }
        }
    }
}

private struct ActivityTab: View {
    let workspace: AdminWorkspace

    var body: some View {
        let system = workspace.system
        LogTable(
            rows: system.activity.entries.map {
                LogRow(id: $0.id, date: $0.createdAt, action: $0.action, actor: $0.actorEmail ?? "—", target: "")
            },
            state: system.activity.state, hasMore: system.activity.hasMore, isLoadingMore: system.activity.isLoadingMore,
            showsTarget: false, identifier: "system.activity", reload: { Task { await system.loadActivity() } },
            loadMore: { Task { await system.loadMoreActivity() } }
        )
        .task(id: ObjectIdentifier(system)) {
            if system.activity.state == .idle { await system.loadActivity() }
        }
    }
}
