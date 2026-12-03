import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// Review and send of an assistant draft: exactly what will be sent, with a warning for addresses the mailbox never
/// wrote to. Sending is only possible from here.
struct AgentReviewView: View {
    let model: AgentReviewModel
    let open: (AgentLink) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Review and Send")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark", role: .cancel) { dismiss() }
                            #if os(iOS)
                            .labelStyle(.iconOnly)
                            #endif
                    }
                    if case .ready = model.state {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Send") { Task { await model.send() } }
                                .accessibilityIdentifier("review-send")
                        }
                    }
                    if case .sending = model.state {
                        ToolbarItem(placement: .confirmationAction) {
                            ProgressView()
                        }
                    }
                }
        }
        .task { await model.load() }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            LoadingStateView()
        case .ready(let approval), .sending(let approval):
            if let snapshot = approval.snapshot {
                snapshotView(snapshot, approval: approval)
            }
        case .sent(let scheduled):
            EmptyStateView(
                title: scheduled ? "Scheduled" : "Sent", systemImage: "checkmark.circle",
                action: StateAction("Done") { dismiss() })
        case .outdated:
            EmptyStateView(
                title: "Draft Changed", systemImage: "arrow.triangle.2.circlepath",
                message: "The draft changed after this review began, or the review expired. Ask the assistant to send the current draft, or open it.",
                action: model.reviewedDraftID.map { id in StateAction("Open Draft") { open(.draft(id: id)) } })
        case .failed(let message):
            ErrorStateView(message: message) { Task { await model.load() } }
        }
    }

    private func snapshotView(_ snapshot: AgentSendSnapshot, approval: AgentApproval) -> some View {
        Form {
            if let failure = model.sendFailure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(TMColor.danger)
                }
            }
            if !approval.unfamiliarRecipients.isEmpty {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("This mailbox has never written to:")
                            Text(verbatim: approval.unfamiliarRecipients.joined(separator: ", "))
                                .fontWeight(.semibold)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(TMColor.warning)
                    }
                }
            }
            Section {
                field("From", snapshot.from)
                field("To", snapshot.to)
                if let cc = snapshot.cc, !cc.isEmpty { field("Cc", cc) }
                if let bcc = snapshot.bcc, !bcc.isEmpty { field("Bcc", bcc) }
                field("Subject", snapshot.subject.isEmpty ? String(localized: "(No Subject)") : snapshot.subject)
                if let scheduled = snapshot.scheduledAt.flatMap(Self.date) {
                    field("Send At", scheduled.formatted(date: .abbreviated, time: .shortened))
                }
            }
            Section("Message") {
                Text(verbatim: snapshot.text ?? "")
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !snapshot.attachments.isEmpty {
                Section("Attachments") {
                    ForEach(snapshot.attachments) { attachment in
                        LabeledContent {
                            Text(Int64(attachment.size), format: .byteCount(style: .file))
                        } label: {
                            Label(attachment.filename, systemImage: "paperclip")
                        }
                    }
                }
            }
            Section {
                Text("Expires \(approval.expiresAt.formatted(.relative(presentation: .named))).")
                    .font(TMTypography.timestamp)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
        }
        .formStyle(.grouped)
    }

    private func field(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(TMTypography.timestamp)
                .foregroundStyle(TMColor.secondaryLabel)
            Text(verbatim: value)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private static func date(_ iso: String) -> Date? {
        (try? Date(iso, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(iso, strategy: .iso8601))
    }
}
