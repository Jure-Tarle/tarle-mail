import SwiftUI
import TMDesign
import TMFeatures

/// Settings, Storage (plans/02 I7.1): how long and how much mail stays on this device, when attachments are fetched
/// ahead, what the cache uses, and a way to delete the local copy. Older mail stays on the server.
struct StorageSettingsView: View {
    let session: AccountSession
    @Environment(StoragePreferences.self) private var preferences
    @Environment(StorageManager.self) private var storage
    @State private var isConfirmingDelete = false
    @State private var isDeleting = false
    @State private var failure: String?

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Picker("Keep Mail For", selection: $preferences.keepDays) {
                    ForEach(StoragePreferences.dayChoices, id: \.self) { days in
                        Text("\(days) days").tag(days)
                    }
                }
                .accessibilityIdentifier("storage-days")
                Picker("Mails per Folder", selection: $preferences.maxCount) {
                    ForEach(StoragePreferences.countChoices, id: \.self) { count in
                        Text(count, format: .number).tag(count)
                    }
                }
                .accessibilityIdentifier("storage-count")
            } header: {
                Text("Mail on This Device")
            } footer: {
                Text("Older mail is removed from this device only. It stays on the server and loads again when you scroll to it.")
            }
            Section {
                Picker("Download Attachments Ahead", selection: $preferences.prefetch) {
                    ForEach(StoragePreferences.AttachmentPrefetch.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("storage-prefetch")
            } header: {
                Text("Attachments")
            } footer: {
                Text("Attachments of recent mail are downloaded before you open them, so they are there without a connection.")
            }
            Section {
                LabeledContent("Used") {
                    Text(Int64(storage.usage[session.id] ?? 0), format: .byteCount(style: .file))
                        .accessibilityIdentifier("storage-used")
                }
                Button("Delete Local Data…", role: .destructive) { isConfirmingDelete = true }
                    .disabled(isDeleting)
                    .accessibilityIdentifier("storage-delete")
            } footer: {
                Text("Removes the mail saved on this device. Messages waiting in the outbox stay, and the mail loads again from the server.")
            }
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(TMColor.danger)
                }
            }
        }
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete the mail saved on this device?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete Local Data", role: .destructive) { Task { await deleteLocalData() } }
                .accessibilityIdentifier("storage-delete-confirm")
        } message: {
            Text("The server keeps all of it. Unsent messages are not deleted.")
        }
        .task { storage.measure(session) }
        .onChange(of: preferences.keepDays) { Task { await storage.enforce(session, force: true) } }
        .onChange(of: preferences.maxCount) { Task { await storage.enforce(session, force: true) } }
    }

    private func deleteLocalData() async {
        isDeleting = true
        failure = nil
        do {
            try await storage.deleteLocalData(of: session)
        } catch {
            failure = LoadFailure(error).userMessage
        }
        isDeleting = false
    }
}
