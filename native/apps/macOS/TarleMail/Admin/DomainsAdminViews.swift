import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI
import UniformTypeIdentifiers

extension DomainSendingProvider {
    var title: String {
        switch self {
        case .none: String(localized: "None")
        case .cloudflare: "Cloudflare"
        case .resend: "Resend"
        case .ses: "Amazon SES"
        case .brevo: "Brevo"
        case .mailjet: "Mailjet"
        case .smtp: "SMTP"
        }
    }
}

extension DomainReceivingProvider {
    var title: String {
        switch self {
        case .none: String(localized: "None")
        case .cloudflare: "Cloudflare"
        case .resend: "Resend"
        case .ses: "Amazon SES"
        }
    }
}

// MARK: Column

/// M9.3: the domains with their DNS traffic light, connecting, and the MX confirmation.
struct DomainsColumn: View {
    let workspace: AdminWorkspace
    var focus: FocusState<MailColumn?>.Binding

    var body: some View {
        @Bindable var workspace = workspace
        let model = workspace.domains
        AdminStateView(state: model.state, retry: { Task { await model.load() } }) {
            if model.domains.isEmpty {
                EmptyStateView(
                    title: "No domains", systemImage: "globe", message: "Connect a domain to receive and send mail.",
                    action: StateAction("Connect Domain…") { workspace.domainsSheet = .connect })
            } else {
                List(model.domains, selection: $workspace.selectedDomainID) { domain in
                    DomainRow(domain: domain, light: model.light(for: domain))
                        .tag(domain.id)
                }
                .focused(focus, equals: .list)
                .accessibilityIdentifier("domains.list")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                WebOnlyButton(action: .providerCredentials, workspace: workspace)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Connect Domain", systemImage: "plus") {
                    model.clearProblem()
                    workspace.domainsSheet = .connect
                }
                .help("Connect a domain")
                .accessibilityIdentifier("domains.connect")
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.load() } }
                    .help("Check the DNS of every domain again")
                    .accessibilityIdentifier("domains.refresh")
            }
        }
        .task(id: ObjectIdentifier(model)) {
            if model.state == .idle { await model.load() }
        }
        .sheet(item: $workspace.domainsSheet) { sheet in
            switch sheet {
            case .connect: ConnectDomainSheet(workspace: workspace)
            case .delete(let domain): DisconnectDomainSheet(workspace: workspace, domain: domain)
            }
        }
        .modifier(MXConflictDialog(workspace: workspace))
        .adminProblemAlert(model.problem, suppressed: workspace.domainsSheet != nil) { model.clearProblem() }
        .accessibilityIdentifier("domains.column")
    }
}

private struct DomainRow: View {
    let domain: ManagedDomain
    let light: DomainsAdminModel.Light

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: domain.hostname).fontWeight(.medium)
                if domain.status == .pending {
                    Text("Pending").font(.caption).foregroundStyle(TMColor.warning)
                }
                Spacer()
                DomainLightView(light: light).font(TMTypography.secondary)
            }
            Text("Sending: \(domain.sendingProvider.title) · Receiving: \(domain.receivingProvider.title)")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("domain.\(domain.hostname)")
    }
}

/// Asks before other mail services' MX records are replaced. Nothing has changed yet when this shows.
private struct MXConflictDialog: ViewModifier {
    let workspace: AdminWorkspace

    func body(content: Content) -> some View {
        let model = workspace.domains
        content
            .confirmationDialog(
                "Replace the other MX records?",
                isPresented: Binding(get: { model.mxPrompt != nil }, set: { if !$0 { model.cancelMXConflict() } }),
                titleVisibility: .visible
            ) {
                Button("Replace MX Records", role: .destructive) { Task { await model.confirmReplaceMX() } }
                    .accessibilityIdentifier("domains.mx.confirm")
                Button("Cancel", role: .cancel) { model.cancelMXConflict() }
                    .accessibilityIdentifier("domains.mx.cancel")
            } message: {
                if let conflict = model.mxPrompt?.conflict {
                    let records = conflict.records.map { record in record.priority.map { "\(record.content) (\($0))" } ?? record.content }
                    if records.isEmpty {
                        Text("This domain already has MX records of another mail service. Using Tarle Mail for receiving replaces them, and mail will stop arriving there.")
                    } else {
                        Text("This domain already has MX records of another mail service: \(records.joined(separator: ", ")). Using Tarle Mail for receiving replaces them, and mail will stop arriving there.")
                    }
                }
            }
    }
}

// MARK: Sheets

/// Looks for the zone, then connects the domain.
struct ConnectDomainSheet: View {
    let workspace: AdminWorkspace
    @State private var hostname = ""
    @State private var enableRouting = true
    @State private var enableSending = true
    @State private var skipDNS = false

