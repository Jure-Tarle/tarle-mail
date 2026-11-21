import SwiftUI

struct SignInView: View {
    @EnvironmentObject private var store: MailStore
    @State private var server = ""
    @State private var email = ""
    @State private var appPassword = ""

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "envelope.badge.shield.half.filled")
                .font(.system(size: 50))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Tarle Mail").font(.largeTitle.bold())
                Text("Verbinde deine native App mit dem eigenen Mailserver.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Form {
                TextField("Serveradresse, z. B. https://mail.example.com", text: $server)
                    .textContentType(.URL)
                TextField("E-Mail-Adresse", text: $email)
                    .textContentType(.emailAddress)
                SecureField("JMAP-App-Passwort", text: $appPassword)
                    .textContentType(.password)
            }
            .formStyle(.grouped)

            Text("Das App-Passwort kannst du in Tarle Mail unter Einstellungen, Konto, App-Passwörter erzeugen. Es bleibt im Geräte-Keychain.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                Task { await store.signIn(server: server, email: email, appPassword: appPassword) }
            } label: {
                if store.isBusy { ProgressView().frame(maxWidth: .infinity) }
                else { Text("Verbinden").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isBusy || server.isEmpty || email.isEmpty || appPassword.isEmpty)
        }
        .padding(24)
        .frame(maxWidth: 500)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            server = store.serverAddress
            email = store.accountEmail
        }
    }
}
