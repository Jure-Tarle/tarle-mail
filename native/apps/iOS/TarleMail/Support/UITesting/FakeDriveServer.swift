#if DEBUG
import Foundation
import Synchronization
import TMNetworking

/// The Drive routes of the fake server for the UI tests (`/api/v1/drive/**`, docs/native-api-b6.md; the logic follows the
/// macOS app's fake): listing with views, folders,
/// rename, trash, bulk, shares, public link, resumable upload in parts, and content with `Range`. State lives in
/// memory for the life of one fake server, so a test sees what it uploaded.
///
/// Fixed data the tests rely on: My Files holds the folders `Projects` and `Photos` and the files `Report.pdf` and
/// `notes.txt`; `Projects` holds `plan.txt`. "Shared with me" holds the folder `Team Docs` and `Budget.xlsx`, both
/// from Grace (read only). The attachments view holds `invoice-2026-11.pdf`; the trash holds `old-draft.txt`.
/// A file whose name contains `quota` is refused with 413 when its upload starts.
final class FakeDrive: Sendable {
    static let me = "u-ada@example.com"
    static let partSize = 1024 * 1024
    static let storageLimit: Int64 = 1_000_000_000

    private struct Item {
        var id: String
        var isFolder: Bool
        var name: String
        var contentType: String
        var parentId: String?
        var ownerId: String
        var ownerName: String
        var role: String
        var shared: Bool
        var linkToken: String?
        var trashedAt: Date?
        var updatedAt: Date
        var source: (subject: String, canDelete: Bool)?
        var data: Data
    }

    private struct Share {
        var id: String
        var email: String
        var name: String
        var role: String
    }

    private struct Upload {
        var name: String
        var size: Int64
        var contentType: String?
        var parentId: String?
        var fingerprint: String?
        var parts: [Int: Data] = [:]
    }

    private struct State {
        var items: [Item]
        var shares: [String: [Share]] = [:]
        var uploads: [String: Upload] = [:]
        var counter = 100
    }

    private let state: Mutex<State>

    init() {
        let now = Date.now
        func text(_ name: String) -> Data { Data("Contents of \(name)\n".utf8) }
        func file(
            _ id: String, _ name: String, _ type: String, parent: String? = nil, owner: (String, String)? = nil,
            role: String = "owner", ago: Double = 3600, trashed: Bool = false, source: (String, Bool)? = nil
        ) -> Item {
            Item(
                id: id, isFolder: false, name: name, contentType: type, parentId: parent,
                ownerId: owner?.0 ?? Self.me, ownerName: owner?.1 ?? "Ada", role: role, shared: false, linkToken: nil,
                trashedAt: trashed ? now.addingTimeInterval(-ago) : nil, updatedAt: now.addingTimeInterval(-ago),
                source: source.map { ($0.0, $0.1) }, data: text(name))
        }
        func folder(_ id: String, _ name: String, owner: (String, String)? = nil, role: String = "owner", ago: Double = 7200) -> Item {
            var item = file(id, name, "application/vnd.tarle.folder", owner: owner, role: role, ago: ago)
            item.isFolder = true
            item.data = Data()
            return item
        }
        let grace = ("u-grace", "Grace Hopper")
        state = Mutex(State(items: [
            folder("d-projects", "Projects"),
            folder("d-photos", "Photos"),
            file("d-report", "Report.pdf", "application/pdf", ago: 600),
            file("d-notes", "notes.txt", "text/plain", ago: 86400),
            file("d-plan", "plan.txt", "text/plain", parent: "d-projects"),
            folder("d-team", "Team Docs", owner: grace, role: "view"),
            file("d-budget", "Budget.xlsx", "application/vnd.ms-excel", owner: grace, role: "view"),
            file("d-invoice", "invoice-2026-11.pdf", "application/pdf", role: "view", source: ("Invoice 2026-11", true)),
            file("d-old", "old-draft.txt", "text/plain", ago: 172_800, trashed: true),
        ]))
    }