    var body: some View {
        let model = workspace.domains
        AdminSheet(title: "Connect Domain") {
            TextField("Domain", text: $hostname, prompt: Text("example.com"))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .onSubmit { Task { await model.check(hostname: hostname) } }
                .accessibilityIdentifier("domains.connect.hostname")
            if let found = model.preflight, found.hostname == hostname.lowercased() {
                Label("Found the DNS zone \(found.zone.name).", systemImage: "checkmark.circle")
                    .font(TMTypography.secondary)
                    .accessibilityIdentifier("domains.connect.zone")
            }
            Toggle("Receive mail for this domain", isOn: $enableRouting)
                .accessibilityIdentifier("domains.connect.routing")
            Toggle("Send mail from this domain", isOn: $enableSending)
                .accessibilityIdentifier("domains.connect.sending")
            Toggle("I add the DNS records myself", isOn: $skipDNS)
                .help("Tarle Mail does not write DNS records. You get the list to enter at your DNS provider.")
                .accessibilityIdentifier("domains.connect.skipDNS")
            AdminProblemLabel(problem: model.problem, identifier: "domains.connect.problem")
            HStack {
                if model.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { workspace.domainsSheet = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("domains.connect.cancel")
                Button("Check") { Task { await model.check(hostname: hostname) } }
                    .disabled(hostname.isEmpty || model.isWorking)
                    .accessibilityIdentifier("domains.connect.check")
                Button("Connect") { Task { await connect() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(hostname.isEmpty || model.isWorking)
                    .accessibilityIdentifier("domains.connect.submit")
            }
        }
        // The question about other MX records is asked on the column; the sheet gets out of its way.
        .onChange(of: model.mxPrompt != nil) { _, asking in
            if asking { workspace.domainsSheet = nil }
        }
    }

    private func connect() async {
        let model = workspace.domains
        let request = DomainConnect(hostname: hostname, enableRouting: enableRouting, enableSending: enableSending, skipDns: skipDNS)
        guard let connected = await model.connect(request) else { return }
        workspace.domainsSheet = nil
        workspace.selectedDomainID = connected.domain.id
    }
}

struct DisconnectDomainSheet: View {
    let workspace: AdminWorkspace
    let domain: ManagedDomain

    var body: some View {
        let model = workspace.domains
        TypeToConfirmSheet(
            title: "Disconnect “\(domain.hostname)”?",
            message: "Mail for this domain stops arriving here, and its mailboxes and rules stop working until you connect it again.",
            expected: model.confirmationName(for: domain), actionTitle: "Disconnect Domain", identifier: "domain.delete",
            problem: model.problem, isWorking: model.isWorking,
            onCancel: { workspace.domainsSheet = nil },
            onConfirm: { typed in
                Task {
                    if await model.delete(domain, confirmation: typed) {
                        workspace.domainsSheet = nil
                        workspace.selectedDomainID = nil
                    }
                }
            })
            .task { model.clearProblem() }
    }
}

// MARK: Inspector

/// The detail of the selected domain: DNS records, health, providers, fallback, tracking host and BIMI logo.
struct DomainInspector: View {
    let workspace: AdminWorkspace
    @State private var repairKeys: Set<String> = []
    @State private var fallback: [DomainSendingProvider] = []
    @State private var tracking = ""
    @State private var isChoosingLogo = false
    @State private var logoProblem: LocalizedStringKey?

    var body: some View {
        let model = workspace.domains
        Group {
            if let id = workspace.selectedDomainID {
                AdminStateView(state: model.detailState, retry: { Task { await model.loadDetail(id: id) } }) {
                    if let detail = model.detail, detail.domain.id == id {
                        form(detail, model)
                    }
                }
            } else {
                EmptyStateView(title: "No domain selected", systemImage: "globe", message: "Select a domain to see its DNS records and providers.")
            }
        }
        .task(id: workspace.selectedDomainID) {
            guard let id = workspace.selectedDomainID else { return }
            await model.loadDetail(id: id)
        }
        .onChange(of: model.detail, initial: true) { _, detail in
            fallback = detail?.fallback ?? []
            tracking = detail?.tracking?.hostname ?? ""
            repairKeys = []
        }
    }

    @ViewBuilder
    private func form(_ detail: DomainsAdminModel.Detail, _ model: DomainsAdminModel) -> some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: detail.domain.hostname).font(TMTypography.screenTitle).textSelection(.enabled)
                    DomainLightView(light: model.light(for: detail.domain)).font(TMTypography.secondary)
                }
                Toggle(
                    "I manage the DNS records myself",
                    isOn: Binding(
                        get: { detail.domain.dnsSkipped },
                        set: { skipped in
                            Task {
                                _ = await model.setDNSSkipped(domainID: detail.domain.id, skipped)
                                await model.loadDetail(id: detail.domain.id)
                            }
                        }))
                    .accessibilityIdentifier("domain.dnsSkipped")
            }
            dnsSection(detail)
            if let health = detail.health { healthSection(health, model) }
            providersSection(detail, model)
            if detail.fallback != nil { fallbackSection(model) }
            if let tracking = detail.tracking, tracking.available { trackingSection(model) }
            if let bimi = detail.bimi { bimiSection(bimi, model) }
            AdminProblemLabel(problem: model.problem, identifier: "domain.problem")
            Section {
                Button("Disconnect Domain…", systemImage: "trash", role: .destructive) {
                    model.clearProblem()
                    workspace.domainsSheet = .delete(detail.domain)
                }
                .accessibilityIdentifier("domain.disconnect")
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("domain.inspector")
    }

