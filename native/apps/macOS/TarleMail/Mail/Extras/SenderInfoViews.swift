import SwiftUI
import TMDesign
import TMFeatures
import TMModel
import TMServerAPI
import WebKit

extension SenderVerdict {
    var title: LocalizedStringKey {
        switch self {
        case .verified: "The sender is verified"
        case .partial: "Some checks are missing"
        case .failed: "This message may not come from the sender"
        case .unknown: "No checks were recorded"
        }
    }

    var symbol: String {
        switch self {
        case .verified: "checkmark.shield"
        case .partial: "questionmark.circle"
        case .failed: "exclamationmark.shield"
        case .unknown: "shield.slash"
        }
    }

    var tint: Color {
        switch tone {
        case .good: .green
        case .caution: TMColor.warning
        case .bad: TMColor.danger
        }
    }
}

/// The extras of a message header (plans/01 M6.5): the sender info popover, the Unsubscribe button when the sender
/// offers it, and for sent mail how often it was opened.
struct MessageExtrasBar: View {
    let model: MailWindowModel
    let session: AccountSession
    let messageID: String
    let sender: EmailAddress?
    let isSent: Bool
    @State private var unsubscribe: UnsubscribeModel
    @State private var info: SenderInfoModel
    @State private var showsInfo = false
    @State private var confirmsUnsubscribe = false
    @State private var pendingPage: URL?
    @Environment(\.openURL) private var openURL

    init(model: MailWindowModel, session: AccountSession, messageID: String, sender: EmailAddress?, isSent: Bool) {
        self.model = model
        self.session = session
        self.messageID = messageID
        self.sender = sender
        self.isSent = isSent
        _unsubscribe = State(initialValue: UnsubscribeModel(session: session, messageID: messageID))
        _info = State(initialValue: SenderInfoModel(session: session, messageID: messageID))
    }

    var body: some View {
        HStack(spacing: 8) {
            Button("Sender Info", systemImage: "info.circle") { showsInfo = true }
                .popover(isPresented: $showsInfo, arrowEdge: .bottom) {
                    SenderInfoPopover(info: info, sender: sender)
                }
                .help("What the server knows about the sender")
                .accessibilityIdentifier("reader.senderInfo")
            if case .available(let name, _) = unsubscribe.availability {
                Button("Unsubscribe", systemImage: "envelope.badge.shield.half.filled") { confirmsUnsubscribe = true }
                    .disabled(unsubscribe.isWorking)
                    .help("Stop getting mail from \(name)")
                    .accessibilityIdentifier("reader.unsubscribe")
            }
            if isSent, let tracking = info.tracking {
                Label {
                    Text(tracking.openCount == 0 ? "Not opened yet" : "Opened \(tracking.openCount) times")
                } icon: {
                    Image(systemName: tracking.openCount == 0 ? "eye.slash" : "eye")
                }
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
                .accessibilityIdentifier("reader.opens")
            }
            Spacer(minLength: 0)
        }
        .font(TMTypography.secondary)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .task(id: messageID) {
            await unsubscribe.check()
            if isSent { await info.load() }
        }
        .onChange(of: showsInfo) { _, shown in
            if shown, info.state != .loaded || !isSent { Task { await info.load() } }
        }
        .confirmationDialog("Unsubscribe from this sender?", isPresented: $confirmsUnsubscribe, titleVisibility: .visible) {
            Button("Unsubscribe") { run(andTrash: false) }
                .accessibilityIdentifier("reader.unsubscribe.confirm")
            if case .available(_, let count) = unsubscribe.availability, count > 0 {
                Button("Unsubscribe and Move \(count) Messages to Trash", role: .destructive) { run(andTrash: true) }
                    .accessibilityIdentifier("reader.unsubscribe.trash")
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
                model.show(WindowNotice(
                    message: trashed > 0 ? String(localized: "Unsubscribed. \(trashed) messages moved to Trash.") : String(localized: "Unsubscribed")))
                _ = await session.refresh()
            case .openPage(let url):
                pendingPage = url
            case .failed(let failure):
                model.show(.failure(failure.message))
            }
        }
    }
}

