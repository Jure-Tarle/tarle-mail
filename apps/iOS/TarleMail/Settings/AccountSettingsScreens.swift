import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

// The account-wide screens of the settings sheet (plans/02 I6.7). Each loads its value from `/api/v1/settings` when it
// opens and saves a change at once. A screen is only linked when the key has the `settings` scope.

// MARK: General

struct GeneralSettingsView: View {
    let session: AccountSession
    @Environment(LocalPreferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Picker("Mark as Read", selection: $preferences.markRead) {
                    ForEach(LocalPreferences.MarkRead.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("pref-mark-read")
                Picker("Preview Lines", selection: $preferences.previewLines) {
                    ForEach(0...3, id: \.self) { Text($0, format: .number).tag($0) }
                }
                .accessibilityIdentifier("pref-preview-lines")
            } header: {
                Text("Message List")
            } footer: {
                Text("These two settings stay on this device.")
            }
            if session.features.settings {
                Section {
                    NavigationLink("Time Zone") { TimeZoneScreen(session: session) }
                        .accessibilityIdentifier("settings-time-zone")
                } footer: {
                    Text("Used for scheduled sending and reminders.")
                }
            }
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TimeZoneScreen: View {
    let session: AccountSession
    @State private var model: TimeZoneSettingsModel
    @State private var query = ""

    init(session: AccountSession) {
        self.session = session
        _model = State(initialValue: TimeZoneSettingsModel(session: session))
    }

    private var zones: [String] {
        let all = TimeZone.knownTimeZoneIdentifiers.sorted()
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(text) || $0.replacing("_", with: " ").localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        LoadablePane(model: model.loadable) { choice in
            List {
                Section {
                    row(title: String(localized: "Same as Device"), detail: TimeZone.current.identifier, selected: choice.identifier == nil, id: "device") {
                        set(nil)
                    }
                }
                Section {
                    ForEach(zones, id: \.self) { zone in
                        row(title: zone.replacing("_", with: " "), detail: nil, selected: choice.identifier == zone, id: zone) { set(zone) }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search Time Zones")
        }
        .navigationTitle("Time Zone")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(title: String, detail: String?, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: title)
                    if let detail {
                        Text(verbatim: detail).font(TMTypography.secondary).foregroundStyle(TMColor.secondaryLabel)
                    }
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(TMColor.accent).accessibilityLabel("Selected") }
            }
        }
        .foregroundStyle(TMColor.primaryLabel)
        .accessibilityIdentifier("zone-\(id)")
    }

    private func set(_ zone: String?) {
        Task { await model.set(zone) }
    }
}

// MARK: Reading

struct ReadingSettingsView: View {
    let session: AccountSession
    @Environment(LocalPreferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            if session.features.settings {
                Section {
                    NavigationLink("Remote Content") { RemoteContentScreen(session: session) }
                        .accessibilityIdentifier("settings-remote-content")
                } footer: {
                    Text("Images and other content from the sender are loaded through the server, so the sender does not see your device.")
                }
            }
            Section {
                Toggle("Show Conversations", isOn: $preferences.showsConversations)
                    .accessibilityIdentifier("pref-show-conversations")
            } footer: {
                Text("The message list shows one row per conversation, with the number of messages. This stays on this device.")
            }
            Section {
                Toggle("Open All Messages", isOn: $preferences.expandsAllMessages)
                    .accessibilityIdentifier("pref-expand-all")
            } header: {
                Text("Conversations")
            } footer: {
                Text("Off: a conversation opens with the message you chose and the newest one. This stays on this device.")
            }
        }
        .navigationTitle("Reading")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RemoteContentScreen: View {
    let session: AccountSession
    @State private var model: RemoteContentSettingsModel

    init(session: AccountSession) {
        self.session = session
        _model = State(initialValue: RemoteContentSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { state in
            Form {
                Section {
                    Picker(
                        "Load Remote Content",
                        selection: Binding(
                            get: { state.mode },
                            set: { mode in Task { await model.setMode(mode) } })
                    ) {
                        Text("Ask Each Time").tag(RemoteContentMode.ask)
                        Text("From Senders I Allow").tag(RemoteContentMode.newSender)
                        Text("Always").tag(RemoteContentMode.allow)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .accessibilityIdentifier("remote-mode")
                } footer: {
                    Text("Remote images can tell the sender that you opened a message.")
                }
                Section("Allowed Senders") {
                    if state.senders.isEmpty {
                        Text("No sender is allowed yet. Choose “Always for This Sender” on a message to add one.")
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                    }
                    ForEach(state.senders, id: \.self) { sender in
                        Text(verbatim: sender)
                            .swipeActions {
                                Button("Forget", role: .destructive) { forget(sender) }
                            }
                            .accessibilityActions { Button("Forget") { forget(sender) } }
                    }
                }
            }
        }
        .navigationTitle("Remote Content")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func forget(_ sender: String) {
        Task { await model.forget(sender) }
    }
}

// MARK: Compose

struct ComposeSettingsView: View {
    let session: AccountSession
    @Environment(LocalPreferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            if session.features.settings {
                Section {
                    NavigationLink("Sending") { SendingSettingsScreen(session: session) }
                        .accessibilityIdentifier("settings-sending")
                } footer: {
                    Text("How long you can take a message back, and whether sent mail tracks opens.")
                }
            }
            Section {
                Picker("Default Format", selection: $preferences.composeFormat) {
                    ForEach(LocalPreferences.ComposeFormat.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("pref-compose-format")
            } footer: {
                Text("New messages start in this format. This stays on this device.")
            }
            if session.features.extras {
                Section {
                    Picker("Remind If No Reply", selection: $preferences.replyReminder) {
                        ForEach(ReplyReminder.defaults, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("pref-reply-reminder")
                } footer: {
                    Text("New messages start with this reminder; you can change it in each message. If nobody has replied by then, the message comes back on top of All Inboxes.")
                }
                Section {
                    NavigationLink("Templates") { TemplatesView(session: session) }
                        .accessibilityIdentifier("settings-templates")
                }
            }
        }
        .navigationTitle("Compose")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SendingSettingsScreen: View {
    let session: AccountSession
    @State private var model: ComposeSettingsModel

    init(session: AccountSession) {
        self.session = session
        _model = State(initialValue: ComposeSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { settings in
            Form {
                Section {
                    Picker(
                        "Undo Send",
                        selection: Binding(
                            get: { settings.undoSendSeconds },
                            set: { seconds in Task { await model.setUndoSend(seconds: seconds) } })
                    ) {
                        Text("Off").tag(0)
                        ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                    }
                    .accessibilityIdentifier("undo-delay")
                } footer: {
                    Text("A sent message waits this long, so you can still take it back.")
                }
                Section {
                    Toggle(
                        "Track Opens by Default",
                        isOn: Binding(
                            get: { settings.trackOpensDefault },
                            set: { enabled in Task { await model.setTrackOpensDefault(enabled) } })
                    )
                    .accessibilityIdentifier("track-opens")
                } footer: {
                    Text("Tarle Mail adds a small image to the messages you send and tells you when it was loaded.")
                }
            }
        }
        .navigationTitle("Sending")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Forwarding

struct ForwardingSettingsView: View {
    let session: AccountSession
    @State private var model: ForwardingSettingsModel
    @State private var address = ""
    @State private var didLoad = false

    init(session: AccountSession) {
        self.session = session
        _model = State(initialValue: ForwardingSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { profile in
            Form {
                Section {
                    TextField("Forward to", text: $address)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(!profile.canForwardEmail)
                        .accessibilityIdentifier("forwarding-address")
                } footer: {
                    if profile.canForwardEmail {
                        Text("A copy of every message you receive goes to this address. Leave it empty to stop forwarding.")
                    } else {
                        Text("Forwarding needs a Pro or Team licence on the server.")
                    }
                }
                Section {
                    Button("Save") { Task { await model.save(address: address) } }
                        .disabled(!profile.canForwardEmail || address.trimmingCharacters(in: .whitespaces) == (profile.forwardingEmail ?? ""))
                        .accessibilityIdentifier("forwarding-save")
                }
            }
            .onAppear {
                if !didLoad {
                    didLoad = true
                    address = profile.forwardingEmail ?? ""
                }
            }
        }
        .navigationTitle("Forwarding")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Spam and Trash

struct SpamSettingsView: View {
    let session: AccountSession
    @State private var model: SpamSettingsModel

    init(session: AccountSession) {
        self.session = session
        _model = State(initialValue: SpamSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { enabled in
            Form {
                Section {
                    Toggle(
                        "Spam Protection",
                        isOn: Binding(
                            get: { enabled },
                            set: { value in Task { await model.set(value) } })
                    )
                    .accessibilityIdentifier("spam-toggle")
                } footer: {
                    Text("Moves mail that looks like spam to the Spam folder.")
                }
            }
        }
        .navigationTitle("Spam")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TrashSettingsView: View {
    let session: AccountSession
    @State private var model: TrashSettingsModel

    init(session: AccountSession) {
        self.session = session
        _model = State(initialValue: TrashSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { retention in
            Form {
                Section {
                    Picker(
                        "Empty Trash After",
                        selection: Binding(
                            get: { retention.days ?? 0 },
                            set: { days in Task { await model.set(days: days == 0 ? nil : days) } })
                    ) {
                        Text("Never").tag(0)
                        ForEach([7, 14, 30, 60, 90, 365], id: \.self) { Text("\($0) days").tag($0) }
                        if let days = retention.days, ![7, 14, 30, 60, 90, 365].contains(days) {
                            Text("\(days) days").tag(days)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .accessibilityIdentifier("trash-retention")
                } footer: {
                    Text("Messages in Trash are deleted for good after this time.")
                }
            }
        }
        .navigationTitle("Trash")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Devices

struct DevicesSettingsView: View {
    let session: AccountSession
    @State private var model: DevicesSettingsModel
    @State private var revoking: DeviceKey?

    init(session: AccountSession) {
        self.session = session
        _model = State(initialValue: DevicesSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { devices in
            if devices.isEmpty {
                EmptyStateView(title: "No devices", systemImage: "iphone", message: "Devices signed in to this account show up here.")
            } else {
                List {
                    Section {
                        ForEach(devices) { device in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(verbatim: device.name)
                                    if device.pushEnabled {
                                        Image(systemName: "bell.fill").foregroundStyle(TMColor.secondaryLabel).accessibilityLabel("Notifications on")
                                    }
                                }
                                Text(
                                    verbatim: device.lastUsedAt.map { String(localized: "Last used \($0.formatted(date: .abbreviated, time: .shortened))") }
                                        ?? String(localized: "Never used"))
                                    .font(TMTypography.secondary)
                                    .foregroundStyle(TMColor.secondaryLabel)
                            }
                            .accessibilityElement(children: .combine)
                            .swipeActions {
                                Button("Revoke", role: .destructive) { revoking = device }
                            }
                            .accessibilityActions { Button("Revoke") { revoking = device } }
                            .accessibilityIdentifier("device-\(device.id)")
                        }
                    } footer: {
                        Text("Revoking a device signs it out of Tarle Mail. Swipe a device to revoke it.")
                    }
                }
            }
        }
        .confirmationDialog(
            "Revoke this device?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            titleVisibility: .visible, presenting: revoking
        ) { device in
            Button("Revoke \(device.name)", role: .destructive) { Task { await model.revoke(device) } }
        } message: { _ in
            Text("If this is the device you are using now, you are signed out of it.")
        }
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Swipes and security (no server involved)

struct SwipeSettingsView: View {
    let session: AccountSession
    @Environment(LocalPreferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        let single = preferences.swipeLayout == .single
        Form {
            Section {
                ForEach(LocalPreferences.SwipeLayout.allCases) { layout in
                    Button {
                        preferences.swipeLayout = layout
                    } label: {
                        HStack {
                            Text(layout.title)
                                .foregroundStyle(TMColor.primaryLabel)
                            Spacer()
                            if preferences.swipeLayout == layout {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(TMColor.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(preferences.swipeLayout == layout ? .isSelected : [])
                    .accessibilityIdentifier("swipe-layout-\(layout.rawValue)")
                }
            } footer: {
                Text(single
                    ? "Swiping a message runs the action of that side at once."
                    : "A short swipe shows the actions, a long swipe runs the first one.")
            }
            Section {
                ForEach(0..<(single ? 1 : LocalPreferences.leadingSlots), id: \.self) { index in
                    picker(single ? "Action" : (index == 0 ? "First Action" : "Second Action"), selection: slot($preferences.leadingSwipes, index))
                }
            } header: {
                Text("Swipe Right")
            }
            Section {
                ForEach(0..<(single ? 1 : LocalPreferences.trailingSlots), id: \.self) { index in
                    picker(single ? "Action" : (index == 0 ? "First Action" : (index == 1 ? "Second Action" : "Third Action")), selection: slot($preferences.trailingSwipes, index))
                }
            } header: {
                Text("Swipe Left")
            }
            Section {
                Button("Reset to Defaults") { preferences.resetSwipes() }
                    .accessibilityIdentifier("swipe-reset")
            } footer: {
                Text("Every swipe is also in the message menu and in the VoiceOver actions. This stays on this device.")
            }
        }
        .navigationTitle("Swipe Actions")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func picker(_ title: LocalizedStringKey, selection: Binding<LocalPreferences.SwipeChoice>) -> some View {
        Picker(title, selection: selection) {
            ForEach(LocalPreferences.SwipeChoice.allCases.filter { ($0 != .snooze || session.features.extras) && ($0 != .replyWithAI || session.features.agent) }) { Text($0.title).tag($0) }
        }
    }

    private func slot(_ choices: Binding<[LocalPreferences.SwipeChoice]>, _ index: Int) -> Binding<LocalPreferences.SwipeChoice> {
        Binding(
            get: { choices.wrappedValue.indices.contains(index) ? choices.wrappedValue[index] : .none },
            set: { choices.wrappedValue[index] = $0 })
    }
}

/// Password, passkeys, two-factor codes and app passwords are managed in the web app; each row opens it in Safari.
struct SecuritySettingsView: View {
    let session: AccountSession

    // Web routes from src/app/(settings)/settings: password, passkeys and TOTP live on /settings/security.
    private func web(_ path: String) -> URL { session.account.serverURL.appending(path: path) }

    var body: some View {
        Form {
            Section {
                link("Password", systemImage: "key", path: "settings/security")
                link("Passkeys", systemImage: "person.badge.key", path: "settings/security")
                link("Two-Factor Code (TOTP)", systemImage: "lock.shield", path: "settings/security")
                link("App Passwords", systemImage: "rectangle.and.hand.point.up.left", path: "settings/app-passwords")
            } footer: {
                Text("These are set up in the Tarle Mail web app. They open in Safari.")
            }
        }
        .navigationTitle("Security")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func link(_ title: LocalizedStringKey, systemImage: String, path: String) -> some View {
        Link(destination: web(path)) {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                Image(systemName: "arrow.up.right.square").foregroundStyle(TMColor.secondaryLabel).accessibilityHidden(true)
            }
        }
        .accessibilityHint("Opens the web app in Safari")
    }
}
