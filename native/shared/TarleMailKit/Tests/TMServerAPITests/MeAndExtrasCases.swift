import Foundation
import Testing
import TMModel
@testable import TMServerAPI

// Samples come from docs/native-api*.md and the route files of the web repo (branch native-api).

let meCases: [APICase] = [
    APICase(
        name: "me.profile", method: "GET", path: "/api/v1/me",
        response: #"""
        {"id":"u1","email":"anna@example.com","name":"Anna","role":"admin","isPrimaryAdmin":true,"canManageUsers":true,
         "canManageDomains":false,"driveEnabled":true,"requireSecondFactor":false,"totpEnabled":true,
         "timeZone":"Europe/Berlin","scopes":["jmap","settings"],"keyKind":"device",
         "attachmentPolicy":{"maxMb":25,"cloudThresholdBytes":3000000},
         "mailboxes":[{"id":"mb1","address":"anna@example.com","displayName":null,"type":"personal","permission":"full_access","isPrimary":true},
                      {"id":"mb2","address":"team@example.com","displayName":"Team","type":"shared","permission":"send_on_behalf","isPrimary":false}]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let me = try await client.me.profile()
            #expect(me.id == "u1" && me.email == "anna@example.com" && me.name == "Anna")
            #expect(me.role == .admin && me.isPrimaryAdmin && me.canManageUsers && !me.canManageDomains)
            #expect(me.driveEnabled && !me.requireSecondFactor && me.totpEnabled)
            #expect(me.timeZone == "Europe/Berlin")
            #expect(me.scopes == ["jmap", "settings"] && me.keyKind == .device)
            #expect(me.attachmentPolicy == MeProfile.AttachmentPolicy(maxMb: 25, cloudThresholdBytes: 3_000_000))
            #expect(me.mailboxes.count == 2)
            #expect(me.mailboxes[0].permission == .fullAccess && me.mailboxes[0].isPrimary && me.mailboxes[0].displayName == nil)
            #expect(me.mailboxes[1].type == .shared && me.mailboxes[1].permission == .sendOnBehalf)
        }),
    APICase(
        name: "me.profile (null time zone, mcp key)", method: "GET", path: "/api/v1/me",
        response: #"""
        {"id":"u1","email":"a@b.c","name":"A","role":"user","isPrimaryAdmin":false,"canManageUsers":false,"canManageDomains":false,
         "driveEnabled":false,"requireSecondFactor":false,"totpEnabled":false,"timeZone":null,"scopes":["jmap"],"keyKind":"mcp",
         "attachmentPolicy":{"maxMb":10,"cloudThresholdBytes":1},"mailboxes":[]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let me = try await client.me.profile()
            #expect(me.timeZone == nil && me.keyKind == .mcp && me.mailboxes.isEmpty && me.role == .user)
        }),
]

private let messageRow = #"""
{"id":"msg_1","userId":"u1","mailboxId":"mb1","folderId":null,"direction":"inbound","fromAddr":"Bob <bob@x.y>","toAddr":"anna@example.com",
 "subject":"Hi","snippet":"hello","status":"received","read":false,"starred":true,"snoozedUntil":"2026-12-01T08:00:00.000Z",
 "hasUnsubscribe":true,"scheduledAt":null,"threadId":null,"createdAt":"2026-11-20T10:00:00.000Z"}