    // MARK: Routing

    func respond(_ request: HTTPRequest) -> HTTPResponse {
        let parts = request.url.path.split(separator: "/").map(String.init)
        // ["api", "v1", "drive", ...]
        let route = Array(parts.dropFirst(3))
        let query = Dictionary(
            (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        ) { first, _ in first }
        let body = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
        return state.withLock { state in
            switch (request.method, route.count, route.first ?? "") {
            case (.get, 1, "items"): list(&state, query)
            case (.get, 1, "folders"): folders(state)
            case (.post, 1, "items"): create(&state, body)
            case (.post, 2, "items") where route[1] == "bulk": bulk(&state, body)
            case (.patch, 2, "items"): patch(&state, route[1], body)
            case (.delete, 2, "items"): delete(&state, route[1])
            case (.get, 3, "items") where route[2] == "shares": sharing(state, route[1])
            case (.post, 3, "items") where route[2] == "shares": addShare(&state, route[1], body)
            case (.delete, 3, "items") where route[2] == "shares": removeShare(&state, route[1], query["shareId"] ?? "")
            case (.post, 3, "items") where route[2] == "link": link(&state, route[1], enabled: body["enabled"] as? Bool ?? false)
            case (.get, 3, "items") where route[2] == "content": content(state, route[1], request)
            case (.get, 3, "attachments") where route[2] == "content": content(state, route[1], request)
            case (.post, 1, "attachments"): attachments(&state, body)
            case (.post, 1, "upload"): startUpload(&state, body)
            case (.put, 2, "upload"): uploadPart(&state, route[1], Int(query["part"] ?? "") ?? 0, request.body ?? Data())
            case (.post, 2, "upload"): completeUpload(&state, route[1])
            case (.delete, 2, "upload"): abortUpload(&state, route[1])
            default: json(404, ["error": "not found"])
            }
        }
    }

    // MARK: Listing

    private func list(_ state: inout State, _ query: [String: String]) -> HTTPResponse {
        let view = query["view"] ?? "my"
        let parent = query["parent"]
        let search = query["q"]?.lowercased()
        let types = Set((query["types"] ?? "").split(separator: ",").map(String.init))
        var role = "owner"
        var path: [[String: Any]] = []
        var items: [Item]
        if let parent {
            guard let folder = state.items.first(where: { $0.id == parent && $0.isFolder }) else { return json(404, ["error": "not found"]) }
            role = folder.role
            path = Self.crumbs(of: folder, in: state.items)
            items = state.items.filter { $0.parentId == parent && $0.trashedAt == nil }
        } else {
            switch view {
            case "shared":
                role = "view"
                items = state.items.filter { $0.ownerId != Self.me && $0.parentId == nil && $0.trashedAt == nil }
            case "attachments":
                role = "view"
                items = state.items.filter { $0.source != nil && $0.trashedAt == nil }
            case "trash":
                items = state.items.filter { $0.trashedAt != nil && $0.ownerId == Self.me }
            default:
                items = state.items.filter { $0.ownerId == Self.me && $0.source == nil && $0.trashedAt == nil }
                    .filter { search != nil || $0.parentId == nil }
            }
        }
        if let search, !search.isEmpty { items = items.filter { $0.name.lowercased().contains(search) } }
        if !types.isEmpty {
            items = items.filter { $0.isFolder || types.contains(Self.category(of: $0.contentType)) }
        }
        let used = state.items.filter { $0.ownerId == Self.me && !$0.isFolder && $0.source == nil && $0.trashedAt == nil }
            .reduce(Int64(0)) { $0 + Int64($1.data.count) }
        return json(200, [
            "items": items.map(Self.dto), "path": path, "role": role, "storageUsed": used, "storageLimit": Self.storageLimit,
        ])
    }

    private static func category(of type: String) -> String {
        if type.hasPrefix("image/") { return "photos" }
        if type.hasPrefix("video/") { return "videos" }
        if type == "application/pdf" || type.hasPrefix("text/") || type.contains("word") || type.contains("excel") { return "documents" }
        return "others"
    }

    private static func crumbs(of folder: Item, in items: [Item]) -> [[String: Any]] {
        var chain = [folder]
        while let parent = chain[0].parentId, let next = items.first(where: { $0.id == parent }) { chain.insert(next, at: 0) }
        return chain.map { ["id": $0.id, "name": $0.name] }
    }

    private func folders(_ state: State) -> HTTPResponse {
        let own = state.items.filter { $0.isFolder && $0.ownerId == Self.me && $0.trashedAt == nil }
        return json(200, ["folders": own.map { ["id": $0.id, "name": $0.name, "parentId": $0.parentId ?? NSNull()] as [String: Any] }])
    }

    private static func dto(_ item: Item) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var result: [String: Any] = [
            "id": item.id, "kind": item.isFolder ? "folder" : "file", "name": item.name, "size": item.data.count,
            "contentType": item.contentType, "parentId": item.parentId ?? NSNull(), "ownerId": item.ownerId,
            "ownerName": item.ownerName, "ownerHasAvatar": false, "role": item.role, "shared": item.shared,
            "linkToken": item.linkToken ?? NSNull(), "trashedAt": item.trashedAt.map(formatter.string) ?? NSNull(),
            "updatedAt": formatter.string(from: item.updatedAt),
        ]
        if let source = item.source {
            result["source"] = [
                "messageId": "m3", "subject": source.subject, "direction": "inbound", "canDelete": source.canDelete,
            ] as [String: Any]
        }
        return result
    }

