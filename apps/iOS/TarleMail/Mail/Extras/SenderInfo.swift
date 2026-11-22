import Observation
import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI
import WebKit

/// What the server knows about the sender of one message: SPF, DKIM and DMARC, the BIMI logo and, for sent mail,
/// who opened it (`mail:extras`).
@MainActor
@Observable
final class SenderInfoModel {
    enum State: Equatable {
        case loading
        case loaded
        case failed(LoadFailure)
    }

    let session: AccountSession
    let messageID: String
    private(set) var state: State = .loading
    private(set) var authentication: MessageAuthenticationResult?
    private(set) var logo: Data?
    private(set) var tracking: MessageTrackingSummary?

    init(session: AccountSession, messageID: String) {
        self.session = session
        self.messageID = messageID
    }

    func load() async {
        state = .loading
        let api = session.services.api.mailExtras
        do {
            authentication = try await api.authentication(messageID: messageID)
        } catch {
            state = .failed(LoadFailure(error))
            return
        }
        // The logo and the opens are extras: a failure leaves them out and does not fail the sheet.
        logo = (try? await api.bimiLogo(messageID: messageID)) ?? nil
        tracking = (try? await api.opens(messageID: messageID)) ?? nil
        state = .loaded
    }
}

/// How the three checks add up, in words a person can act on.
enum SenderVerdict {
    case verified, partial, failed, unknown

    init(_ authentication: MessageAuthentication) {
        let results = [authentication.spf, authentication.dkim, authentication.dmarc].compactMap { $0?.status.uppercased() }
        if results.isEmpty {
            self = .unknown
        } else if results.contains(where: { ["FAIL", "SOFTFAIL", "PERMERROR", "TEMPERROR"].contains($0) }) {
            self = .failed
        } else if results.count == 3, results.allSatisfy({ $0 == "PASS" }) {
            self = .verified
        } else {
            self = .partial
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .verified: "The sender is verified"
        case .partial: "Some checks are missing"
        case .failed: "This message may not come from the sender"
        case .unknown: "No checks were recorded"
        }
    }

    var systemImage: String {
        switch self {
        case .verified: "checkmark.shield"
        case .partial: "questionmark.circle"
        case .failed: "exclamationmark.shield"
        case .unknown: "shield.slash"
        }
    }

    var tint: Color {
        switch self {
        case .verified: .green
        case .partial, .unknown: TMColor.warning
        case .failed: TMColor.danger
        }
    }
}

/// The sheet behind the info button of a message: sender, checks, logo and opens.
struct SenderInfoSheet: View {
    let sender: EmailAddress?
    @State private var model: SenderInfoModel
    @Environment(\.dismiss) private var dismiss

