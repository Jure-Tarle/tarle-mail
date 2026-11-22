import Foundation
@testable import TMJMAP

/// JSON modelled on what `src/lib/jmap/*.ts` of the server produces (session.ts, mailboxes.ts, email-objects.ts,
/// emails.ts, identities.ts, handler.ts). Not recorded from a live server yet: the contract tests do that.
enum Fixtures {
    static func session(origin: String, core: String = FakeJMAPServer.defaultCore, state: String) -> String {
        """
        {"capabilities":{"urn:ietf:params:jmap:core":\(core),"urn:ietf:params:jmap:mail":{},"urn:ietf:params:jmap:submission":{}},
        "accounts":{"usr_1":{"name":"jure@example.com","isPersonal":true,"isReadOnly":false,"accountCapabilities":{
        "urn:ietf:params:jmap:mail":{"maxMailboxesPerEmail":1,"maxMailboxDepth":2,"maxSizeMailboxName":80,
        "maxSizeAttachmentsPerEmail":20971520,"emailQuerySortOptions":["receivedAt","sentAt","subject","from","size","hasKeyword"],
        "mayCreateTopLevelMailbox":false},
        "urn:ietf:params:jmap:submission":{"maxDelayedSend":0,"submissionExtensions":{}}}}},
        "primaryAccounts":{"urn:ietf:params:jmap:mail":"usr_1","urn:ietf:params:jmap:submission":"usr_1"},
        "username":"jure@example.com",
        "apiUrl":"\(origin)/jmap/api",
        "downloadUrl":"\(origin)/jmap/download/{accountId}/{blobId}/{name}?type={type}",
        "uploadUrl":"\(origin)/jmap/upload/{accountId}",
        "eventSourceUrl":"\(origin)/jmap/eventsource?types={types}&closeafter={closeafter}&ping={ping}",
        "state":"\(state)"}
        """
    }

    static func problem(_ kind: String, status: Int, detail: String = "problem", extra: String = "") -> String {
        #"{"type":"urn:ietf:params:jmap:error:\#(kind)","status":\#(status),"detail":"\#(detail)"\#(extra)}"#
    }

    /// `{"methodResponses": [...], "sessionState": ...}` as `processRequest` returns it.
    static func envelope(_ responses: [JMAPInvocation], sessionState: String, createdIds: [String: String]? = nil) -> String {
        struct Out: Encodable {
            var methodResponses: [JMAPInvocation]
            var createdIds: [String: String]?
            var sessionState: String
        }
        let data = try! JSONEncoder().encode(Out(methodResponses: responses, createdIds: createdIds, sessionState: sessionState))
        return String(decoding: data, as: UTF8.self)
    }

