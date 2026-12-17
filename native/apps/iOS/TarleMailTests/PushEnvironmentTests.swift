import Testing
import TMPush
@testable import TarleMail

/// The APNs environment the app reports must match the `aps-environment` entitlement it was signed with, not the build
/// configuration: a Release build signed with a development profile gets sandbox tokens, and a token reported as
/// production would be refused by APNs for every push.
@MainActor
@Suite("Push environment follows the signing")
struct PushEnvironmentTests {
    @Test func aDevelopmentEntitlementRegistersForTheSandbox() {
        #expect(PushRegistrar.apnsEnvironment(entitlement: "development") == .sandbox)
    }

    @Test func aProductionEntitlementRegistersForProduction() {
        #expect(PushRegistrar.apnsEnvironment(entitlement: "production") == .production)
    }

    @Test func withoutAValueTheSandboxIsAssumed() {
        #expect(PushRegistrar.apnsEnvironment(entitlement: nil) == .sandbox)
    }

    @Test func thisBuildNamesItsEnvironment() {
        #expect(PushRegistrar.entitlementInBuild != nil)
    }
}