    // MARK: DNS

    private func dnsSection(_ detail: DomainsAdminModel.Detail) -> some View {
        let missing = Set(detail.dns.routing.missing.compactMap(\.id))
        let records = detail.dns.routing.records + detail.dns.sending
        return Section("DNS Records") {
            if records.isEmpty {
                Text("This domain needs no DNS records yet.").foregroundStyle(.secondary)
            }
            ForEach(Array(records.enumerated()), id: \.offset) { _, record in
                DNSRecordRow(record: record, isMissing: record.id.map(missing.contains) ?? false)
            }
            if !records.isEmpty {
                CopyButton(text: detail.copyableDNS, title: "Copy All Records", identifier: "domain.dns.copyAll")
            }
        }
    }

    // MARK: Health

    private func healthSection(_ health: DomainHealth, _ model: DomainsAdminModel) -> some View {
        Section("Health") {
            if health.manual {
                Text("DNS is managed by hand, so there is nothing to compare or repair.")
                    .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            }
            ForEach(health.checks) { check in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: check.status == .ok ? "checkmark.circle.fill" : check.status == .unknown || check.status == .skipped ? "questionmark.circle" : "exclamationmark.triangle.fill")
                        .foregroundStyle(check.status == .ok ? Color.green : check.status == .unknown || check.status == .skipped ? TMColor.secondaryLabel : TMColor.warning)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading) {
                        Text(verbatim: check.label)
                        Text(verbatim: check.message).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(health.plan, id: \.key) { item in
                Toggle(
                    item.summary,
                    isOn: Binding(
                        get: { repairKeys.contains(item.key) },
                        set: { if $0 { repairKeys.insert(item.key) } else { repairKeys.remove(item.key) } }))
                    .accessibilityIdentifier("domain.repair.\(item.key)")
            }
            if let result = model.repairResult {
                ForEach(result.results, id: \.key) { item in
                    Label(item.summary, systemImage: item.ok ? "checkmark" : "xmark")
                        .font(TMTypography.secondary)
                        .foregroundStyle(item.ok ? TMColor.secondaryLabel : TMColor.danger)
                }
            }
            HStack {
                Button("Check Again", systemImage: "arrow.clockwise") {
                    if let id = model.detail?.domain.id { Task { await model.loadDetail(id: id) } }
                }
                .accessibilityIdentifier("domain.health.check")
                Spacer()
                Button("Repair Selected") { Task { await model.repairHealth(keys: Array(repairKeys)) } }
                    .disabled(repairKeys.isEmpty || model.isWorking)
                    .help(health.plan.isEmpty ? Text("Nothing needs repair.") : Text("Fix the checked problems in DNS."))
                    .accessibilityIdentifier("domain.health.repair")
            }
        }
    }

    // MARK: Providers