"""#

let mailExtrasCases: [APICase] = [
    APICase(
        name: "snooze.set", method: "POST", path: "/api/v1/messages/msg_1/snooze",
        body: #"{"snoozedUntil":"2026-12-01T08:00:00.000Z"}"#, idempotent: true,
        run: { try await $0.mailExtras.snooze(messageID: "msg_1", until: date("2026-12-01T08:00:00.000Z")) }),
    APICase(
        name: "snooze.clear", method: "DELETE", path: "/api/v1/messages/msg_1/snooze", idempotent: true,
        run: { try await $0.mailExtras.clearSnooze(messageID: "msg_1") }),
    APICase(
        name: "list.snoozed", method: "GET", path: "/api/v1/messages",
        query: ["view": "snoozed", "mailboxId": "mb1", "limit": "20", "offset": "40", "group": "thread", "q": "from:bob", "read": "unread", "starred": "true"],
        response: #"{"messages":[\#(messageRow)],"total":1,"limit":20,"offset":40,"grouped":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let query = MessageListQuery(
                mailboxID: "mb1", limit: 20, offset: 40, groupByThread: true, search: "from:bob", read: .unread, starredOnly: true)
            let page = try await client.mailExtras.list(view: .snoozed, query: query)
            #expect(page.total == 1 && page.limit == 20 && page.offset == 40 && page.grouped == true)
            let row = try #require(page.messages.first)
            #expect(row.id == "msg_1" && row.fromAddr == "Bob <bob@x.y>" && row.subject == "Hi" && row.snippet == "hello")
            #expect(row.read == false && row.starred && row.hasUnsubscribe == true && row.folderId == nil)
            #expect(row.snoozedUntil == date("2026-12-01T08:00:00.000Z") && row.createdAt == date("2026-11-20T10:00:00.000Z"))
        }),
    APICase(
        name: "list.scheduled", method: "GET", path: "/api/v1/messages", query: ["view": "scheduled"],
        response: #"{"messages":[],"total":0,"limit":50,"offset":0,"grouped":false}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let page = try await client.mailExtras.list(view: .scheduled)
            #expect(page.messages.isEmpty && page.total == 0)
        }),
    APICase(
        name: "scheduled", method: "GET", path: "/api/v1/scheduled", query: ["mailboxId": "mb1"],
        response: #"""
        {"messages":[{"id":"msg_2","userId":"u1","mailboxId":"mb1","direction":"outbound","fromAddr":"anna@example.com","toAddr":"bob@x.y",
          "subject":"Later","snippet":null,"status":"queued","read":true,"starred":false,"scheduledAt":"2026-12-02T08:00:00Z",
          "createdAt":"2026-11-22T09:00:00.000Z"}],"total":1,"limit":50,"offset":0}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let page = try await client.mailExtras.scheduled(query: MessageListQuery(mailboxID: "mb1"))
            let row = try #require(page.messages.first)
            #expect(row.scheduledAt == date("2026-12-02T08:00:00Z") && row.direction == "outbound" && row.snippet == nil)
            #expect(page.grouped == nil)
        }),
    APICase(
        name: "counts", method: "GET", path: "/api/v1/messages/counts", query: ["mailboxId": "mb1"],
        response: #"""
        {"counts":{"folders":{"inbox":{"total":5,"unread":2},"starred":{"total":1,"unread":0},"snoozed":{"total":1,"unread":0},
          "sent":{"total":3,"unread":0},"scheduled":{"total":1,"unread":0},"drafts":{"total":0,"unread":0},"archived":{"total":9,"unread":0},
          "spam":{"total":0,"unread":0},"trash":{"total":2,"unread":0}},
          "customFolders":{"fld_1":{"total":4,"unread":1}},
          "mailboxes":[{"mailboxId":"mb1","total":20,"unread":3,"inbox":5,"inboxUnread":2}]}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let counts = try await client.mailExtras.counts(mailboxID: "mb1")
            #expect(counts.folders.inbox == FolderCount(total: 5, unread: 2))
            #expect(counts.folders.scheduled.total == 1 && counts.folders.snoozed.total == 1 && counts.folders.trash.total == 2)
            #expect(counts.customFolders["fld_1"] == FolderCount(total: 4, unread: 1))
            #expect(counts.mailboxes == [MailboxCount(mailboxId: "mb1", total: 20, unread: 3, inbox: 5, inboxUnread: 2)])
        }),
    APICase(
        name: "send.schedule", method: "POST", path: "/api/v1/send",
        body: #"""
        {"from":"anna@example.com","to":["bob@x.y"],"cc":["c@x.y"],"subject":"Later","text":"Hello","mailboxId":"mb1",
         "inReplyTo":"<a@b>","attachments":[{"filename":"a.txt","type":"text/plain","contentBase64":"aGk="}],
         "scheduledAt":"2026-12-01T08:00:00.000Z","undoSend":false,"trackOpens":true,"followUpDays":3}
        """#,
        response: #"{"messageId":"msg_9","scheduled":true,"scheduledAt":"2026-12-01T08:00:00.000Z"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let send = ScheduledSend(
                from: "anna@example.com", to: ["bob@x.y"], cc: ["c@x.y"], subject: "Later", text: "Hello", mailboxID: "mb1",
                inReplyTo: "<a@b>",
                attachments: [.init(filename: "a.txt", type: "text/plain", contentBase64: "aGk=")],
                scheduledAt: date("2026-12-01T08:00:00.000Z"), undoSend: false, trackOpens: true, followUpDays: 3)
            let result = try await client.mailExtras.schedule(send)
            #expect(result.messageId == "msg_9" && result.scheduled && result.scheduledAt == date("2026-12-01T08:00:00.000Z"))
        }),
    APICase(
        name: "reschedule", method: "POST", path: "/api/v1/messages/msg_2/reschedule",
        body: #"{"scheduledAt":"2026-12-02T08:00:00.000Z"}"#,
        response: #"{"ok":true,"scheduledAt":"2026-12-02T08:00:00.000Z"}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let stored = try await client.mailExtras.reschedule(messageID: "msg_2", to: date("2026-12-02T08:00:00.000Z"))
            #expect(stored == date("2026-12-02T08:00:00.000Z"))
        }),
    APICase(
        name: "cancel-schedule", method: "POST", path: "/api/v1/messages/msg_2/cancel-schedule", idempotent: false,
        run: { try await $0.mailExtras.cancelSchedule(messageID: "msg_2") }),
    APICase(
        name: "send-now", method: "POST", path: "/api/v1/messages/msg_2/send-now", idempotent: false,
        run: { try await $0.mailExtras.sendNow(messageID: "msg_2") }),
    APICase(
        name: "follow-ups.list", method: "GET", path: "/api/v1/follow-ups", query: ["mailboxId": "mb1"],
        response: #"""
        {"followUps":[{"id":"fu_1","messageId":"msg_5","mailboxId":"mb1","subject":"Offer","toAddr":"bob@x.y",
          "sentAt":"2026-11-15T10:00:00.000Z","dueAt":"2026-11-20T10:00:00.000Z"}]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let list = try await client.mailExtras.followUps(mailboxID: "mb1")
            let item = try #require(list.first)
            #expect(item.id == "fu_1" && item.messageId == "msg_5" && item.subject == "Offer" && item.toAddr == "bob@x.y")
            #expect(item.sentAt == date("2026-11-15T10:00:00.000Z") && item.dueAt == date("2026-11-20T10:00:00.000Z"))
        }),
    APICase(
        name: "follow-ups.arm", method: "POST", path: "/api/v1/follow-ups", body: #"{"messageId":"msg_5","days":3}"#,
        response: #"{"followUp":{"id":"fu_1","status":"pending","dueAt":"2026-11-25T10:00:00.000Z"}}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let followUp = try await client.mailExtras.armFollowUp(messageID: "msg_5", days: 3)
            #expect(followUp.id == "fu_1" && followUp.status == "pending" && followUp.dueAt == date("2026-11-25T10:00:00.000Z"))
        }),
    APICase(
        name: "follow-up.set", method: "POST", path: "/api/v1/messages/msg_5/follow-up", body: #"{"days":7}"#,
        response: #"{"followUp":{"id":"fu_1","status":"pending","dueAt":"2026-11-29T10:00:00.000Z"}}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let followUp = try await client.mailExtras.setFollowUp(messageID: "msg_5", days: 7)
            #expect(followUp.dueAt == date("2026-11-29T10:00:00.000Z"))
        }),
    APICase(
        name: "follow-ups.dismiss", method: "PATCH", path: "/api/v1/follow-ups/fu_1", body: #"{"action":"dismiss"}"#, idempotent: true,
        run: { try await $0.mailExtras.dismissFollowUp(id: "fu_1") }),
    APICase(
        name: "follow-ups.snooze", method: "PATCH", path: "/api/v1/follow-ups/fu_1", body: #"{"action":"snooze","days":2}"#, idempotent: true,
        run: { try await $0.mailExtras.snoozeFollowUp(id: "fu_1", days: 2) }),
    APICase(
        name: "follow-ups.delete", method: "DELETE", path: "/api/v1/follow-ups/fu_1", idempotent: true,
        run: { try await $0.mailExtras.deleteFollowUp(id: "fu_1") }),
    APICase(
        name: "templates.list", method: "GET", path: "/api/v1/templates",
        response: #"{"templates":[{"id":"msg_t1","subject":"Greeting","htmlBody":"<p>Hi</p>","textBody":null}]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let templates = try await client.mailExtras.templates()
            #expect(templates == [MessageTemplate(id: "msg_t1", subject: "Greeting", htmlBody: "<p>Hi</p>", textBody: nil)])
        }),
    APICase(
        name: "templates.create", method: "POST", path: "/api/v1/templates",
        body: #"{"mailboxId":"mb1","from":"anna@example.com","title":"Greeting","html":"<p>Hi</p>"}"#, status: 201,
        response: #"{"template":{"id":"msg_t1","subject":"Greeting","htmlBody":"<p>Hi</p>","textBody":null}}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let template = try await client.mailExtras.createTemplate(
                NewTemplate(mailboxID: "mb1", from: "anna@example.com", title: "Greeting", html: "<p>Hi</p>"))
            #expect(template.id == "msg_t1" && template.subject == "Greeting")
        }),
    APICase(
        name: "templates.update", method: "PATCH", path: "/api/v1/templates/msg_t1", body: #"{"title":"New","text":"Hi"}"#,
        response: #"{"template":{"id":"msg_t1","subject":"New","htmlBody":null,"textBody":"Hi"}}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let template = try await client.mailExtras.updateTemplate(id: "msg_t1", TemplateUpdate(title: "New", text: "Hi"))
            #expect(template.subject == "New" && template.textBody == "Hi" && template.htmlBody == nil)
        }),
    APICase(
        name: "templates.delete", method: "DELETE", path: "/api/v1/templates/msg_t1", idempotent: true,
        run: { try await $0.mailExtras.deleteTemplate(id: "msg_t1") }),
]

