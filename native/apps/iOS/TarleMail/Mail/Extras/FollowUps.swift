import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

extension FollowUpChoice {
    var title: LocalizedStringKey {
        switch self {
        case .tomorrow: "In 1 day"
        case .threeDays: "In 3 days"
        case .oneWeek: "In 1 week"
        case .twoWeeks: "In 2 weeks"
        }
    }

    var reminderTitle: LocalizedStringKey {
        switch self {
        case .tomorrow: "Remind Me in 1 Day"
        case .threeDays: "Remind Me in 3 Days"
        case .oneWeek: "Remind Me in 1 Week"
        case .twoWeeks: "Remind Me in 2 Weeks"
        }
    }
}

/// The due follow-ups as a list section. Each row opens the sent message; dismiss and remind-again are in the menu,
/// the swipe and the VoiceOver actions.
struct DueFollowUpsSection: View {
    let model: DueFollowUpsModel
    let style: MailRowStyle
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        if !model.items.isEmpty || model.failure != nil {
            Section {
                ForEach(model.items) { item in
                    row(item)
                }
                if let failure = model.failure, failure != .forbidden {
                    Button {
                        Task { await model.load() }
                    } label: {
                        Label {
                            Text(failure == .offline ? "Reminders need a connection. Try Again" : "Reminders could not be loaded. Try Again")
                        } icon: {
                            Image(systemName: failure == .offline ? "wifi.slash" : "exclamationmark.triangle")
                        }
                        .font(TMTypography.secondary)
                    }
                    .accessibilityIdentifier("followups-retry")
                }
            } header: {
                Text("Waiting for a Reply")
                    .accessibilityIdentifier("followups-header")
            }
        }
    }

    @ViewBuilder
    private func row(_ item: DueFollowUp) -> some View {
        let content = FollowUpRowContent(item: item, dismiss: { dismiss(item) }, snooze: { snooze(item, days: $0) })
        Group {
            switch style {
            case .push:
                NavigationLink(value: MailRoute.message(item.messageId)) { content }
            case .select:
                content.tag(item.messageId)
            }
        }
        .accessibilityIdentifier("followup-\(item.id)")
        .swipeActions(edge: .trailing) {
            Button {
                dismiss(item)
            } label: {
                Label("Dismiss", systemImage: "xmark.circle")
            }
            .tint(TMColor.secondaryLabel)
        }
        .accessibilityActions {
            Button("Dismiss") { dismiss(item) }
            ForEach(FollowUpChoice.allCases) { choice in
                Button {
                    snooze(item, days: choice.rawValue)
                } label: {
                    Text(choice.reminderTitle)
                }
            }
        }
    }

    private func dismiss(_ item: DueFollowUp) {
        Task { if let failure = await model.dismiss(item) { toasts.show(Toast(message: failure.userMessage)) } }
    }

    private func snooze(_ item: DueFollowUp, days: Int) {
        Task { if let failure = await model.snooze(item, days: days) { toasts.show(Toast(message: failure.userMessage)) } }
    }
}

private struct FollowUpRowContent: View {
    let item: DueFollowUp
    let dismiss: () -> Void
    let snooze: (Int) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bell.badge")
                .foregroundStyle(TMColor.warning)
                .frame(width: 32)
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
            Spacer(minLength: 0)
            Menu {
                Button(action: dismiss) {
                    Label("Dismiss", systemImage: "xmark.circle")
                }
                .accessibilityIdentifier("followup-dismiss")
                Divider()
                ForEach(FollowUpChoice.allCases) { choice in
                    Button {
                        snooze(choice.rawValue)
                    } label: {
                        Text(choice.reminderTitle)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Reminder options")
            .accessibilityIdentifier("followup-menu-\(item.id)")
        }
        .padding(.vertical, 2)
    }
}

/// "Remind me if there is no reply": the picker of the conversation menu.
struct FollowUpSheet: View {
    let onPick: (FollowUpChoice) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(FollowUpChoice.allCases) { choice in
                        Button {
                            dismiss()
                            onPick(choice)
                        } label: {
                            Label(choice.title, systemImage: "bell")
                        }
                        .accessibilityIdentifier("followup-choice-\(choice.rawValue)")
                    }
                } footer: {
                    Text("You get a reminder if nobody has replied by then.")
                }
            }
            .navigationTitle("Remind If No Reply")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium])
    }
}

extension FollowUpChoice {
    /// Arms the reminder on the sent message `messageID` and says so.
    @MainActor
    func arm(messageID: String, session: AccountSession, toasts: ToastCenter) async {
        if let failure = await arm(messageID: messageID, session: session) {
            toasts.show(Toast(message: failure.userMessage))
        } else {
            toasts.show(Toast(message: String(localized: "Reminder set")))
        }
    }
}