    // MARK: Changes

    private func nextID(_ state: inout State, _ prefix: String) -> String {
        state.counter += 1
        return "\(prefix)\(state.counter)"
    }

    private func create(_ state: inout State, _ body: [String: Any]) -> HTTPResponse {
        let name = body["name"] as? String ?? ""
        guard !name.isEmpty else { return json(400, ["error": "Name is required"]) }
        var item = Item(
            id: nextID(&state, "d-"), isFolder: true, name: name, contentType: "application/vnd.tarle.folder",
            parentId: body["parentId"] as? String, ownerId: Self.me, ownerName: "Ada", role: "owner", shared: false,
            trashedAt: nil, updatedAt: .now, source: nil, data: Data())
        item.linkToken = nil
        state.items.append(item)
        return json(200, ["item": Self.dto(item)])
    }

    private func patch(_ state: inout State, _ id: String, _ body: [String: Any]) -> HTTPResponse {
        guard let index = state.items.firstIndex(where: { $0.id == id }) else { return json(404, ["error": "not found"]) }
        if let name = body["name"] as? String { state.items[index].name = name }
        if let trashed = body["trashed"] as? Bool { state.items[index].trashedAt = trashed ? .now : nil }
        state.items[index].updatedAt = .now
        return json(200, ["item": Self.dto(state.items[index])])
    }

    private func delete(_ state: inout State, _ id: String) -> HTTPResponse {
        guard let index = state.items.firstIndex(where: { $0.id == id }) else { return json(404, ["error": "not found"]) }
        guard state.items[index].trashedAt != nil else { return json(409, ["error": "Only trashed items can be deleted"]) }
        state.items.remove(at: index)
        return json(200, ["ok": true])
    }

    private func bulk(_ state: inout State, _ body: [String: Any]) -> HTTPResponse {
        let ids = Set(body["ids"] as? [String] ?? [])
        var count = 0
        for index in state.items.indices where ids.contains(state.items[index].id) {
            switch body["action"] as? String {
            case "trash": state.items[index].trashedAt = .now
            case "restore": state.items[index].trashedAt = nil
            case "move": state.items[index].parentId = body["parentId"] as? String
            default: continue
            }
            count += 1
        }
        if body["action"] as? String == "delete" {
            let removable = Set(state.items.filter { ids.contains($0.id) && $0.trashedAt != nil }.map(\.id))
            state.items.removeAll { removable.contains($0.id) }
            count = removable.count
        }
        return json(200, ["count": count])
    }

