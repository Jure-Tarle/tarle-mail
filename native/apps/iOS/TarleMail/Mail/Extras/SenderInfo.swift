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

    var systemImage: String {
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

/// The extras of a message header: the sender info and, when the sender offers it, the unsubscribe button.
/// Shown under the header when the sender offers to unsubscribe, as Mail does: one quiet line that says why, with the
/// action at its end. Nothing shows for other mail.
struct UnsubscribeBanner: View {
    let session: AccountSession
    let messageID: String
    @State private var unsubscribe: UnsubscribeModel
    @State private var confirmsUnsubscribe = false
    @State private var pendingPage: URL?
    @Environment(\.openURL) private var openURL
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dynamicTypeSize) private var typeSize

    init(session: AccountSession, messageID: String) {
        self.session = session
        self.messageID = messageID
        _unsubscribe = State(initialValue: UnsubscribeModel(session: session, messageID: messageID))
    }

    var body: some View {
        // A VStack, not a Group: an empty Group drops its modifiers, and the check below would never run.
        VStack(spacing: 0) {
            if case .available(let name, _) = unsubscribe.availability {
                banner(name: name)
            }
        }
        .task(id: messageID) { await unsubscribe.check() }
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

    private func banner(name: String) -> some View {
        // Side by side the text and the action squeeze each other at accessibility sizes: stack them there.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return layout {
            Label("This message is from a mailing list.", systemImage: "envelope.badge")
                .font(TMTypography.secondary)
                .foregroundStyle(TMColor.secondaryLabel)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Unsubscribe") { confirmsUnsubscribe = true }
                .font(TMTypography.secondary.weight(.semibold))
                .disabled(unsubscribe.isWorking)
                .accessibilityHint(Text("Stops mail from \(name)"))
                .accessibilityIdentifier("unsubscribe-button")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(TMColor.secondaryBackground, in: .rect(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("unsubscribe-banner")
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
