import Foundation
import Observation
import TMAuth
import TMFeatures
import TMModel
import TMPush
import UIKit

/// Registers this device for push (plans/02 I7.3): asks APNs for a token, creates the device key (Secure Enclave where
/// there is one) and tells the server of each account both through `PUT /api/mobile/push`. The extension decrypts the
/// previews that come back with that key.
///
/// It does nothing until the build says push is possible (`TMPushRegistration` in the Info.plist): that needs the push
/// server (plans/05 B10) and a developer team for the `aps-environment` entitlement, neither of which exists yet. Until
/// then, new mail is announced by local notifications from the sync (``NewMailNotifier``). The server answers every
/// registration with `deliverable`; a server without APNs secrets answers false and the screen then says push is off.
@MainActor
@Observable
final class PushRegistrar {
    /// Whether the server of an account delivers push, as of the last registration.
    private(set) var deliverable: [AccountID: Bool] = [:]

    static var isConfiguredInBuild: Bool {
        Bundle.main.object(forInfoDictionaryKey: "TMPushRegistration") as? Bool ?? false
    }

    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private let preferences: NotificationPreferences
    @ObservationIgnored private let isConfigured: Bool
    @ObservationIgnored private let keys: PushKeyProvider
    @ObservationIgnored private let askForToken: @MainActor () -> Void
    @ObservationIgnored private let topic: String

    init(
        environment: AppEnvironment, preferences: NotificationPreferences, isConfigured: Bool = PushRegistrar.isConfiguredInBuild,
        keys: PushKeyProvider = PushKeyProvider(store: KeychainPushKeyStore(accessGroup: PushAppGroup.keychainAccessGroup)),
        topic: String = Bundle.main.bundleIdentifier ?? "com.tarle.mail.ios",
        askForToken: @escaping @MainActor () -> Void = { UIApplication.shared.registerForRemoteNotifications() }
    ) {
        self.environment = environment
        self.preferences = preferences
        self.isConfigured = isConfigured
        self.keys = keys
        self.topic = topic
        self.askForToken = askForToken
    }

    /// True when this build and server can deliver push to this device; the settings screen shows it.
    var isAvailable: Bool { isConfigured }

    /// At every start: while the user wants notifications, ask APNs for the token again. It can change at any time, and
    /// `didRegisterForRemoteNotifications` then hands it to ``register(token:)``.
    func syncAtLaunch() async {
        guard isConfigured else { return }
        await preferences.refreshAuthorization()
        guard preferences.isDeliverable else { return }
        askForToken()
    }

    /// Sends the token and the public key of the device key to every account's server.
    func register(token: Data) async {
        guard isConfigured, preferences.isDeliverable else { return }
        let hex = PushRegistration.hexToken(from: token)
        let publicKey = try? keys.publicKeyBase64()
        for session in environment.sessions {
            guard let credential = try? environment.configuration.credentials.load(for: session.id) else { continue }
            let client = PushRegistrationClient(
                baseURL: credential.serverURL, credential: credential.bearer, http: environment.configuration.http)
            let registration = PushRegistration(
                token: hex, environment: Self.apnsEnvironment, topic: topic, publicKey: publicKey,
                previews: preferences.showsPreviews, accountRef: session.id.rawValue)
            if let result = try? await client.register(registration) { deliverable[session.id] = result.deliverable }
        }
    }

    /// Removes the registrations, for example when the user turns notifications off.
    func unregisterAll() async {
        guard isConfigured else { return }
        for session in environment.sessions {
            guard let credential = try? environment.configuration.credentials.load(for: session.id) else { continue }
            try? await PushRegistrationClient(
                baseURL: credential.serverURL, credential: credential.bearer, http: environment.configuration.http
            ).unregister()
            deliverable[session.id] = nil
        }
    }

    /// The APNs environment of this build, read from what it was signed with (`TMAPSEnvironment` in the Info.plist is the
    /// same build setting as the `aps-environment` entitlement). A build signed with a development profile gets sandbox
    /// tokens even in the Release configuration; reporting such a token as production makes APNs refuse every push.
    private static var apnsEnvironment: PushEnvironment {
        apnsEnvironment(entitlement: entitlementInBuild)
    }

    static var entitlementInBuild: String? {
        Bundle.main.object(forInfoDictionaryKey: "TMAPSEnvironment") as? String
    }

    static func apnsEnvironment(entitlement: String?) -> PushEnvironment {
        entitlement == "production" ? .production : .sandbox
    }
}