    init(session: AccountSession, messageID: String, sender: EmailAddress?) {
        self.sender = sender
        _model = State(initialValue: SenderInfoModel(session: session, messageID: messageID))
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Sender")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .presentationDetents([.medium, .large])
        .task { await model.load() }
        .accessibilityIdentifier("sender-info")
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            LoadingStateView("Checking the sender…")
        case .failed(let failure):
            LoadFailureView(failure: failure) { Task { await model.load() } }
        case .loaded:
            Form {
                Section {
                    HStack(spacing: 12) {
                        if let logo = model.logo {
                            BIMILogoView(svg: logo)
                                .frame(width: 48, height: 48)
                        } else {
                            AvatarView(name: sender?.name, email: sender?.email ?? "", size: 48)
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading) {
                            Text(verbatim: sender?.name?.isEmpty == false ? sender?.name ?? "" : sender?.email ?? "")
                                .font(TMTypography.sender)
                            if sender?.name?.isEmpty == false {
                                Text(verbatim: sender?.email ?? "")
                                    .font(TMTypography.secondary)
                                    .foregroundStyle(TMColor.secondaryLabel)
                            }
                        }
                    }
                }
                authenticationSections
                trackingSection
            }
        }
    }

    @ViewBuilder
    private var authenticationSections: some View {
        switch model.authentication {
        case .available(let authentication)?:
            let verdict = SenderVerdict(authentication)
            Section {
                Label {
                    Text(verdict.title)
                } icon: {
                    Image(systemName: verdict.systemImage).foregroundStyle(verdict.tint)
                }
                .accessibilityIdentifier("sender-verdict")
                checkRow("SPF", authentication.spf)
                checkRow("DKIM", authentication.dkim)
                checkRow("DMARC", authentication.dmarc)
            } header: {
                Text("Sender Checks")
            } footer: {
                Text("The server compares who sent the message with what the sender's domain allows.")
            }
            Section("Delivery") {
                detailRow("Signed by", authentication.signedBy)
                detailRow("Mailed by", authentication.mailedBy)
                detailRow("Sender IP", authentication.senderIp)
                detailRow("Encryption", authentication.encryption)
                if let aligned = authentication.aligned {
                    LabeledContent("Domain match", value: aligned ? String(localized: "Yes") : String(localized: "No"))
                }
            }
        case .unavailable(let reason)?:
            Section {
                Label(Self.explanation(of: reason), systemImage: "info.circle")
                    .accessibilityIdentifier("sender-unavailable")
            }
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var trackingSection: some View {
        if let tracking = model.tracking {
            Section {
                LabeledContent("Opened", value: tracking.openCount.formatted())
                if let first = tracking.firstOpenedAt {
                    LabeledContent("First", value: first.formatted(date: .abbreviated, time: .shortened))
                }
                if let last = tracking.lastOpenedAt {
                    LabeledContent("Last", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if tracking.onlyAutomated {
                    Text("Only mail scanners and privacy proxies opened it, not a person.")
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            } header: {
                Text("Opens")
            }
            .accessibilityIdentifier("sender-opens")
        }
    }

    private func checkRow(_ title: String, _ method: AuthenticationMethod?) -> some View {
        let status = method?.status.uppercased()
        let pass = status == "PASS"
        let missing = method == nil
        return LabeledContent {
            VStack(alignment: .trailing) {
                Text(verbatim: missing ? String(localized: "Not checked") : (method?.status.capitalized ?? ""))
                if let detail = method?.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(TMTypography.timestamp)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
        } label: {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: missing ? "minus.circle" : (pass ? "checkmark.circle.fill" : "xmark.octagon.fill"))
                    .foregroundStyle(missing ? TMColor.secondaryLabel : (pass ? Color.green : TMColor.danger))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("check-\(title.lowercased())")
    }

    @ViewBuilder
    private func detailRow(_ title: LocalizedStringKey, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(title, value: value)
        }
    }

    private static func explanation(of reason: String) -> String {
        switch reason {
        case "outbound": String(localized: "You sent this message, so there are no sender checks.")
        case "not-retained": String(localized: "The server no longer keeps the delivery details of this message.")
        case "untrusted": String(localized: "The server does not trust the delivery details of this message, so it shows none.")
        default: String(localized: "The server has no sender details for this message.")
        }
    }
}

/// The BIMI logo is an SVG from the sender. It is drawn in a web view that has JavaScript off and sees nothing but a
/// data URL inside an `<img>`, where an SVG cannot run scripts or load anything.
private struct BIMILogoView: UIViewRepresentable {
    let svg: Data

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = true
        view.accessibilityLabel = String(localized: "Brand logo")
        let page = """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:">\
            <meta name="viewport" content="width=device-width, initial-scale=1">\
            <body style="margin:0;background:transparent"><img style="width:100vw;height:100vh;object-fit:contain" \
            src="data:image/svg+xml;base64,\(svg.base64EncodedString())">
            """
        view.loadHTMLString(page, baseURL: nil)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
}

// MARK: Unsubscribe

/// Whether a message can be unsubscribed from, and doing it (`POST /api/v1/messages/{id}/unsubscribe`).
@MainActor
@Observable
final class UnsubscribeModel {
    enum Availability: Equatable {
        case checking
        case unavailable
        /// `count` is how many earlier messages of the sender "Unsubscribe and move to Trash" would move.
        case available(sender: String, count: Int)
    }

    enum Outcome: Equatable {
        case done(trashed: Int)
        /// The sender wants the person to finish on its page.
        case openPage(URL)
        case failed(LoadFailure)
    }

    let session: AccountSession
    let messageID: String
    private(set) var availability: Availability = .checking
    private(set) var isWorking = false

    init(session: AccountSession, messageID: String) {
        self.session = session
        self.messageID = messageID
    }

    /// Asks the server without doing anything. An answer that is not "yes" hides the button: most mail has no way
    /// to unsubscribe, and a failed check is not worth a message.
    func check() async {
        do {
            let result = try await session.services.api.mailExtras.unsubscribe(messageID: messageID, previewOnly: true)
            if result.ok, let preview = result.preview {
                availability = .available(sender: preview.sender, count: preview.count)
            } else {
                availability = .unavailable
            }
        } catch {
            availability = .unavailable
        }
    }

    func unsubscribe(andTrash: Bool) async -> Outcome {
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await session.services.api.mailExtras.unsubscribe(
                messageID: messageID, action: andTrash ? .unsubscribeAndTrash : .unsubscribe)
            if result.method == .link, let url = result.url, url.scheme == "https" || url.scheme == "http" {
                return .openPage(url)
            }
            availability = .unavailable
            return .done(trashed: result.trashedCount ?? 0)
        } catch {
            return .failed(LoadFailure(error))
        }
    }
}

/// The extras of a message header: the sender info and, when the sender offers it, the unsubscribe button.
struct MessageExtrasBar: View {
    let session: AccountSession
    let messageID: String
    let sender: EmailAddress?
    @State private var unsubscribe: UnsubscribeModel
    @State private var showsInfo = false
    @State private var confirmsUnsubscribe = false
    @State private var pendingPage: URL?
    @Environment(\.openURL) private var openURL
    @Environment(ToastCenter.self) private var toasts

    init(session: AccountSession, messageID: String, sender: EmailAddress?) {
        self.session = session
        self.messageID = messageID
        self.sender = sender
        _unsubscribe = State(initialValue: UnsubscribeModel(session: session, messageID: messageID))
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                showsInfo = true
            } label: {
                Label("Sender Info", systemImage: "info.circle")
            }
            .accessibilityIdentifier("sender-info-button")
            if case .available(let name, _) = unsubscribe.availability {
                Button {
                    confirmsUnsubscribe = true
                } label: {
                    Label("Unsubscribe", systemImage: "envelope.badge.shield.half.filled")
                }
                .disabled(unsubscribe.isWorking)
                .accessibilityHint(Text("Stops mail from \(name)"))
                .accessibilityIdentifier("unsubscribe-button")
            }
            Spacer(minLength: 0)
        }
        .font(TMTypography.secondary)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .task(id: messageID) { await unsubscribe.check() }
        .sheet(isPresented: $showsInfo) {
            SenderInfoSheet(session: session, messageID: messageID, sender: sender)
        }
        .confirmationDialog(
            "Unsubscribe from this sender?", isPresented: $confirmsUnsubscribe, titleVisibility: .visible
        ) {
            Button("Unsubscribe") { run(andTrash: false) }
                .accessibilityIdentifier("unsubscribe-confirm")
            if case .available(_, let count) = unsubscribe.availability, count > 0 {
                Button("Unsubscribe and Move \(count) Messages to Trash", role: .destructive) { run(andTrash: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if case .available(let name, _) = unsubscribe.availability {
                Text("You will stop getting mail from \(name).")
            }
        }
        .confirmationDialog(
            "Open the sender's page?", isPresented: Binding(get: { pendingPage != nil }, set: { if !$0 { pendingPage = nil } }),
            titleVisibility: .visible, presenting: pendingPage
        ) { url in
            Button("Open in Browser") { openURL(url) }
        } message: { url in
            Text(verbatim: url.absoluteString)
        }
    }

    private func run(andTrash: Bool) {
        Task {
            switch await unsubscribe.unsubscribe(andTrash: andTrash) {
            case .done(let trashed):
                toasts.show(
                    Toast(message: trashed > 0 ? String(localized: "Unsubscribed. \(trashed) messages moved to Trash.") : String(localized: "Unsubscribed")))
                await session.refresh()
            case .openPage(let url):
                pendingPage = url
            case .failed(let failure):
                toasts.show(Toast(message: failure.userMessage))
            }
        }
    }
}
