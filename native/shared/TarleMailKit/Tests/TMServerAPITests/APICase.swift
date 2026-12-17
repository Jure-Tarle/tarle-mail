import Foundation
import Testing
import TMServerAPI

/// One endpoint call with the request the docs prescribe and a success answer copied from the docs or the route.
struct APICase: Sendable, CustomTestStringConvertible {
    var name: String
    var method: String
    /// Percent-encoded path.
    var path: String
    var query: [String: String] = [:]
    /// JSON the request body must equal; nil means no body.
    var body: String?
    var status = 200
    var response: String = #"{"ok":true}"#
    /// What the request's `idempotent` flag must be (retried on 502/503/504 and connection loss when true).
    var idempotent: Bool
    /// Performs the call and checks the decoded result.
    var run: @Sendable (ServerAPIClient) async throws -> Void

    var testDescription: String { name }
}

func date(_ iso: String) -> Date {
    try! Date(iso, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: iso.contains(".")))
}

let allCases: [APICase] = meCases + mailExtrasCases + mailExtrasCases2 + settingsCases + settingsCases2 + contactsCases + driveCases + agentCases
