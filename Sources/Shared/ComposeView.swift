import SwiftUI

struct ComposeView: View {
    @EnvironmentObject private var store: MailStore
    @Environment(\.dismiss) private var dismiss
    @State private var from = ""
    @State private var to = ""
    @State private var subject = ""
    @State private var body = ""

    var content: some View {
        NavigationStack {
            Form {
                Picker("Von", selection: $from) {
                    ForEach(store.identities) { identity in
                        Text(identity.email).tag(identity.email)
                    }
                }
                TextField("An", text: $to).textContentType(.emailAddress)
                TextField("Betreff", text: $subject)
                Section("Nachricht") {
                    TextEditor(text: $body)
                        .frame(minHeight: 220)
                        .accessibilityLabel("Nachrichtentext")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Neue Nachricht")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Senden") {
                        Task {
                            if await store.send(from: from, to: to, subject: subject, text: body) {
                                dismiss()
                            }
                        }
                    }
                    .disabled(store.isBusy || from.isEmpty || !to.contains("@") || body.isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .onAppear { from = store.identities.first?.email ?? "" }
    }

    var body: some View {
        #if os(macOS)
        content.frame(minWidth: 480, minHeight: 440)
        #else
        content
        #endif
    }
}
