import SwiftUI
import TMDesign
import TMFeatures

/// Settings › Storage (plans/01 M7.1): how much mail each folder keeps on this Mac, what the cache takes, and "Delete
/// local data", which keeps the sign-in and the actions waiting in the outbox.
struct StorageSettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(LocalDataLimits.keepDaysKey) private var keepDays = LocalDataLimits.standard.keepDays
    @AppStorage(LocalDataLimits.maxCountKey) private var maxCount = LocalDataLimits.standard.maxCount

    var body: some View {
        Form {
            Section {
                Picker("Keep messages for", selection: $keepDays) {
                    ForEach(choices(LocalDataLimits.dayChoices, current: keepDays), id: \.self) { days in
                        Text("\(days) days").tag(days)
                    }
                }
                .accessibilityIdentifier("settings.storage.days")
                Picker("Keep at most", selection: $maxCount) {
                    ForEach(choices(LocalDataLimits.countChoices, current: maxCount), id: \.self) { count in
                        Text("\(count) messages per folder").tag(count)
                    }
                }
                .accessibilityIdentifier("settings.storage.count")
            } header: {
                Text("Limits for each folder")
            } footer: {
                Text("Older and surplus messages leave this Mac only. They stay on the server and load again when you scroll or search.")
            }
            Section {
                ForEach(app.environment.sessions) { session in
                    AccountStorageRow(
                        model: StorageModel(session: session, directory: app.environment.configuration.directory(for: session.id)))
                        .id(session.id)
                }
            } header: {
                Text("Local data")
            } footer: {
                Text("Deleting local data keeps your sign-in and the actions waiting in the outbox. Mail loads again from the server.")
            }
        }
        .formStyle(.grouped)
        .onChange(of: keepDays) { enforceNow() }
        .onChange(of: maxCount) { enforceNow() }
        .accessibilityIdentifier("settings.storage")
    }

    /// A value an older version saved stays selectable.
    private func choices(_ standard: [Int], current: Int) -> [Int] {
        standard.contains(current) ? standard : (standard + [current]).sorted()
    }

    private func enforceNow() {
        let sessions = app.environment.sessions
        let retention = app.retention
        Task {
            for session in sessions { await retention.enforceIfDue(session, force: true) }
        }
    }
}

private struct AccountStorageRow: View {
    @State var model: StorageModel
    @State private var asksToDelete = false

    init(model: StorageModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        LabeledContent {
            Button("Delete Local Data…", role: .destructive) { asksToDelete = true }
                .disabled(model.isDeleting)
                .accessibilityIdentifier("settings.storage.delete")
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.session.account.email)
                Text("\(model.messageCount) messages, \(model.diskBytes.formatted(.byteCount(style: .file)))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let failure = model.failure {
                    Text(verbatim: failure)
                        .font(.footnote)
                        .foregroundStyle(TMColor.danger)
                }
            }
        }
        .task { await model.follow() }
        .confirmationDialog(
            "Delete the local data of “\(model.session.account.email)”?", isPresented: $asksToDelete, titleVisibility: .visible
        ) {
            Button("Delete Local Data", role: .destructive) { Task { await model.deleteLocalData() } }
                .accessibilityIdentifier("settings.storage.confirm")
        } message: {
            Text("The cached messages are removed from this Mac and load again from the server. You stay signed in.")
        }
    }
}
