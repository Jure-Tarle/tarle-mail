import SwiftUI
import TMDesign
import TMFeatures

/// One suggested time of the snooze sheet.
struct SnoozeOption: Identifiable, Equatable {
    enum Kind: String {
        case laterToday, tomorrow, weekend, nextWeek
    }

    let kind: Kind
    let date: Date

    var id: String { kind.rawValue }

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

    /// Later today (18:00, only while it is at least two hours away), tomorrow 08:00, Saturday 09:00 (not on a
    /// weekend) and Monday 08:00 (when that is not tomorrow).
    static func suggestions(now: Date = .now, calendar: Calendar = .current) -> [SnoozeOption] {
        var result: [SnoozeOption] = []
        if let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now), evening.timeIntervalSince(now) >= 2 * 3600 {
            result.append(SnoozeOption(kind: .laterToday, date: evening))
        }
        if let start = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)),
            let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: start)
        {
            result.append(SnoozeOption(kind: .tomorrow, date: morning))
        }
        let weekday = calendar.component(.weekday, from: now)
        if weekday != 7, weekday != 1,
            let saturday = calendar.nextDate(after: now, matching: DateComponents(hour: 9, minute: 0, weekday: 7), matchingPolicy: .nextTime)
        {
            result.append(SnoozeOption(kind: .weekend, date: saturday))
        }
        if let monday = calendar.nextDate(after: now, matching: DateComponents(hour: 8, minute: 0, weekday: 2), matchingPolicy: .nextTime),
            let tomorrowOption = result.first(where: { $0.kind == .tomorrow }), !calendar.isDate(monday, inSameDayAs: tomorrowOption.date)
        {
            result.append(SnoozeOption(kind: .nextWeek, date: monday))
        }
        return result
    }
}

/// The sheet behind the Snooze swipe and the conversation menu: suggested times and a date picker.
struct SnoozeSheet: View {
    let onPick: (Date) -> Void
    @Environment(\.dismiss) private var dismiss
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
                        withAnimation(.snappy) { isPickingDate.toggle() }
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

/// Snoozes and unsnoozes messages through the Tarle Mail extras and tells the user what happened.
@MainActor
enum SnoozeRunner {
    /// Hides the messages until `date`. The toast takes it back.
    static func snooze(_ ids: [String], until date: Date, session: AccountSession, toasts: ToastCenter) async {
        let api = session.services.api.mailExtras
        do {
            for id in ids { try await api.snooze(messageID: id, until: date) }
        } catch {
            toasts.show(Toast(message: LoadFailure(error).userMessage))
            return
        }
        toasts.show(
            Toast(
                message: String(localized: "Snoozed until \(date.formatted(date: .abbreviated, time: .shortened))"), actionTitle: "Undo",
                action: {
                    Task {
                        for id in ids { try? await api.clearSnooze(messageID: id) }
                        await session.refresh()
                    }
                }))
        await session.refresh()
    }

    static func unsnooze(_ ids: [String], session: AccountSession, toasts: ToastCenter) async {
        let api = session.services.api.mailExtras
        do {
            for id in ids { try await api.clearSnooze(messageID: id) }
        } catch {
            toasts.show(Toast(message: LoadFailure(error).userMessage))
            return
        }
        toasts.show(Toast(message: String(localized: "Back in your inbox")))
        await session.refresh()
    }
}
