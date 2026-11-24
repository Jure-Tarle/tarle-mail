import SwiftUI
import TMDesign
import TMFeatures

extension SnoozeOption {
    var title: LocalizedStringKey {
        switch kind {
        case .laterToday: "Later Today"
        case .tomorrow: "Tomorrow"
        case .weekend: "This Weekend"
        case .nextWeek: "Next Week"
        }
    }

    var systemImage: String {
        switch kind {
        case .laterToday: "sun.max"
        case .tomorrow: "sunrise"
        case .weekend: "figure.walk"
        case .nextWeek: "calendar"
        }
    }
}

/// The sheet behind the Snooze swipe and the conversation menu: suggested times and a date picker.
struct SnoozeSheet: View {
    let onPick: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var options = SnoozeOption.suggestions()
    @State private var isPickingDate = false
    @State private var date = Date.now.addingTimeInterval(3600 * 3)

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(options) { option in
                        Button {
                            dismiss()
                            onPick(option.date)
                        } label: {
                            HStack {
                                Label(option.title, systemImage: option.systemImage)
                                Spacer()
                                Text(verbatim: option.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(TMTypography.secondary)
                                    .foregroundStyle(TMColor.secondaryLabel)
                            }
                        }
                        .accessibilityIdentifier("snooze-\(option.id)")
                    }
                }
                Section {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy) { isPickingDate.toggle() }
                    } label: {
                        Label("Pick Date and Time…", systemImage: "calendar.badge.clock")
                    }
                    .accessibilityIdentifier("snooze-pick-date")
                    if isPickingDate {
                        DatePicker("Snooze until", selection: $date, in: Date.now.addingTimeInterval(60)..., displayedComponents: [.date, .hourAndMinute])
                            .datePickerStyle(.graphical)
                        Button("Snooze") {
                            dismiss()
                            onPick(date)
                        }
                        .accessibilityIdentifier("snooze-confirm")
                    }
                }
            }
            .navigationTitle("Snooze")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension SnoozeRunner {
    /// Hides the messages until `date`. The toast takes it back.
    static func snooze(_ ids: [String], until date: Date, session: AccountSession, toasts: ToastCenter) async {
        if let failure = await snooze(ids, until: date, session: session) {
            toasts.show(Toast(message: failure.userMessage))
            return
        }
        toasts.show(
            Toast(
                message: String(localized: "Snoozed until \(date.formatted(date: .abbreviated, time: .shortened))"), actionTitle: "Undo",
                action: {
                    Task {
                        await undoSnooze(ids, session: session)
                        await session.refresh()
                    }
                }))
        await session.refresh()
    }

    static func unsnooze(_ ids: [String], session: AccountSession, toasts: ToastCenter) async {
        if let failure = await unsnooze(ids, session: session) {
            toasts.show(Toast(message: failure.userMessage))
            return
        }
        toasts.show(Toast(message: String(localized: "Back in your inbox")))
        await session.refresh()
    }
}