    static func invocation(_ name: String, _ arguments: String, _ callId: String) -> JMAPInvocation {
        JMAPInvocation(name: name, arguments: try! JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8)), callId: callId)
    }

    /// `["error", {type}, callId]`, how `processor.ts` reports a failed call.
    static func error(_ type: String, _ callId: String, description: String? = nil) -> JMAPInvocation {
        let extra = description.map { #","description":"\#($0)""# } ?? ""
        return invocation("error", #"{"type":"\#(type)"\#(extra)}"#, callId)
    }

    // MARK: Method responses

    /// `buildAllMailboxes`: the account mailbox, the system folders, a user folder.
    static let mailboxGet = """
        {"accountId":"usr_1","state":"c1:42:0123456789abcdef","notFound":[],"list":[
        {"id":"mb1","name":"Jure <jure@example.com>","parentId":null,"role":null,"sortOrder":0,"totalEmails":12,"unreadEmails":3,
         "totalThreads":12,"unreadThreads":3,"isSubscribed":true,
         "myRights":{"mayReadItems":true,"mayAddItems":true,"mayRemoveItems":true,"maySetSeen":true,"maySetKeywords":true,
         "mayCreateChild":true,"mayRename":false,"mayDelete":false,"maySubmit":true}},
        {"id":"mb1~inbox","name":"Inbox","parentId":"mb1","role":"inbox","sortOrder":1,"totalEmails":5,"unreadEmails":3,
         "totalThreads":5,"unreadThreads":3,"isSubscribed":true,
         "myRights":{"mayReadItems":true,"mayAddItems":true,"mayRemoveItems":true,"maySetSeen":true,"maySetKeywords":true,
         "mayCreateChild":true,"mayRename":false,"mayDelete":false,"maySubmit":true}},
        {"id":"mb1~f~fld_7","name":"Rechnungen","parentId":"mb1","role":null,"sortOrder":10,"totalEmails":2,"unreadEmails":0,
         "totalThreads":2,"unreadThreads":0,"isSubscribed":true,
         "myRights":{"mayReadItems":true,"mayAddItems":true,"mayRemoveItems":true,"maySetSeen":true,"maySetKeywords":true,
         "mayCreateChild":true,"mayRename":true,"mayDelete":true,"maySubmit":true}}]}
        """

    /// `emailGet` with `fetchTextBodyValues` and `fetchHTMLBodyValues` for a received message with one attachment and
    /// one inline image, and a plain draft. Dates carry milliseconds as `toISOString()` writes them.
    static let emailGetWithBodies = """
        {"accountId":"usr_1","state":"c1:42:0123456789abcdef","notFound":["msg_gone"],"list":[
        {"id":"msg_1","threadId":"thr_1","mailboxIds":{"mb1~inbox":true},"keywords":{"$seen":true,"$flagged":true},
         "size":2310,"receivedAt":"2026-11-20T09:15:30.123Z","sentAt":"2026-11-20T09:15:30.123Z",
         "messageId":["abc123@mail.example.org"],"inReplyTo":["prev42@example.com"],"references":["root1@example.com","prev42@example.com"],
         "from":[{"name":"Anna Müller","email":"anna@example.org"}],"to":[{"name":null,"email":"jure@example.com"}],
         "cc":[{"name":"Bob","email":"bob@example.org"}],"bcc":null,"replyTo":null,
         "subject":"Angebot Überarbeitung","hasAttachment":true,"preview":"Hallo Jure, anbei das Angebot",
         "bodyValues":{"1":{"value":"Hallo Jure,\\nanbei das Angebot.","isEncodingProblem":false,"isTruncated":false},
                       "2":{"value":"<p>Hallo Jure,</p><p>anbei das <b>Angebot</b>.</p>","isEncodingProblem":false,"isTruncated":false}},
         "textBody":[{"partId":"1","blobId":null,"size":30,"headers":[],"name":null,"type":"text/plain","charset":"utf-8","disposition":null,"cid":null,"language":null,"location":null}],
         "htmlBody":[{"partId":"2","blobId":null,"size":50,"headers":[],"name":null,"type":"text/html","charset":"utf-8","disposition":null,"cid":null,"language":null,"location":null}],
         "attachments":[
           {"partId":null,"blobId":"att~att_9","size":1500,"headers":[],"name":"angebot.pdf","type":"application/pdf","charset":null,"disposition":"attachment","cid":null,"language":null,"location":null},
           {"partId":null,"blobId":"att~att_10","size":200,"headers":[],"name":"logo.png","type":"image/png","charset":null,"disposition":"inline","cid":"logo@x","language":null,"location":null}],
         "header:message-id":" <abc123@mail.example.org>","header:subject:asText":"Angebot Überarbeitung","header:from:asAddresses":[{"name":"Anna Müller","email":"anna@example.org"}]},
        {"id":"msg_2","threadId":"msg_2","mailboxIds":{"mb1~drafts":true},"keywords":{"$seen":true,"$draft":true},
         "size":5,"receivedAt":"2026-11-21T08:00:00.000Z","sentAt":"2026-11-21T08:00:00.000Z",
         "messageId":null,"inReplyTo":null,"references":null,
         "from":[{"name":null,"email":"jure@example.com"}],"to":null,"cc":null,"bcc":null,"replyTo":null,
         "subject":null,"hasAttachment":false,"preview":"Entwurf",
         "bodyValues":{"1":{"value":"Entwurf","isEncodingProblem":false,"isTruncated":false}},
         "textBody":[{"partId":"1","blobId":null,"size":7,"headers":[],"name":null,"type":"text/plain","charset":"utf-8","disposition":null,"cid":null,"language":null,"location":null}],
         "htmlBody":[{"partId":"1","blobId":null,"size":7,"headers":[],"name":null,"type":"text/plain","charset":"utf-8","disposition":null,"cid":null,"language":null,"location":null}],
         "attachments":[]}]}
        """

    static let emailQuery = """
        {"accountId":"usr_1","queryState":"c1:42:0123456789abcdef","canCalculateChanges":false,"position":0,
         "ids":["msg_1","msg_2","msg_3"],"total":3}
        """

    static let identityGet = """
        {"accountId":"usr_1","state":"identities","notFound":[],"list":[
        {"id":"mb1~jure@example.com","name":"Jure Tarle","email":"jure@example.com","replyTo":null,"bcc":null,
         "textSignature":"","htmlSignature":"","mayDelete":false},
        {"id":"mb1~info@example.com","name":"Jure Tarle","email":"info@example.com","replyTo":null,"bcc":null,
         "textSignature":"","htmlSignature":"","mayDelete":false}]}
        """
}
