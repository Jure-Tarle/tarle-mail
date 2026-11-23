#if DEBUG
import Foundation
import Synchronization
import TMModel
import TMNetworking

/// The `/api/v1` routes of the Tarle Mail extras, contacts and settings of the fake server (`-uiTesting`, port of the
/// one of the iOS app): enough state to snooze, take notes, edit contacts and change settings, and see the change come
/// back. The messages are those of ``FakeMailbox``; a snoozed message stays in the fake inbox (the fake sync never
/// reports a change), the Snoozed list shows it.
///
/// Fixed data the tests rely on: the address book of `mb1` (Edsger, Grace, Linus) can be changed, `mb5` also, `mb2`
/// is read only. `m2` can be unsubscribed from and fails DMARC, `m1` has a BIMI logo, `m5` is a sent message that was
/// opened once and has no sender checks. With `dueFollowUp` the reminder `fu-1` for `m5` is due.
final class FakeExtrasServer: Sendable {
    private struct Note {
        var id: String
        var html: String
        var messageId: String?
        var author: String
        var createdAt: Date
        var updatedAt: Date
    }

    private struct Template {
        var id: String
        var title: String
        var html: String
        var text: String
    }

    private struct Person {
        var email: String
        var name: String?
        var source: String
        var blocked: Bool
    }

    private struct Rule {
        var id: String
        var mailboxId: String
        var field: String
        var op: String
        var value: String
        var action: String
        var folderId: String?
        var forwardTo: String?
        var keepCopy: Bool
        var priority: Int
    }

    private struct FollowUp {
        var id: String
        var messageId: String
        var subject: String
        var to: String
        var sentAt: Date
        var dueAt: Date
    }

    private struct Device {
        var id: String
        var name: String
        var lastUsedAt: Date?
    }

    private struct State {
        var snoozed: [String: (until: Date, mailboxIds: Set<String>)] = [:]
        var snoozeOrder: [String] = []
        var notes: [String: [Note]] = [:]
        var templates = [Template(id: "tpl-1", title: "Thanks", html: "<p>Thanks for your message.</p>", text: "Thanks for your message.")]
        var people: [String: [Person]] = [
            "mb1": [
                Person(email: "edsger@example.test", name: "Edsger Dijkstra", source: "manual", blocked: false),
                Person(email: "grace@example.test", name: "Grace Hopper", source: "inbound", blocked: false),
                Person(email: "linus@example.test", name: "Linus Torvalds", source: "outbound", blocked: false),
            ],
            "mb2": [Person(email: "customer@example.net", name: "Customer", source: "inbound", blocked: false)],
            "mb5": [Person(email: "desk@example.net", name: "Support Desk", source: "inbound", blocked: false)],
        ]
        var followUps: [FollowUp] = []
        var armed: [(messageId: String, days: Int)] = []
        var timeZone: String?
        var undoSeconds = 10
        var trackOpens = false
        var spam = true
        var trashDays: Int? = 30
        var remoteMode = "ask"
        var senders = ["news@example.net"]
        var forwarding = ""
        var devices = [
            Device(id: "key-1", name: "This Mac", lastUsedAt: Date()), Device(id: "key-2", name: "Old iPad", lastUsedAt: nil),
        ]
        var signature: [String: String] = ["mb1": "<p>Ada Lovelace</p>"]
        var autoReply: [String: (enabled: Bool, subject: String, body: String)] = [:]
        var rules: [Rule] = []
        var created = 0
    }

    private let state = Mutex(State())
    private static let owner = UITesting.signedInEmail
    private static let managed: Set<String> = ["mb1", "mb5"]

    init(dueFollowUp: Bool) {
        if dueFollowUp {
            state.withLock {
                $0.followUps = [
                    FollowUp(
                        id: "fu-1", messageId: "m5", subject: "Sent hello", to: "grace@example.test",
                        sentAt: Date().addingTimeInterval(-4 * 86400), dueAt: Date().addingTimeInterval(-3600))
                ]
            }
        }
    }

    // MARK: Routing