    private func attachments(_ state: inout State, _ body: [String: Any]) -> HTTPResponse {
        let ids = Set(body["ids"] as? [String] ?? [])
        var count = 0
        for index in state.items.indices where ids.contains(state.items[index].id) && state.items[index].source != nil {
            switch body["action"] as? String {
            case "trash": state.items[index].trashedAt = .now
            case "restore": state.items[index].trashedAt = nil
            default: continue
            }
            count += 1
        }
        if body["action"] as? String == "delete" {
            let removable = Set(state.items.filter { ids.contains($0.id) && $0.source != nil && $0.trashedAt != nil }.map(\.id))
            state.items.removeAll { removable.contains($0.id) }
            count = removable.count
        }
        return json(200, ["count": count, "denied": 0])
    }

    // MARK: Sharing

    private func sharing(_ state: State, _ id: String) -> HTTPResponse {
        guard let item = state.items.first(where: { $0.id == id }) else { return json(404, ["error": "not found"]) }
        guard item.role == "owner" else { return json(403, ["error": "Only the owner can share"]) }
        return json(200, ["shares": shareList(state, id), "linkToken": item.linkToken ?? NSNull()])
    }

    private func shareList(_ state: State, _ id: String) -> [[String: Any]] {
        (state.shares[id] ?? []).map {
            ["id": $0.id, "userId": "u-\($0.email)", "name": $0.name, "email": $0.email, "role": $0.role]
        }
    }

    private func addShare(_ state: inout State, _ id: String, _ body: [String: Any]) -> HTTPResponse {
        let email = (body["email"] as? String ?? "").lowercased()
        guard email != "ada@example.com" else { return json(400, ["error": "You cannot share with yourself"]) }
        let known = ["grace@example.com": "Grace Hopper", "edsger@example.com": "Edsger Dijkstra", "linus@example.com": "Linus Torvalds"]
        guard let name = known[email] else { return json(404, ["error": "No account with this address"]) }
        let role = body["role"] as? String ?? "view"
        var shares = state.shares[id] ?? []
        if let index = shares.firstIndex(where: { $0.email == email }) {
            shares[index].role = role
        } else {
            shares.append(Share(id: nextID(&state, "s-"), email: email, name: name, role: role))
        }
        state.shares[id] = shares
        if let index = state.items.firstIndex(where: { $0.id == id }) { state.items[index].shared = true }
        return json(200, ["shares": shareList(state, id)])
    }

    private func removeShare(_ state: inout State, _ id: String, _ shareID: String) -> HTTPResponse {
        state.shares[id]?.removeAll { $0.id == shareID }
        if let index = state.items.firstIndex(where: { $0.id == id }) {
            state.items[index].shared = !(state.shares[id] ?? []).isEmpty || state.items[index].linkToken != nil
        }
        return json(200, ["shares": shareList(state, id)])
    }

    private func link(_ state: inout State, _ id: String, enabled: Bool) -> HTTPResponse {
        guard let index = state.items.firstIndex(where: { $0.id == id }) else { return json(404, ["error": "not found"]) }
        state.items[index].linkToken = enabled ? "tok-\(id)" : nil
        state.items[index].shared = enabled || !(state.shares[id] ?? []).isEmpty
        return json(200, ["linkToken": state.items[index].linkToken ?? NSNull()])
    }

    // MARK: Content

