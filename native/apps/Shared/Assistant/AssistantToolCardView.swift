import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// One tool call in the assistant chat: what it did, the mail it found, and the buttons for what needs the user
/// (confirm an action, review and send a draft, open a mail).
struct AssistantToolCardView: View {
    let card: AgentChatModel.ToolCard
    let confirm: () -> Void
    let review: (AgentReviewTarget) -> Void
    let open: (AgentLink) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if card.state == .running {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: card.state == .failed ? "exclamationmark.triangle" : card.symbol)
                        .foregroundStyle(card.state == .failed ? TMColor.danger : TMColor.accent)
                        .accessibilityHidden(true)
                }
                Text(card.title)
                    .font(TMTypography.secondary.weight(.semibold))
            }
            if card.state == .failed, let message = card.result?.error ?? card.result?.message {
                Text(verbatim: message)
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.danger)
            }
            if let emails = card.result?.emails, !emails.isEmpty {
                ForEach(emails.prefix(5)) { email in
                    Button {
                        open(.message(id: email.id))
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: email.subject?.isEmpty == false ? email.subject! : String(localized: "(No Subject)"))
                                .font(TMTypography.secondary.weight(.medium))
                                .lineLimit(1)
                            if let from = email.from {
                                Text(verbatim: from)
                                    .font(TMTypography.timestamp)
                                    .foregroundStyle(TMColor.secondaryLabel)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if emails.count > 5 {
                    Text("and \(emails.count - 5) more")
                        .font(TMTypography.timestamp)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
            }
            if let visual = card.result?.visual {
                AssistantVisualView(visual: visual)
            }
            actions
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TMColor.secondaryBackground, in: RoundedRectangle(cornerRadius: 12))
        .controlSize(.small)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var actions: some View {
        switch card.confirmation {
        case .waiting:
            HStack {
                Button(role: card.name == "discard_draft" ? .destructive : nil, action: confirm) {
                    Text(confirmTitle)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("assistant-confirm")
                if let id = card.result?.emailID {
                    Button("Show Mail") { open(.message(id: id)) }
                        .buttonStyle(.bordered)
                }
            }
        case .confirming:
            ProgressView().controlSize(.small)
        case .confirmed:
            Label("Done", systemImage: "checkmark.circle.fill")
                .font(TMTypography.secondary)
                .foregroundStyle(.green)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: message)
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.danger)
                Button("Try Again", action: confirm)
                    .buttonStyle(.bordered)
            }
        case .none:
            if let target = card.review {
                HStack {
                    Button {
                        review(target)
                    } label: {
                        Label("Review and Send", systemImage: "paperplane")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("assistant-review")
                    if let draft = card.draft {
                        Button("Open Draft") { open(.draft(id: draft.id)) }
                            .buttonStyle(.bordered)
                    }
                }
            } else if let composer = card.result?.composerURL, card.state == .complete {
                Button("Open") { open(AgentLink(path: composer)) }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var confirmTitle: LocalizedStringKey {
        switch card.name {
        case "move_email", "move_emails": "Move"
        case "mark_email_read": card.result?.read == false ? "Mark as Unread" : "Mark as Read"
        case "discard_draft": "Discard Draft"
        default: "Confirm"
        }
    }
}

/// A chart or table the assistant drew (`show_visual`), as a plain table: values stay readable for VoiceOver.
struct AssistantVisualView: View {
    let visual: AgentVisual

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let caption = visual.caption {
                Text(verbatim: caption)
                    .font(TMTypography.timestamp)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            switch visual.kind {
            case .table:
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    if let columns = visual.columns {
                        GridRow {
                            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                                Text(verbatim: column).font(TMTypography.timestamp.weight(.semibold))
                            }
                        }
                    }
                    ForEach(Array((visual.rows ?? []).prefix(20).enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(verbatim: Self.text(cell)).font(TMTypography.timestamp)
                            }
                        }
                    }
                }
            case .bar, .line:
                let labels = visual.labels ?? []
                ForEach(visual.series ?? [], id: \.name) { series in
                    if (visual.series?.count ?? 0) > 1 {
                        Text(verbatim: series.name).font(TMTypography.timestamp.weight(.semibold))
                    }
                    let top = max(series.values.max() ?? 1, 1)
                    ForEach(Array(series.values.prefix(20).enumerated()), id: \.offset) { index, value in
                        HStack(spacing: 6) {
                            Text(verbatim: index < labels.count ? labels[index] : "\(index + 1)")
                                .font(TMTypography.timestamp)
                                .frame(width: 90, alignment: .leading)
                                .lineLimit(1)
                            GeometryReader { geometry in
                                Capsule()
                                    .fill(TMColor.accent)
                                    .frame(width: max(2, geometry.size.width * value / top))
                            }
                            .frame(height: 8)
                            Text(verbatim: value.formatted() + (visual.unit.map { " \($0)" } ?? ""))
                                .font(TMTypography.timestamp)
                                .monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private static func text(_ cell: AgentVisual.Cell) -> String {
        switch cell {
        case .text(let text): text
        case .number(let number): number.formatted()
        }
    }
}