    /// The answer to a `/api/v1` route this server owns, nil for any other.
    func handle(_ request: HTTPRequest, isDeviceKey: Bool) -> HTTPResponse? {
        let parts = request.url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3, parts[0] == "api", parts[1] == "v1" else { return nil }
        let route = Array(parts.dropFirst(2))
        guard let owner = route.first, ["messages", "follow-ups", "templates", "contacts", "settings", "scheduled"].contains(owner) else {
            return nil
        }
        // A key without the scopes (an app password) gets what the real server answers.
        guard isDeviceKey else { return Self.json(403, ["error": "Forbidden"]) }
        let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body = (request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let call = Call(method: request.method, route: route, query: query, body: body)
        switch owner {
        case "messages": return messages(call)
        case "follow-ups": return followUps(call)
        case "templates": return templates(call)
        case "contacts": return contacts(call)
        case "settings": return settings(call)
        default: return nil
        }
    }

    private struct Call {
        var method: HTTPMethod
        var route: [String]
        var query: [URLQueryItem]
        var body: [String: Any]

        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        func string(_ name: String) -> String? { body[name] as? String }
    }

    // MARK: Messages

    private func messages(_ call: Call) -> HTTPResponse? {
        let route = call.route
        if route.count == 1, call.method == .get {
            let view = call.value("view")
            let ids = state.withLock { view == "snoozed" ? $0.snoozeOrder : [] }
            let rows = ids.compactMap { listed($0) }
            return Self.json(200, ["messages": rows, "total": rows.count, "limit": 50, "offset": 0])
        }
        if route == ["messages", "counts"] {
            let snoozed = state.withLock { $0.snoozeOrder.count }
            func folder(_ total: Int) -> [String: Any] { ["total": total, "unread": 0] }
            let folders: [String: Any] = [
                "inbox": folder(0), "starred": folder(0), "snoozed": folder(snoozed), "sent": folder(0), "scheduled": folder(0),
                "drafts": folder(0), "archived": folder(0), "spam": folder(0), "trash": folder(0),
            ]
            return Self.json(200, ["counts": ["folders": folders, "customFolders": [String: Any](), "mailboxes": [[String: Any]]()]])
        }
        guard route.count >= 3 else { return nil }
        let id = route[1]
        switch (route[2], call.method) {
        case ("snooze", .post):
            guard let message = Self.email(id), let until = call.string("snoozedUntil").flatMap(Self.date) else {
                return Self.json(400, ["error": "Invalid snooze time"])
            }
            state.withLock { state in
                if state.snoozed[id] == nil { state.snoozeOrder.append(id) }
                state.snoozed[id] = (until, state.snoozed[id]?.mailboxIds ?? message.mailboxIds)
            }
            return Self.json(200, ["ok": true])
        case ("snooze", .delete):
            state.withLock { state in
                state.snoozeOrder.removeAll { $0 == id }
                state.snoozed[id] = nil
            }
            return Self.json(200, ["ok": true])
        case ("notes", _):
            return notes(call, messageID: id)
        case ("unsubscribe", .post):
            guard id == "m2" else { return Self.json(400, ["error": "This message has no unsubscribe option"]) }
            if call.body["previewOnly"] as? Bool == true {
                return Self.json(200, ["ok": true, "preview": ["sender": "Newsletter", "count": 2]])
            }
            let trash = call.string("action") == "unsubscribe_and_trash"
            return Self.json(200, ["ok": true, "method": "one-click", "trashedCount": trash ? 2 : 0])
        case ("follow-up", .post):
            guard let days = call.body["days"] as? Int else { return Self.json(400, ["error": "days required"]) }
            return arm(messageID: id, days: days)
        case ("authentication", .get):
            guard id != "m5" else { return Self.json(200, ["available": false, "reason": "outbound"]) }
            func method(_ status: String, _ detail: String) -> [String: Any] { ["status": status, "detail": detail] }
            return Self.json(
                200,
                [
                    "available": true, "spf": method("PASS", "example.com designates the sending server"),
                    "dkim": method("PASS", "d=example.com"), "dmarc": method(id == "m2" ? "FAIL" : "PASS", "p=reject"),
                    "signedBy": "example.com", "mailedBy": "mail.example.com", "senderIp": "203.0.113.7", "encryption": "TLS 1.3",
                    "aligned": true,
                ])
        case ("bimi-logo", .get):
            guard id == "m1" else { return Self.json(404, ["error": "No logo"]) }
            let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="#0b57d0"/></svg>"##
            return HTTPResponse(status: 200, headers: ["Content-Type": "image/svg+xml"], body: Data(svg.utf8))
        case ("opens", .get):
            guard id == "m5" else { return Self.json(200, ["tracking": NSNull()]) }
            let opened = Self.format(Date().addingTimeInterval(-1800))
            return Self.json(
                200,
                [
                    "tracking": [
                        "openCount": 1, "firstOpenedAt": opened, "lastOpenedAt": opened, "onlyAutomated": false,
                        "opens": [["openedAt": opened, "client": "Mail", "device": "Mac", "automated": false]],
                    ] as [String: Any]
                ])
        default:
            return nil
        }
    }

    private func listed(_ id: String) -> [String: Any]? {
        guard let message = Self.email(id), let snooze = state.withLock({ $0.snoozed[id] }) else { return nil }
        func address(_ list: [EmailAddress]) -> String {
            list.map { entry in entry.name.map { "\($0) <\(entry.email)>" } ?? entry.email }.joined(separator: ", ")
        }
        return [
            "id": id, "userId": FakeDrive.me, "mailboxId": "mb1", "direction": "inbound",
            "fromAddr": address(message.from), "toAddr": address(message.to),
            "subject": message.subject ?? "", "snippet": message.preview, "status": "received",
            "read": message.keywords.contains(.seen), "starred": message.keywords.contains(.flagged),
            "snoozedUntil": Self.format(snooze.until), "createdAt": Self.format(message.receivedAt),
        ]
    }

    // MARK: Notes, follow-ups, templates

    private func notes(_ call: Call, messageID id: String) -> HTTPResponse? {
        guard let thread = Self.email(id)?.threadId else { return Self.json(404, ["error": "Message not found"]) }
        func json(_ note: Note) -> [String: Any] {
            [
                "id": note.id, "html": note.html, "authorName": note.author, "authorId": FakeDrive.me,
                "authorHasAvatar": false, "createdAt": Self.format(note.createdAt), "updatedAt": Self.format(note.updatedAt),
                "canEdit": true, "canDelete": true,
            ]
        }
        switch (call.route.count, call.method) {
        case (3, .get):
            return Self.json(200, ["notes": state.withLock { ($0.notes[thread] ?? []).map(json) }])
        case (3, .post):
            guard let html = call.string("html"), !html.isEmpty else { return Self.json(400, ["error": "html required"]) }
            let note = state.withLock { state -> Note in
                state.created += 1
                let note = Note(id: "note-\(state.created)", html: html, messageId: nil, author: "Ada Lovelace", createdAt: .now, updatedAt: .now)
                state.notes[thread, default: []].append(note)
                return note
            }
            return Self.json(200, ["note": json(note)])
        case (4, .patch), (4, .delete):
            let noteID = call.route[3]
            let result = state.withLock { state -> Note? in
                guard let index = state.notes[thread]?.firstIndex(where: { $0.id == noteID }) else { return nil }
                if call.method == .delete {
                    return state.notes[thread]?.remove(at: index)
                }
                var list = state.notes[thread] ?? []
                list[index].html = call.string("html") ?? list[index].html
                list[index].updatedAt = .now
                state.notes[thread] = list
                return list[index]
            }
            guard let result else { return Self.json(404, ["error": "Note not found"]) }
            return call.method == .delete ? Self.json(200, ["ok": true]) : Self.json(200, ["note": json(result)])
        default:
            return nil
        }
    }

    private func arm(messageID: String, days: Int) -> HTTPResponse {
        let due = Date().addingTimeInterval(Double(days) * 86400)
        state.withLock { $0.armed.append((messageID, days)) }
        return Self.json(200, ["followUp": ["id": "fu-armed-\(messageID)", "status": "armed", "dueAt": Self.format(due)]])
    }

    private func followUps(_ call: Call) -> HTTPResponse? {
        switch (call.route.count, call.method) {
        case (1, .get):
            let items = state.withLock { $0.followUps }.map { item -> [String: Any] in
                [
                    "id": item.id, "messageId": item.messageId, "mailboxId": "mb1", "subject": item.subject,
                    "toAddr": item.to, "sentAt": Self.format(item.sentAt), "dueAt": Self.format(item.dueAt),
                ]
            }
            return Self.json(200, ["followUps": items])
        case (1, .post):
            guard let id = call.string("messageId"), let days = call.body["days"] as? Int else { return Self.json(400, ["error": "Invalid body"]) }
            return arm(messageID: id, days: days)
        case (2, .patch), (2, .delete):
            let id = call.route[1]
            state.withLock { state in state.followUps.removeAll { $0.id == id } }
            return Self.json(200, ["ok": true])
        default:
            return nil
        }
    }

    private func templates(_ call: Call) -> HTTPResponse? {
        func json(_ template: Template) -> [String: Any] {
            ["id": template.id, "subject": template.title, "htmlBody": template.html, "textBody": template.text]
        }
        switch (call.route.count, call.method) {
        case (1, .get):
            return Self.json(200, ["templates": state.withLock { $0.templates }.map(json)])
        case (1, .post):
            guard let title = call.string("title"), !title.isEmpty else { return Self.json(400, ["error": "title required"]) }
            let created = state.withLock { state -> Template in
                state.created += 1
                let template = Template(
                    id: "tpl-new-\(state.created)", title: title, html: call.string("html") ?? "", text: call.string("text") ?? "")
                state.templates.append(template)
                return template
            }
            return Self.json(200, ["template": json(created)])
        case (2, .patch):
            let id = call.route[1]
            let changed = state.withLock { state -> Template? in
                guard let index = state.templates.firstIndex(where: { $0.id == id }) else { return nil }
                if let title = call.string("title") { state.templates[index].title = title }
                if let html = call.string("html") { state.templates[index].html = html }
                if let text = call.string("text") { state.templates[index].text = text }
                return state.templates[index]
            }
            return changed.map { Self.json(200, ["template": json($0)]) } ?? Self.json(404, ["error": "Template not found"])
        case (2, .delete):
            let id = call.route[1]
            state.withLock { state in state.templates.removeAll { $0.id == id } }
            return Self.json(200, ["ok": true])
        default:
            return nil
        }
    }

    // MARK: Contacts

    private func contacts(_ call: Call) -> HTTPResponse? {
        guard let mailbox = call.value("mailboxId") ?? call.string("mailboxId") else { return Self.json(400, ["error": "mailboxId required"]) }
        func json(_ person: Person) -> [String: Any] {
            [
                "id": "ct-\(person.email)", "userId": FakeDrive.me, "email": person.email,
                "displayName": person.name ?? NSNull(), "source": person.source, "blocked": person.blocked,
                "remoteContentAllowed": false, "lastSeenAt": Self.format(Date().addingTimeInterval(-86400)),
                "createdAt": Self.format(Date().addingTimeInterval(-864000)), "hasAvatar": false,
            ]
        }
        let isManager = Self.managed.contains(mailbox)
        let writes: [HTTPMethod] = [.post, .patch, .delete]
        if writes.contains(call.method), !isManager { return Self.json(404, ["error": "Mailbox not found"]) }
        let address = call.value("address") ?? call.string("address")
        switch (call.route.count, call.route.last ?? "", call.method) {
        case (1, _, .get) where address == nil:
            let query = call.value("q")?.lowercased() ?? ""
            let found = state.withLock { $0.people[mailbox] ?? [] }.filter {
                query.isEmpty || $0.email.lowercased().contains(query) || ($0.name?.lowercased().contains(query) ?? false)
            }
            return Self.json(200, ["contacts": found.sorted { ($0.name ?? $0.email) < ($1.name ?? $1.email) }.map(json)])
        case (2, "search", .get):
            let query = call.value("q")?.lowercased() ?? ""
            let found = state.withLock { $0.people[mailbox] ?? [] }.filter { $0.email.lowercased().hasPrefix(query) || ($0.name?.lowercased().hasPrefix(query) ?? false) }
            return Self.json(200, ["contacts": found.map(json)])
        case (1, _, .get):
            guard let address else { return nil }
            let person = state.withLock { $0.people[mailbox]?.first { $0.email == address } }
            return Self.json(200, ["contact": person.map(json) ?? ["email": address]])
        case (1, _, .post), (1, _, .patch):
            guard let address else { return Self.json(400, ["error": "address required"]) }
            let name = call.string("displayName")
            let person = state.withLock { state -> Person in
                var list = state.people[mailbox] ?? []
                if let index = list.firstIndex(where: { $0.email == address }) {
                    if let name { list[index].name = name }
                    state.people[mailbox] = list
                    return list[index]
                }
                let person = Person(email: address, name: name, source: "manual", blocked: false)
                list.append(person)
                state.people[mailbox] = list
                return person
            }
            return Self.json(200, ["contact": json(person)])
        case (1, _, .delete):
            guard let address else { return Self.json(400, ["error": "address required"]) }
            state.withLock { state in state.people[mailbox]?.removeAll { $0.email == address } }
            return Self.json(200, ["ok": true])
        case (2, "block", .post), (2, "block", .delete):
            guard let address else { return Self.json(400, ["error": "address required"]) }
            let blocked = call.method == .post
            let person = state.withLock { state -> Person? in
                guard let index = state.people[mailbox]?.firstIndex(where: { $0.email == address }) else { return nil }
                state.people[mailbox]?[index].blocked = blocked
                return state.people[mailbox]?[index]
            }
            return person.map { Self.json(200, ["contact": json($0)]) } ?? Self.json(404, ["error": "Contact not found"])
        default:
            return nil
        }
    }

    // MARK: Settings

    private func settings(_ call: Call) -> HTTPResponse? {
        let route = Array(call.route.dropFirst())
        guard let topic = route.first else { return nil }
        let isWrite = call.method != .get
        func enabled(_ keyPath: WritableKeyPath<State, Bool>) -> HTTPResponse {
            if isWrite, let value = call.body["enabled"] as? Bool { state.withLock { $0[keyPath: keyPath] = value } }
            return Self.json(200, ["enabled": state.withLock { $0[keyPath: keyPath] }])
        }
        switch topic {
        case "profile":
            let forwarding = state.withLock { $0.forwarding }
            return Self.json(
                200,
                [
                    "user": [
                        "id": FakeDrive.me, "email": Self.owner, "name": "Ada", "forwardingEmail": forwarding,
                        "canForwardEmail": true, "hasAvatar": false,
                    ] as [String: Any]
                ])
        case "time-zone":
            if isWrite { state.withLock { $0.timeZone = call.body["timeZone"] as? String } }
            return Self.json(200, ["timeZone": state.withLock { $0.timeZone } ?? NSNull()])
        case "forwarding":
            if isWrite { state.withLock { $0.forwarding = call.string("forwardingEmail") ?? "" } }
            return Self.json(200, ["forwardingEmail": state.withLock { $0.forwarding }])
        case "compose":
            if isWrite {
                state.withLock { state in
                    if let seconds = call.body["undoSendSeconds"] as? Int { state.undoSeconds = seconds }
                    if let track = call.body["trackOpensDefault"] as? Bool { state.trackOpens = track }
                }
            }
            return Self.json(200, ["trackOpensDefault": state.withLock { $0.trackOpens }, "undoSendSeconds": state.withLock { $0.undoSeconds }])
        case "spam": return enabled(\.spam)
        case "trash-retention":
            if isWrite { state.withLock { $0.trashDays = call.body["days"] as? Int } }
            return Self.json(200, ["days": state.withLock { $0.trashDays } ?? NSNull()])
        case "remote-content":
            return remoteContent(call)
        case "devices":
            if call.method == .delete, route.count == 2 {
                state.withLock { state in state.devices.removeAll { $0.id == route[1] } }
                return Self.json(200, ["ok": true])
            }
            let devices = state.withLock { $0.devices }.map { device -> [String: Any] in
                [
                    "id": device.id, "name": device.name, "scopes": ["jmap", "mail:extras", "settings", "contacts", "drive"],
                    "createdAt": Self.format(Date().addingTimeInterval(-86400 * 30)), "lastUsedAt": device.lastUsedAt.map(Self.format) ?? NSNull(),
                    "pushEnabled": device.id == "key-1",
                ]
            }
            return Self.json(200, ["devices": devices])
        case "mailboxes":
            return mailboxSettings(call, route: route)
        case "routing-rules":
            return routingRules(call, route: route)
        default:
            return nil
        }
    }

    private func remoteContent(_ call: Call) -> HTTPResponse {
        switch call.method {
        case .patch:
            if let mode = call.string("mode") { state.withLock { $0.remoteMode = mode } }
            return Self.json(200, ["mode": state.withLock { $0.remoteMode }])
        case .post:
            if let sender = call.string("sender") { state.withLock { if !$0.senders.contains(sender) { $0.senders.append(sender) } } }
            return Self.json(200, ["ok": true])
        case .delete:
            if let sender = call.string("sender") { state.withLock { $0.senders.removeAll { $0 == sender } } }
            return Self.json(200, ["ok": true])
        default:
            var answer: [String: Any] = ["mode": state.withLock { $0.remoteMode }]
            if call.value("senders") != nil { answer["senders"] = state.withLock { $0.senders } }
            return Self.json(200, answer)
        }
    }

    private func mailboxSettings(_ call: Call, route: [String]) -> HTTPResponse? {
        guard route.count == 2 else { return nil }
        let id = route[1]
        guard ["mb1", "mb2", "mb5"].contains(id) else { return Self.json(404, ["error": "Mailbox not found"]) }
        let manage = Self.managed.contains(id)
        if call.method == .patch {
            guard manage else { return Self.json(404, ["error": "Mailbox not found"]) }
            state.withLock { state in
                if call.body.keys.contains("signature") {
                    if let signature = call.body["signature"] as? String { state.signature[id] = signature } else { state.signature[id] = nil }
                }
                var reply = state.autoReply[id] ?? (false, "", "")
                if let value = call.body["autoReplyEnabled"] as? Bool { reply.enabled = value }
                if let value = call.body["autoReplySubject"] as? String { reply.subject = value }
                if let value = call.body["autoReplyBody"] as? String { reply.body = value }
                state.autoReply[id] = reply
            }
        }
        let signature = state.withLock { $0.signature[id] }
        let reply = state.withLock { $0.autoReply[id] } ?? (false, "", "")
        return Self.json(
            200,
            [
                "mailbox": [
                    "id": id, "userId": FakeDrive.me, "domainId": "dom-1", "localPart": manage ? "ada" : "team",
                    "hostname": "example.com", "displayName": manage ? "Ada Lovelace" : "Team Support", "signature": signature ?? NSNull(),
                    "autoReplyEnabled": reply.enabled, "autoReplySubject": reply.subject, "autoReplyBody": reply.body,
                    "type": manage ? "personal" : "shared", "disabled": false, "hasAvatar": false,
                    "permission": manage ? "full_access" : "read_only", "canManageSharing": manage, "isPrimary": manage,
                ] as [String: Any]
            ])
    }

    private func routingRules(_ call: Call, route: [String]) -> HTTPResponse? {
        func json(_ rule: Rule) -> [String: Any] {
            [
                "id": rule.id, "mailboxId": rule.mailboxId, "matchField": rule.field, "matchOperator": rule.op, "matchValue": rule.value,
                "action": rule.action, "folderId": rule.folderId ?? NSNull(), "forwardTo": rule.forwardTo ?? NSNull(),
                "keepCopy": rule.keepCopy, "priority": rule.priority,
            ]
        }
        func rule(id: String) -> Rule {
            let destination = call.string("destination") ?? "spam"
            let isFolder = destination.hasPrefix("folder:")
            return Rule(
                id: id, mailboxId: call.string("mailboxId") ?? "", field: call.string("matchField") ?? "email",
                op: call.string("matchOperator") ?? "contains", value: call.string("matchValue") ?? "",
                action: isFolder ? "store" : destination, folderId: isFolder ? String(destination.dropFirst(7)) : nil,
                forwardTo: call.string("forwardTo"), keepCopy: call.body["keepCopy"] as? Bool ?? false,
                priority: call.body["priority"] as? Int ?? 0)
        }
        switch (route.count, call.method) {
        case (1, .get):
            let mailbox = call.value("mailboxId")
            return Self.json(200, ["rules": state.withLock { $0.rules }.filter { $0.mailboxId == mailbox }.map(json)])
        case (1, .post):
            let created = state.withLock { state -> String in
                state.created += 1
                let id = "rule-\(state.created)"
                state.rules.append(rule(id: id))
                return id
            }
            return Self.json(200, ["id": created])
        case (2, .patch):
            state.withLock { state in
                if let index = state.rules.firstIndex(where: { $0.id == route[1] }) { state.rules[index] = rule(id: route[1]) }
            }
            return Self.json(200, ["ok": true])
        case (2, .delete):
            state.withLock { state in state.rules.removeAll { $0.id == route[1] } }
            return Self.json(200, ["ok": true])
        default:
            return nil
        }
    }

    // MARK: JSON

    private static func json(_ status: Int, _ object: [String: Any]) -> HTTPResponse {
        HTTPResponse(
            status: status, headers: ["Content-Type": "application/json"],
            body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8))
    }

    private static func email(_ id: String) -> EmailSummary? {
        FakeMailbox.emails(owner: owner).first { $0.id == id }
    }

    private static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
#endif
