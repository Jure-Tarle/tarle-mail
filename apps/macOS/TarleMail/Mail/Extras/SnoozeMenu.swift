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

    var symbol: String {
        switch kind {
        case .laterToday: "sun.max"
        case .tomorrow: "sunrise"
        case .weekend: "figure.walk"
        case .nextWeek: "calendar"
        }
    }
}

/// The items of every Snooze menu (toolbar, Message menu, context menu): the suggested times and the date picker, or
/// "Unsnooze" in the Snoozed list. Disabled, never absent, so the menus keep their shape.
struct SnoozeMenuItems: View {
    let model: MailWindowModel
    var ids: Set<String>?

    var body: some View {
        if model.isSnoozedList {
            Button("Unsnooze", systemImage: "tray.and.arrow.up") { model.unsnooze(ids: ids) }
                .disabled(!model.unsnoozeAvailability(ids: ids).isEnabled)
                .accessibilityIdentifier("snooze.unsnooze")
        } else {
            let available = model.snoozeAvailability(ids: ids).isEnabled
            ForEach(SnoozeOption.suggestions()) { option in
                Button {
                    model.snooze(until: option.date, ids: ids)
                } label: {
                    Label {
                        Text("\(Text(option.title)) · \(option.date.formatted(date: .abbreviated, time: .shortened))")
                    } icon: {
                        Image(systemName: option.symbol)
                    }
                }
                .disabled(!available)
                .accessibilityIdentifier("snooze.\(option.id)")
            }
            Divider()
            Button("Pick Date and Time…", systemImage: "calendar.badge.clock") { model.beginPickingSnoozeDate(ids: ids) }
                .disabled(!available)
                .accessibilityIdentifier("snooze.pickDate")
        }
    }
}

/// The Snooze button of the toolbar: a menu with the suggestions, and the date picker as its popover.
struct SnoozeToolbarButton: View {
    @Bindable var model: MailWindowModel

    var body: some View {
        let availability = model.isSnoozedList ? model.unsnoozeAvailability() : model.snoozeAvailability()
        let title: LocalizedStringKey = model.isSnoozedList ? "Unsnooze" : "Snooze"
        Menu {
            SnoozeMenuItems(model: model)
        } label: {
            Label(title, systemImage: "moon.zzz")
        }
        .disabled(!availability.isEnabled)
        .help(availability.reason.map { Text(verbatim: $0) } ?? Text("Hide until later"))
        .popover(isPresented: $model.isPickingSnoozeDate, arrowEdge: .bottom) {
            SnoozeDatePopover(model: model)
        }
        .accessibilityIdentifier("toolbar.snooze")
    }
}

/// "Pick Date and Time…": a calendar and a time, from a minute from now on.
struct SnoozeDatePopover: View {
    let model: MailWindowModel
    @State private var date = Calendar.current.date(byAdding: .hour, value: 3, to: .now) ?? .now.addingTimeInterval(3 * 3600)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Snooze until").font(.headline)
            DatePicker("Snooze until", selection: $date, in: Date.now.addingTimeInterval(60)..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()
                .accessibilityIdentifier("snooze.date")
            HStack {
                Spacer()
                Button("Cancel") { model.isPickingSnoozeDate = false }
                    .keyboardShortcut(.cancelAction)
                Button("Snooze") {
                    model.isPickingSnoozeDate = false
                    model.snooze(until: date, ids: model.snoozeTargetIDs)
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("snooze.confirm")
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}
