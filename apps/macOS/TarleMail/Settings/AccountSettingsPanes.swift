import SwiftUI
import TMDesign
import TMFeatures
import TMServerAPI

// The account-wide panes of the Settings window that the server holds (plans/01 M6.7). Each loads its value from
// `/api/v1/settings` when it opens and saves a change at once.

// MARK: Forwarding

struct ForwardingSettingsPane: View {
    @State private var model: ForwardingSettingsModel
    @State private var address = ""
    @State private var didLoad = false
    @State private var saved = 0

    init(session: AccountSession) {
        _model = State(initialValue: ForwardingSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { profile in
            Form {
                Section {
                    TextField("Forward to", text: $address)
                        .textContentType(.emailAddress)
                        .autocorrectionDisabled()
                        .disabled(!profile.canForwardEmail)
                        .accessibilityIdentifier("settings.forwarding.address")
                } footer: {
                    if profile.canForwardEmail {
                        Text("A copy of every message you receive goes to this address. Leave it empty to stop forwarding.")
                    } else {
                        Text("Forwarding needs a Pro or Team licence on the server.")
                    }
                }
                Section {
                    HStack {
                        SavedBadge(count: saved)
                        Spacer()
                        Button("Save") {
                            Task { if await model.save(address: address) { saved += 1 } }
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!profile.canForwardEmail || address.trimmingCharacters(in: .whitespaces) == (profile.forwardingEmail ?? ""))
                        .accessibilityIdentifier("settings.forwarding.save")
                    }
                }
            }
            .formStyle(.grouped)
            .onAppear {
                if !didLoad {
                    didLoad = true
                    address = profile.forwardingEmail ?? ""
                }
            }
        }
        .accessibilityIdentifier("settings.forwarding")
    }
}

// MARK: Spam and Trash

struct SpamAndTrashSettingsPane: View {
    @State private var spam: SpamSettingsModel
    @State private var trash: TrashSettingsModel

    init(session: AccountSession) {
        _spam = State(initialValue: SpamSettingsModel(session: session))
        _trash = State(initialValue: TrashSettingsModel(session: session))
    }

    var body: some View {
        Form {
            LoadablePane(model: spam.loadable) { enabled in
                Section {
                    Toggle(
                        "Spam protection",
                        isOn: Binding(get: { enabled }, set: { value in Task { await spam.set(value) } })
                    )
                    .accessibilityIdentifier("settings.spam")
                } header: {
                    Text("Spam")
                } footer: {
                    Text("Moves mail that looks like spam to the Spam folder.")
                }
            }
            LoadablePane(model: trash.loadable) { retention in
                Section {
                    Picker(
                        "Empty Trash after",
                        selection: Binding(get: { retention.days ?? 0 }, set: { days in Task { await trash.set(days: days == 0 ? nil : days) } })
                    ) {
                        Text("Never").tag(0)
                        ForEach(Self.choices, id: \.self) { Text("\($0) days").tag($0) }
                        if let days = retention.days, !Self.choices.contains(days) {
                            Text("\(days) days").tag(days)
                        }
                    }
                    .accessibilityIdentifier("settings.trashRetention")
                } header: {
                    Text("Trash")
                } footer: {
                    Text("Messages in Trash are deleted for good after this time.")
                }
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings.spamAndTrash")
    }

    static let choices = [7, 14, 30, 60, 90, 365]
}

// MARK: Devices

struct DevicesSettingsPane: View {
    @State private var model: DevicesSettingsModel
    @State private var revoking: DeviceKey?

    init(session: AccountSession) {
        _model = State(initialValue: DevicesSettingsModel(session: session))
    }

    var body: some View {
        LoadablePane(model: model.loadable) { devices in
            if devices.isEmpty {
                EmptyStateView(title: "No devices", systemImage: "laptopcomputer.and.iphone", message: "Devices signed in to this account show up here.")
            } else {
                Form {
                    Section {
                        ForEach(devices) { device in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(verbatim: device.name)
                                        if device.pushEnabled {
                                            Image(systemName: "bell.fill")
                                                .foregroundStyle(TMColor.secondaryLabel)
                                                .accessibilityLabel("Notifications on")
                                        }
                                    }
                                    Text(
                                        verbatim: device.lastUsedAt.map { String(localized: "Last used \($0.formatted(date: .abbreviated, time: .shortened))") }
                                            ?? String(localized: "Never used")
                                    )
                                    .font(.footnote)
                                    .foregroundStyle(TMColor.secondaryLabel)
                                }
                                Spacer()
                                Button("Revoke…", role: .destructive) { revoking = device }
                                    .accessibilityIdentifier("settings.device.revoke.\(device.id)")
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("settings.device.\(device.id)")
                        }
                    } footer: {
                        Text("Revoking a device signs it out of Tarle Mail.")
                    }
                }
                .formStyle(.grouped)
            }
        }
        .confirmationDialog(
            "Revoke this device?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            titleVisibility: .visible, presenting: revoking
        ) { device in
            Button("Revoke \(device.name)", role: .destructive) { Task { await model.revoke(device) } }
                .accessibilityIdentifier("settings.device.confirmRevoke")
        } message: { _ in
            Text("If this is the device you are using now, you are signed out of it.")
        }
        .accessibilityIdentifier("settings.devices")
    }
}

// MARK: Security

/// Password, passkeys, two-factor codes and app passwords are managed in the web app (`src/app/(settings)/settings`):
/// password, passkeys and TOTP live on `/settings/security`, app passwords on `/settings/app-passwords`.
enum SecurityLink: CaseIterable, Identifiable {
    case password, passkeys, totp, appPasswords

    var id: Self { self }

    var path: String {
        switch self {
        case .password, .passkeys, .totp: "settings/security"
        case .appPasswords: "settings/app-passwords"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .password: "Password"
        case .passkeys: "Passkeys"
        case .totp: "Two-factor code (TOTP)"
        case .appPasswords: "App passwords"
        }
    }

    var symbol: String {
        switch self {
        case .password: "key"
        case .passkeys: "person.badge.key"
        case .totp: "lock.shield"
        case .appPasswords: "rectangle.and.hand.point.up.left"
        }
    }

    func url(server: URL) -> URL {
        server.appending(path: path)
    }
}

struct SecuritySettingsPane: View {
    let session: AccountSession
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                ForEach(SecurityLink.allCases) { link in
                    Button {
                        openURL(link.url(server: session.account.serverURL))
                    } label: {
                        HStack {
                            Label(link.title, systemImage: link.symbol)
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(TMColor.secondaryLabel)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the web app in your browser")
                    .accessibilityIdentifier("settings.security.\(String(describing: link))")
                }
            } footer: {
                Text("These are set up in the Tarle Mail web app. They open in your browser.")
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings.security")
    }
}