    private func content(_ state: State, _ id: String, _ request: HTTPRequest) -> HTTPResponse {
        guard let item = state.items.first(where: { $0.id == id && !$0.isFolder }) else { return json(404, ["error": "not found"]) }
        let data = item.data
        guard !data.isEmpty else { return json(416, ["error": "empty"]) }
        let range = request.headers.first { $0.key.lowercased() == "range" }?.value ?? ""
        let bounds = range.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) }
        let start = bounds.first ?? 0
        let end = min(data.count - 1, bounds.count > 1 ? bounds[1] : data.count - 1)
        guard start <= end else { return json(416, ["error": "unsatisfiable"]) }
        return HTTPResponse(
            status: 206,
            headers: ["ETag": "\"v\(data.count)\"", "Content-Range": "bytes \(start)-\(end)/\(data.count)", "Content-Type": item.contentType],
            body: data.subdata(in: start..<(end + 1)))
    }

    // MARK: Upload

    private func startUpload(_ state: inout State, _ body: [String: Any]) -> HTTPResponse {
        let name = body["name"] as? String ?? ""
        let size = (body["size"] as? NSNumber)?.int64Value ?? 0
        if name.lowercased().contains("quota") { return json(413, ["error": "Storage quota exceeded"]) }
        let parent = body["parentId"] as? String
        if size == 0 {
            let item = Item(
                id: nextID(&state, "d-"), isFolder: false, name: name, contentType: body["contentType"] as? String ?? "application/octet-stream",
                parentId: parent, ownerId: Self.me, ownerName: "Ada", role: "owner", shared: false, trashedAt: nil,
                updatedAt: .now, source: nil, data: Data())
            state.items.append(item)
            return json(200, ["complete": true, "item": Self.dto(item)])
        }
        let fingerprint = body["fingerprint"] as? String
        let parts = Int((size + Int64(Self.partSize) - 1) / Int64(Self.partSize))
        if let fingerprint, let open = state.uploads.first(where: {
            $0.value.fingerprint == fingerprint && $0.value.name == name && $0.value.size == size && $0.value.parentId == parent
        }) {
            return json(200, [
                "id": open.key, "partSize": Self.partSize, "parts": parts, "uploaded": open.value.parts.keys.sorted(), "resumed": true,
            ])
        }
        let id = nextID(&state, "up-")
        state.uploads[id] = Upload(
            name: name, size: size, contentType: body["contentType"] as? String, parentId: parent, fingerprint: fingerprint)
        return json(200, ["id": id, "partSize": Self.partSize, "parts": parts, "uploaded": [Int](), "resumed": false])
    }

    private func uploadPart(_ state: inout State, _ id: String, _ part: Int, _ data: Data) -> HTTPResponse {
        guard state.uploads[id] != nil, part > 0 else { return json(404, ["error": "not found"]) }
        state.uploads[id]?.parts[part] = data
        return json(200, ["etag": "part-\(part)"])
    }

    private func abortUpload(_ state: inout State, _ id: String) -> HTTPResponse {
        state.uploads[id] = nil
        return json(200, ["ok": true])
    }

    private func completeUpload(_ state: inout State, _ id: String) -> HTTPResponse {
        guard let upload = state.uploads[id] else { return json(404, ["error": "not found"]) }
        let parts = Int((upload.size + Int64(Self.partSize) - 1) / Int64(Self.partSize))
        guard (1...parts).allSatisfy({ upload.parts[$0] != nil }) else { return json(409, ["error": "Parts are missing"]) }
        let data = (1...parts).reduce(into: Data()) { $0.append(upload.parts[$1] ?? Data()) }
        let item = Item(
            id: nextID(&state, "d-"), isFolder: false, name: upload.name, contentType: upload.contentType ?? "application/octet-stream",
            parentId: upload.parentId, ownerId: Self.me, ownerName: "Ada", role: "owner", shared: false, trashedAt: nil,
            updatedAt: .now, source: nil, data: data)
        state.items.append(item)
        state.uploads[id] = nil
        return json(200, ["item": Self.dto(item)])
    }

    // MARK: Output

    private func json(_ status: Int, _ object: [String: Any]) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: data)
    }
}
#endif
