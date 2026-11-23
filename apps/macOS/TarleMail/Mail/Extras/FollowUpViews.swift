import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

extension FollowUpChoice {
    /// "In 3 days": how long to wait for a reply.
    var title: LocalizedStringKey {
        switch self {
        case .tomorrow: "In 1 day"
        case .threeDays: "In 3 days"
        case .oneWeek: "In 1 week"
        case .twoWeeks: "In 2 weeks"
        }
    }

    /// "Remind me in 3 days": what a reminder that came due offers to wait for again.
    var reminderTitle: LocalizedStringKey {
        switch self {
        case .tomorrow: "Remind Me in 1 Day"
        case .threeDays: "Remind Me in 3 Days"
        case .oneWeek: "Remind Me in 1 Week"
        case .twoWeeks: "Remind Me in 2 Weeks"
        }
    }
}

/// "Remind If No Reply" for the message that is open: the Message menu uses it. Only sent messages wait for a reply.
struct FollowUpMenuItems: View {
    let model: MailWindowModel

    var body: some View {
        ForEach(FollowUpChoice.allCases) { choice in
            Button(choice.title) { model.remind(choice) }
                .accessibilityIdentifier("followup.choice.\(choice.rawValue)")
        }
    }
}

/// The reminders that came due without a reply, as the first section of All Inboxes (plans/01 M6.2). A row opens the
/// sent message; Dismiss and Remind Again are on the row and in its context menu.
struct DueFollowUpsSection: View {
    let model: MailWindowModel
    let followUps: DueFollowUpsModel

    var body: some View {
        if !followUps.items.isEmpty || shownFailure != nil {
            Section {
                ForEach(followUps.items) { item in
                    FollowUpRow(model: model, item: item)
                        .tag(item.messageId)
                }
                if let failure = shownFailure {
                    HStack {
                        Image(systemName: failure == .offline ? "wifi.slash" : "exclamationmark.triangle")
                            .accessibilityHidden(true)
                        Text(failure == .offline ? "Reminders need a connection." : "Reminders could not be loaded.")
                        Spacer(minLength: 4)
                        Button("Try Again") { Task { await followUps.load() } }
                            .controlSize(.small)
                            .accessibilityIdentifier("followups.retry")
                    }
                    .font(.footnote)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .selectionDisabled()
                }
            } header: {
                Text("Waiting for a Reply")
                    .accessibilityIdentifier("followups.header")
            }
            .accessibilityIdentifier("followups")
        }
    }

    /// A key without the permission is not told about reminders at all.
    private var shownFailure: LoadFailure? {
        guard let failure = followUps.failure, failure != .forbidden else { return nil }
        return failure
    }
}

private struct FollowUpRow: View {
    let model: MailWindowModel
    let item: DueFollowUp

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "bell.badge")
                .foregroundStyle(TMColor.warning)
                .frame(width: 32)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.subject?.isEmpty == false ? item.subject ?? "" : String(localized: "(No subject)"))
                    .font(TMTypography.subject.weight(.semibold))
                    .lineLimit(1)
                Text("No reply from \(item.toAddr)")
                    .font(TMTypography.secondary)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .lineLimit(1)
                Text("Sent \(item.sentAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(TMTypography.timestamp)
                    .foregroundStyle(TMColor.secondaryLabel)
            }
            Spacer(minLength: 4)
            Menu {
                actions
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Reminder options")
            .accessibilityIdentifier("followup.menu.\(item.id)")
        }
        .padding(.vertical, 4)
        .contextMenu { actions }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("followup.\(item.id)")
    }

    @ViewBuilder
    private var actions: some View {
        Button("Dismiss", systemImage: "xmark.circle") { model.dismiss(item) }
            .accessibilityIdentifier("followup.dismiss")
        Divider()
        ForEach(FollowUpChoice.allCases) { choice in
            Button(choice.reminderTitle) { model.remindAgain(item, days: choice.rawValue) }
        }
    }
}