private let noteJSON = #"""
{"id":"note_1","html":"<p>Call back</p>","messageId":null,"authorName":"Anna","authorId":"u1","authorHasAvatar":false,
 "createdAt":"2026-11-21T10:00:00.000Z","updatedAt":"2026-11-21T11:00:00.000Z","canEdit":true,"canDelete":true}
"""#

private func checkNote(_ note: ConversationNote) {
    #expect(note.id == "note_1" && note.html == "<p>Call back</p>" && note.messageId == nil)
    #expect(note.authorName == "Anna" && note.authorId == "u1" && !note.authorHasAvatar)
    #expect(note.createdAt == date("2026-11-21T10:00:00.000Z") && note.updatedAt == date("2026-11-21T11:00:00.000Z"))
    #expect(note.canEdit && note.canDelete)
}

let mailExtrasCases2: [APICase] = [
    APICase(
        name: "notes.list", method: "GET", path: "/api/v1/messages/msg_1/notes", response: #"{"notes":[\#(noteJSON)]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in checkNote(try #require(try await client.mailExtras.notes(messageID: "msg_1").first)) }),
    APICase(
        name: "notes.add", method: "POST", path: "/api/v1/messages/msg_1/notes",
        body: #"{"html":"<p>Call back</p>","attachToMessage":true}"#, status: 201, response: #"{"note":\#(noteJSON)}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            checkNote(try await client.mailExtras.addNote(messageID: "msg_1", html: "<p>Call back</p>", attachToMessage: true))
        }),
    APICase(
        name: "notes.add (conversation note)", method: "POST", path: "/api/v1/messages/msg_1/notes",
        body: #"{"html":"<p>Call back</p>"}"#, status: 201, response: #"{"note":\#(noteJSON)}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            checkNote(try await client.mailExtras.addNote(messageID: "msg_1", html: "<p>Call back</p>"))
        }),
    APICase(
        name: "notes.update", method: "PATCH", path: "/api/v1/messages/msg_1/notes/note_1", body: #"{"html":"<p>Call back</p>"}"#,
        response: #"{"note":\#(noteJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            checkNote(try await client.mailExtras.updateNote(messageID: "msg_1", noteID: "note_1", html: "<p>Call back</p>"))
        }),
    APICase(
        name: "notes.delete", method: "DELETE", path: "/api/v1/messages/msg_1/notes/note_1", idempotent: true,
        run: { try await $0.mailExtras.deleteNote(messageID: "msg_1", noteID: "note_1") }),
    APICase(
        name: "unsubscribe.one-click", method: "POST", path: "/api/v1/messages/msg_1/unsubscribe",
        body: #"{"action":"unsubscribe_and_trash"}"#, response: #"{"ok":true,"method":"one-click","trashedCount":4}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let result = try await client.mailExtras.unsubscribe(messageID: "msg_1", action: .unsubscribeAndTrash)
            #expect(result.ok && result.method == .oneClick && result.trashedCount == 4 && result.url == nil && result.preview == nil)
        }),
    APICase(
        name: "unsubscribe.link", method: "POST", path: "/api/v1/messages/msg_1/unsubscribe", body: "{}",
        response: #"{"ok":true,"method":"link","url":"https://news.example/unsub?id=1"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let result = try await client.mailExtras.unsubscribe(messageID: "msg_1")
            #expect(result.method == .link && result.url == URL(string: "https://news.example/unsub?id=1"))
        }),
    APICase(
        name: "unsubscribe.preview", method: "POST", path: "/api/v1/messages/msg_1/unsubscribe",
        body: #"{"action":"unsubscribe_and_trash","previewOnly":true}"#,
        response: #"{"ok":true,"preview":{"sender":"news@example.com","count":12}}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let result = try await client.mailExtras.unsubscribe(messageID: "msg_1", action: .unsubscribeAndTrash, previewOnly: true)
            #expect(result.preview == UnsubscribeResult.Preview(sender: "news@example.com", count: 12) && result.method == nil)
        }),
    APICase(
        name: "authentication.available", method: "GET", path: "/api/v1/messages/msg_1/authentication",
        response: #"""
        {"available":true,"spf":{"status":"PASS","detail":"203.0.113.9"},"dkim":{"status":"PASS","detail":"example.com"},"dmarc":null,
         "signedBy":"example.com","mailedBy":"example.com","senderIp":"203.0.113.9","encryption":"TLSv1.3","aligned":true}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            guard case .available(let auth) = try await client.mailExtras.authentication(messageID: "msg_1") else {
                Issue.record("expected available")
                return
            }
            #expect(auth.spf == AuthenticationMethod(status: "PASS", detail: "203.0.113.9") && auth.dmarc == nil)
            #expect(auth.signedBy == "example.com" && auth.senderIp == "203.0.113.9" && auth.encryption == "TLSv1.3" && auth.aligned == true)
        }),
    APICase(
        name: "authentication.unavailable", method: "GET", path: "/api/v1/messages/msg_1/authentication",
        response: #"{"available":false,"reason":"not-retained"}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.mailExtras.authentication(messageID: "msg_1") == .unavailable(reason: "not-retained"))
        }),
    APICase(
        name: "bimi-logo", method: "GET", path: "/api/v1/messages/msg_1/bimi-logo", response: "<svg/>", idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.mailExtras.bimiLogo(messageID: "msg_1") == Data("<svg/>".utf8))
        }),
    APICase(
        name: "opens", method: "GET", path: "/api/v1/messages/msg_1/opens",
        response: #"""
        {"tracking":{"openCount":2,"firstOpenedAt":"2026-11-21T10:00:00.000Z","lastOpenedAt":"2026-11-21T12:00:00.000Z","onlyAutomated":false,
          "opens":[{"openedAt":"2026-11-21T10:00:00.000Z","client":"Apple Mail","device":"iPhone","country":"DE","city":null,"automated":false}]}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let tracking = try #require(try await client.mailExtras.opens(messageID: "msg_1"))
            #expect(tracking.openCount == 2 && !tracking.onlyAutomated && tracking.lastOpenedAt == date("2026-11-21T12:00:00.000Z"))
            #expect(tracking.opens.first?.client == "Apple Mail" && tracking.opens.first?.city == nil && tracking.opens.first?.automated == false)
        }),
    APICase(
        name: "opens.none", method: "GET", path: "/api/v1/messages/msg_1/opens", response: #"{"tracking":null}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.mailExtras.opens(messageID: "msg_1") == nil)
        }),
    APICase(
        name: "save-to-drive", method: "POST", path: "/api/v1/messages/msg_1/attachments/att_1/save-to-drive",
        response: #"""
        {"item":{"id":"drv_1","kind":"file","name":"a.pdf","size":1234,"contentType":"application/pdf","parentId":null,"ownerId":"u1",
          "ownerName":"Anna","ownerHasAvatar":false,"role":"owner","shared":false,"linkToken":null,"trashedAt":null,
          "updatedAt":"2026-11-22T10:00:00.000Z"},"alreadySaved":true}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let result = try await client.mailExtras.saveToDrive(messageID: "msg_1", attachmentID: "att_1")
            #expect(result.alreadySaved && result.item.id == "drv_1" && result.item.size == 1234 && result.item.role == "owner")
            #expect(result.item.trashedAt == nil && result.item.updatedAt == date("2026-11-22T10:00:00.000Z"))
        }),
    APICase(
        name: "save-to-drive (first save)", method: "POST", path: "/api/v1/messages/msg_1/attachments/att_1/save-to-drive",
        response: #"""
        {"item":{"id":"drv_1","kind":"file","name":"a.pdf","size":1234,"contentType":"application/pdf","parentId":null,"ownerId":"u1",
          "ownerName":"Anna","ownerHasAvatar":false,"role":"owner","shared":false,"linkToken":null,"trashedAt":null,
          "updatedAt":"2026-11-22T10:00:00.000Z"}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.mailExtras.saveToDrive(messageID: "msg_1", attachmentID: "att_1").alreadySaved == false)
        }),
]
