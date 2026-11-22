import Foundation
import Synchronization
import TMModel
import TMNetworking
import TMServerAPI
@testable import TMFeatures

let driveBase = "/api/v1/drive"

/// Wraps the fake server: part uploads can be held until the task is cancelled, to keep an upload "in flight".
final class DriveHTTP: HTTPClient, Sendable {
    let base: FakeHTTP
    private let state = Mutex((hangs: false, hung: 0))

    init(base: FakeHTTP) {
        self.base = base
    }

    var hung: Int { state.withLock { $0.hung } }
    func hangPartUploads(_ hang: Bool) { state.withLock { $0.hangs = hang } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let hang = state.withLock { state -> Bool in
            let hang = request.method == .put && state.hangs
            if hang { state.hung += 1 }
            return hang
        }
        if hang { try await Task.sleep(for: .seconds(3600)) }
        return try await base.send(request)
    }
}

/// A session whose API calls go through ``DriveHTTP``; the profile is served from the fake server.
@MainActor
func driveSession(
    driveEnabled: Bool = true, scopes: [String] = ["jmap", "mail:extras", "settings", "contacts", "drive"], refresh: Bool = true
) async throws -> (session: AccountSession, http: DriveHTTP, fake: FakeHTTP) {
    let f = try await Fixture.make()
    f.http.json("GET", "/api/v1/me", profileJSON(scopes: scopes, driveEnabled: driveEnabled))
    let http = DriveHTTP(base: f.http)
    var services = f.session.services
    services.api = ServerAPIClient(
        baseURL: URL(string: "https://mail.example.test")!, credential: Credential(bearerKey: "ep_test_key"), http: http)
    services.http = http
    let session = AccountSession(account: f.session.account, credential: credential(), services: services)
    if refresh { await session.refreshProfile() }
    return (session, http, f.http)
}

func entryJSON(
    _ id: String, _ name: String, kind: String = "file", size: Int = 100, role: String = "owner", owner: String = "Anna",
    updated: String = "2026-11-02T10:00:00Z", trashed: Bool = false, parent: String? = nil, link: String? = nil,
    attachment: Bool = false, canDelete: Bool = true
) -> String {
    let source = attachment
        ? #","source":{"messageId":"m1","subject":"Scan","direction":"inbound","canDelete":\#(canDelete)}"# : ""
    return """
        {"id":"\(id)","kind":"\(kind)","name":"\(name)","size":\(size),"contentType":"application/octet-stream",
         "parentId":\(parent.map { "\"\($0)\"" } ?? "null"),"ownerId":"u1","ownerName":"\(owner)","ownerHasAvatar":false,
         "role":"\(role)","shared":false,"linkToken":\(link.map { "\"\($0)\"" } ?? "null"),
         "trashedAt":\(trashed ? "\"2026-11-03T10:00:00Z\"" : "null"),"updatedAt":"\(updated)"\(source)}
        """
}

func listingJSON(
    _ items: [String], role: String = "owner", path: String = "[]", used: Int = 5000, limit: String = "10000"
) -> String {
    #"{"items":[\#(items.joined(separator: ","))],"path":\#(path),"role":"\#(role)","storageUsed":\#(used),"storageLimit":\#(limit)}"#
}

func decodeEntry(_ json: String) throws -> DriveEntry {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(DriveEntry.self, from: Data(json.utf8))
}

func queryItems(_ request: HTTPRequest) -> [String: String] {
    let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
}

func jsonBody(_ request: HTTPRequest) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: request.body ?? Data())
    return object as? [String: Any] ?? [:]
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "drive-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