/// Sender, the three checks with a verdict, the BIMI logo and, for sent mail, the opens.
struct SenderInfoPopover: View {
    let info: SenderInfoModel
    let sender: EmailAddress?

    var body: some View {
        Group {
            switch info.state {
            case .loading:
                LoadingStateView("Checking the sender…")
            case .failed(let failure):
                ErrorStateView(message: failure.message) { Task { await info.load() } }
            case .loaded:
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        header
                        authentication
                        tracking
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 340, height: 380)
        .accessibilityIdentifier("senderInfo")
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let logo = info.logo {
                BIMILogoView(svg: logo)
                    .frame(width: 44, height: 44)
            } else {
                AvatarView(name: sender?.name, email: sender?.email ?? "", size: 44)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: sender?.name?.isEmpty == false ? sender?.name ?? "" : sender?.email ?? "")
                    .font(TMTypography.sender)
                if sender?.name?.isEmpty == false {
                    Text(verbatim: sender?.email ?? "")
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var authentication: some View {
        switch info.authentication {
        case .available(let authentication)?:
            let verdict = SenderVerdict(authentication)
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(verdict.title).fontWeight(.semibold)
                } icon: {
                    Image(systemName: verdict.symbol).foregroundStyle(verdict.tint)
                }
                .accessibilityIdentifier("senderInfo.verdict")
                check("SPF", authentication.spf)
                check("DKIM", authentication.dkim)
                check("DMARC", authentication.dmarc)
                Text("The server compares who sent the message with what the sender's domain allows.")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                detail("Signed by", authentication.signedBy)
                detail("Mailed by", authentication.mailedBy)
                detail("Sender IP", authentication.senderIp)
                detail("Encryption", authentication.encryption)
                if let aligned = authentication.aligned {
                    detail("Domain match", aligned ? String(localized: "Yes") : String(localized: "No"))
                }
            }
        case .unavailable(let reason)?:
            Label(Self.explanation(of: reason), systemImage: "info.circle")
                .accessibilityIdentifier("senderInfo.unavailable")
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var tracking: some View {
        if let tracking = info.tracking {
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("Opens").font(TMTypography.sectionTitle)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    detail("Opened", tracking.openCount.formatted())
                    if let first = tracking.firstOpenedAt {
                        detail("First", first.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let last = tracking.lastOpenedAt {
                        detail("Last", last.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if tracking.onlyAutomated {
                    Text("Only mail scanners and privacy proxies opened it, not a person.")
                        .font(TMTypography.secondary)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
            .accessibilityIdentifier("senderInfo.opens")
        }
    }

    private func check(_ title: String, _ method: AuthenticationMethod?) -> some View {
        let pass = method?.status.uppercased() == "PASS"
        let missing = method == nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: missing ? "minus.circle" : (pass ? "checkmark.circle.fill" : "xmark.octagon.fill"))
                .foregroundStyle(missing ? TMColor.secondaryLabel : (pass ? Color.green : TMColor.danger))
                .accessibilityHidden(true)
            Text(verbatim: title).fontWeight(.medium)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                Text(verbatim: missing ? String(localized: "Not checked") : (method?.status.capitalized ?? ""))
                if let detail = method?.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(TMTypography.timestamp)
                        .foregroundStyle(TMColor.secondaryLabel)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("senderInfo.check.\(title.lowercased())")
    }

    @ViewBuilder
    private func detail(_ title: LocalizedStringKey, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(title)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .gridColumnAlignment(.trailing)
                Text(verbatim: value)
                    .textSelection(.enabled)
            }
            .font(.callout)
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
private struct BIMILogoView: NSViewRepresentable {
    let svg: Data

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.setAccessibilityLabel(String(localized: "Brand logo"))
        let page = """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:">\
            <body style="margin:0;background:transparent"><img style="width:100vw;height:100vh;object-fit:contain" \
            src="data:image/svg+xml;base64,\(svg.base64EncodedString())">
            """
        view.loadHTMLString(page, baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}
}