    private func providersSection(_ detail: DomainsAdminModel.Detail, _ model: DomainsAdminModel) -> some View {
        Section("Providers") {
            Picker(
                "Sending",
                selection: Binding(
                    get: { detail.domain.sendingProvider },
                    set: { provider in Task { await model.setSending(provider) } })
            ) {
                ForEach(DomainSendingProvider.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("domain.sending")
            Picker(
                "Receiving",
                selection: Binding(
                    get: { detail.domain.receivingProvider },
                    set: { provider in Task { await model.setReceiving(provider) } })
            ) {
                ForEach(DomainReceivingProvider.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("domain.receiving")
            Text("Keys and logins of the providers are entered in the web administration.")
                .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            WebOnlyButton(action: .providerCredentials, workspace: workspace)
        }
    }

    private func fallbackSection(_ model: DomainsAdminModel) -> some View {
        Section("Fallback Order") {
            Text("If the first provider fails, Tarle Mail tries the next one.")
                .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            ForEach(Array(fallback.enumerated()), id: \.element) { index, provider in
                HStack {
                    Text("\(index + 1). \(provider.title)")
                    Spacer()
                    Button("Move Up", systemImage: "arrow.up") { fallback.swapAt(index, index - 1) }
                        .disabled(index == 0)
                    Button("Move Down", systemImage: "arrow.down") { fallback.swapAt(index, index + 1) }
                        .disabled(index == fallback.count - 1)
                    Button("Remove", systemImage: "minus.circle") { fallback.remove(at: index) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            HStack {
                Menu("Add Provider") {
                    ForEach(DomainSendingProvider.allCases.filter { $0 != .none && !fallback.contains($0) }, id: \.self) { provider in
                        Button(provider.title) { fallback.append(provider) }
                    }
                }
                .accessibilityIdentifier("domain.fallback.add")
                Spacer()
                Button("Save Order") { Task { await model.setFallback(fallback) } }
                    .disabled(fallback == (model.detail?.fallback ?? []) || model.isWorking)
                    .accessibilityIdentifier("domain.fallback.save")
            }
        }
    }

    private func trackingSection(_ model: DomainsAdminModel) -> some View {
        Section("Tracking Host") {
            TextField("Host", text: $tracking, prompt: Text("track.example.com"))
                .autocorrectionDisabled()
                .accessibilityIdentifier("domain.tracking")
            Text("The address that serves the read-receipt pixel: the domain or one of its subdomains. Empty switches it off.")
                .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            HStack {
                Spacer()
                Button("Save") { Task { await model.setTracking(hostname: tracking) } }
                    .disabled(tracking == (model.detail?.tracking?.hostname ?? "") || model.isWorking)
                    .accessibilityIdentifier("domain.tracking.save")
            }
        }
    }

    // MARK: BIMI

    private func bimiSection(_ bimi: DomainBIMI, _ model: DomainsAdminModel) -> some View {
        Section("BIMI Logo") {
            Label(bimi.hasLogo ? "A logo is set." : "No logo yet.", systemImage: bimi.hasLogo ? "checkmark.circle" : "photo")
                .accessibilityIdentifier("domain.bimi.state")
            if let logoProblem {
                Label(logoProblem, systemImage: "exclamationmark.triangle").font(TMTypography.secondary).foregroundStyle(TMColor.danger)
                    .accessibilityIdentifier("domain.bimi.problem")
            }
            if let error = bimi.dnsError {
                Label(error, systemImage: "exclamationmark.triangle").font(TMTypography.secondary).foregroundStyle(TMColor.warning)
            }
            if !bimi.managed {
                Text("Add this TXT record at your DNS provider:")
                    .font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                Text(verbatim: "\(bimi.record.name)  \(bimi.record.expected)").font(.callout.monospaced()).textSelection(.enabled)
                CopyButton(text: bimi.record.expected, title: "Copy Record", identifier: "domain.bimi.copy")
            }
            Text("An SVG Tiny PS file up to 32 KB.").font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
            HStack {
                Button("Choose Logo…", systemImage: "square.and.arrow.up") { isChoosingLogo = true }
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("domain.bimi.choose")
                Button("Remove Logo", systemImage: "trash", role: .destructive) { Task { await model.removeBIMILogo() } }
                    .disabled(!bimi.hasLogo || model.isWorking)
                    .accessibilityIdentifier("domain.bimi.remove")
            }
        }
        .fileImporter(isPresented: $isChoosingLogo, allowedContentTypes: [.svg]) { result in
            guard case .success(let url) = result else { return }
            Task { await upload(url, model) }
        }
    }

    private func upload(_ url: URL, _ model: DomainsAdminModel) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        logoProblem = nil
        // The size is checked before the file is read: a huge file is not loaded at all.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= DomainsAdminModel.bimiMaxBytes else {
            logoProblem = "The logo is larger than 32 KB."
            return
        }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            logoProblem = "The file could not be read as an SVG."
            return
        }
        await model.setBIMILogo(svg: text)
    }
}

private struct DNSRecordRow: View {
    let record: DNSRecord
    let isMissing: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(verbatim: record.type ?? "").font(.caption.bold()).padding(.horizontal, 5)
                        .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 4))
                    Text(verbatim: record.name ?? "").lineLimit(1).truncationMode(.middle)
                    if isMissing {
                        Label("Missing", systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(.titleAndIcon)
                            .font(.caption)
                            .foregroundStyle(TMColor.warning)
                    }
                }
                Text(verbatim: (record.priority.map { "\($0) " } ?? "") + (record.content ?? ""))
                    .font(.callout.monospaced())
                    .foregroundStyle(TMColor.secondaryLabel)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            Spacer()
            CopyButton(text: DomainsAdminModel.copyableText([record]), title: "Copy", identifier: "domain.dns.copy")
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .accessibilityElement(children: .contain)
    }
}
