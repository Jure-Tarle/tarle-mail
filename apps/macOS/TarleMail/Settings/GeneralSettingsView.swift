import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

/// Settings › General (plans/01 M6.7): when opening marks a message read and the preview lines stay on this Mac; the
/// time zone is the account's (`settings`).
struct GeneralSettingsView: View {
    let session: AccountSession?
    @AppStorage(LocalPreference.markReadKey) private var markRead = MarkReadSetting.afterOneSecond
    @AppStorage(LocalPreference.previewLinesKey) private var previewLines = 2

    var body: some View {
        Form {
            Section {
                Picker("Mark as read", selection: $markRead) {
                    ForEach(MarkReadSetting.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("settings.markRead")
                Picker("Preview lines", selection: $previewLines) {
                    ForEach(0...3, id: \.self) { Text($0, format: .number).tag($0) }
                }
                .accessibilityIdentifier("settings.previewLines")
            } header: {
                Text("Message list")
            } footer: {
                Text("These settings stay on this Mac.")
            }
            if let session, session.features.settings {
                TimeZoneSection(session: session)
                    .id(session.id)
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings.general")
    }
}

private struct TimeZoneSection: View {
    @State private var model: TimeZoneSettingsModel
    @State private var isPicking = false

    init(session: AccountSession) {
        _model = State(initialValue: TimeZoneSettingsModel(session: session))
    }

    var body: some View {
        Section {
            LoadablePane(model: model.loadable) { choice in
                LabeledContent("Time zone") {
                    Button {
                        isPicking = true
                    } label: {
                        Text(verbatim: choice.identifier.map { $0.replacing("_", with: " ") } ?? String(localized: "Same as this Mac"))
                    }
                    .popover(isPresented: $isPicking, arrowEdge: .bottom) {
                        TimeZonePicker(selected: choice.identifier) { zone in
                            isPicking = false
                            Task { await model.set(zone) }
                        }
                    }
                    .accessibilityIdentifier("settings.timeZone")
                }
            }
            .frame(minHeight: 28)
        } footer: {
            Text("Used for scheduled sending and reminders.")
        }
    }
}

private struct TimeZonePicker: View {
    let selected: String?
    let onPick: (String?) -> Void
    @State private var query = ""

    private var zones: [String] {
        let all = TimeZone.knownTimeZoneIdentifiers.sorted()
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? all : all.filter { $0.replacing("_", with: " ").localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search time zones", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(10)
                .accessibilityIdentifier("settings.timeZone.search")
            List {
                if query.isEmpty {
                    row(String(localized: "Same as this Mac"), detail: TimeZone.current.identifier, isSelected: selected == nil, id: "device") { onPick(nil) }
                }
                ForEach(zones, id: \.self) { zone in
                    row(zone.replacing("_", with: " "), detail: nil, isSelected: selected == zone, id: zone) { onPick(zone) }
                }
            }
            .listStyle(.plain)
        }
        .frame(width: 320, height: 380)
    }

    private func row(_ title: String, detail: String?, isSelected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: title)
                    if let detail {
                        Text(verbatim: detail).font(.footnote).foregroundStyle(TMColor.secondaryLabel)
                    }
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark").foregroundStyle(TMColor.accent).accessibilityLabel("Selected")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.timeZone.\(id)")
    }
}

/// Settings › Reading (plans/01 M6.7): what happens to remote content, and how conversations open.
struct ReadingSettingsView: View {
    let session: AccountSession?
    @AppStorage(LocalPreference.expandsAllKey) private var expandsAll = false

    var body: some View {
        Form {
            if let session, session.features.settings {
                RemoteContentSection(session: session)
                    .id(session.id)
            }
            Section {
                Toggle("Open all messages of a conversation", isOn: $expandsAll)
                    .accessibilityIdentifier("settings.expandAll")
            } header: {
                Text("Conversations")
            } footer: {
                Text("Off: a conversation opens with the message you chose and the newest one. This stays on this Mac.")
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings.reading")
    }
}

private struct RemoteContentSection: View {
    @State private var model: RemoteContentSettingsModel

    init(session: AccountSession) {
        _model = State(initialValue: RemoteContentSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { state in
            Section {
                Picker(
                    "Load remote content",
                    selection: Binding(get: { state.mode }, set: { mode in Task { await model.setMode(mode) } })
                ) {
                    Text("Ask each time").tag(RemoteContentMode.ask)
                    Text("From senders I allow").tag(RemoteContentMode.newSender)
                    Text("Always").tag(RemoteContentMode.allow)
                }
                .pickerStyle(.radioGroup)
                .accessibilityIdentifier("settings.remoteMode")
            } header: {
                Text("Remote content")
            } footer: {
                Text("Remote images can tell the sender that you opened a message. They load through your Tarle Mail server, so the sender does not see your Mac.")
            }
            Section("Allowed senders") {
                if state.senders.isEmpty {
                    Text("No sender is allowed yet. Choose “Always for Sender” on a message to add one.")
                        .font(.footnote)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
                ForEach(state.senders, id: \.self) { sender in
                    HStack {
                        Text(verbatim: sender)
                        Spacer()
                        Button("Forget") { Task { await model.forget(sender) } }
                            .accessibilityIdentifier("settings.forget.\(sender)")
                    }
                }
            }
        }
    }
}
