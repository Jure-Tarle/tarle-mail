import Foundation
import Testing
import TMModel
@testable import TMServerAPI

// Samples come from docs/native-api-b7.md and src/lib/admin/{accounts,mailboxes}.ts of the web repo (branch native-api).

private let accounts = "/api/v1/admin/accounts"
private let mailboxes = "/api/v1/admin/mailboxes"

private let accountJSON = #"""
{"id":"usr_1","email":"bob@example.com","name":"Bob","resetEmail":null,"role":"user","isPrimaryAdmin":false,"disabled":false,
 "hasAvatar":false,"canManageMailboxes":true,"canManageDomains":false,"canManageUsers":false,"calendarEnabled":true,
 "driveEnabled":true,"createdAt":"2026-11-01T08:00:00.000Z","lastSignInAt":null,"deletedAt":null}
"""#

private func expectBob(_ account: ManagedAccount) {
    #expect(account.id == "usr_1" && account.email == "bob@example.com" && account.name == "Bob" && account.resetEmail == nil)
    #expect(account.role == .user && !account.isPrimaryAdmin && !account.disabled && !account.hasAvatar)
    #expect(account.canManageMailboxes && !account.canManageDomains && !account.canManageUsers)
    #expect(account.calendarEnabled && account.driveEnabled)
    #expect(account.createdAt == date("2026-11-01T08:00:00.000Z") && account.lastSignInAt == nil && account.deletedAt == nil)
}

private let mailboxJSON = #"""
{"mailbox":{"id":"mb_1","userId":"usr_1","domainId":"dom_1","localPart":"team","hostname":"example.com","displayName":"Team",
 "signature":null,"autoReplyEnabled":false,"autoReplySubject":"Out of office","autoReplyBody":"","useAllDomains":true,
 "type":"shared","disabled":false,"hasAvatar":false,"permission":"full_access","canManageSharing":true,"isPrimary":false,
 "createdAt":"2026-10-01T08:00:00.000Z"}}
"""#

private let aliasesJSON = #"""
{"aliases":[{"id":"als_1","domainId":"dom_1","localPart":"info","hostname":"example.com","createdAt":"2026-10-02T08:00:00.000Z"}]}
"""#

private func expectInfoAlias(_ aliases: [MailboxAlias]) throws {
    let alias = try #require(aliases.first)
    #expect(aliases.count == 1 && alias.id == "als_1" && alias.domainId == "dom_1" && alias.address == "info@example.com")
    #expect(alias.createdAt == date("2026-10-02T08:00:00.000Z"))
}

let adminUsersCases: [APICase] = [
    APICase(
        name: "adminUsers.accounts", method: "GET", path: accounts,
        response: #"{"accounts":[\#(accountJSON)],"seats":{"limit":null,"used":3}}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let list = try await client.adminUsers.accounts()
            #expect(list.seats.limit == nil && list.seats.used == 3)
            expectBob(try #require(list.accounts.first))
        }),
    APICase(
        name: "adminUsers.createAccount", method: "POST", path: accounts,
        body: #"{"username":"bob","domainId":"dom_1","password":"secret-pass","role":"user","useAllDomains":false,"aliases":[{"domainId":"dom_2","localPart":"b"}]}"#,
        status: 201, response: #"{"account":\#(accountJSON)}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let account = try await client.adminUsers.createAccount(
                AdminAccountCreate(
                    username: "bob", domainID: "dom_1", password: "secret-pass", role: .user, useAllDomains: false,
                    aliases: [.init(domainID: "dom_2", localPart: "b")]))
            expectBob(account)
        }),
    APICase(
        name: "adminUsers.createAccount.minimal", method: "POST", path: accounts,
        body: #"{"username":"bob","domainId":"dom_1","password":"secret-pass"}"#,
        status: 201, response: #"{"account":\#(accountJSON)}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            _ = try await client.adminUsers.createAccount(AdminAccountCreate(username: "bob", domainID: "dom_1", password: "secret-pass"))
        }),
    APICase(
        name: "adminUsers.account", method: "GET", path: "\(accounts)/usr_1",
        response: #"""
        {"account":{"id":"usr_1","email":"bob@example.com","name":"Bob","role":"user","isPrimaryAdmin":false,"disabled":false,
         "canManageMailboxes":true,"canManageDomains":false,"canManageUsers":false,"calendarEnabled":true,"driveEnabled":false,
         "forwardingEmail":null,"canForwardEmail":true,"hasAvatar":false,"passwordSet":false,"editable":true,"canChangeRole":true,
         "canTransferPrimary":false}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let account = try await client.adminUsers.account(id: "usr_1")
            #expect(account.id == "usr_1" && account.role == .user && account.forwardingEmail == nil && !account.driveEnabled)
            #expect(account.canForwardEmail && !account.passwordSet && account.editable && account.canChangeRole)
            #expect(!account.canTransferPrimary && !account.hasAvatar)
        }),
    APICase(
        name: "adminUsers.updateAccount", method: "PATCH", path: "\(accounts)/usr_1",
        body: #"{"name":"Bob B.","role":"user","disabled":false,"canManageMailboxes":true,"canManageDomains":true,"canManageUsers":false,"calendarEnabled":true,"driveEnabled":false,"forwardingEmail":""}"#,
        idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            try await client.adminUsers.updateAccount(
                id: "usr_1",
                AdminAccountUpdate(
                    name: "Bob B.", role: .user, disabled: false, canManageMailboxes: true, canManageDomains: true,
                    canManageUsers: false, calendarEnabled: true, driveEnabled: false, forwardingEmail: ""))
        }),
    APICase(
        name: "adminUsers.updateAccount.passwordReset", method: "PATCH", path: "\(accounts)/usr_1",
        body: #"{"name":"Bob","role":"user","disabled":false,"canManageMailboxes":true,"password":"new-secret-1","stepUpToken":"step_token_123"}"#,
        idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            try await client.adminUsers.updateAccount(
                id: "usr_1",
                AdminAccountUpdate(
                    name: "Bob", role: .user, disabled: false, canManageMailboxes: true, password: "new-secret-1",
                    stepUpToken: "step_token_123"))
        }),
    APICase(
        name: "adminUsers.recoveryLink", method: "POST", path: "\(accounts)/usr_1/recovery",
        body: #"{"stepUpToken":"step_token_123"}"#,
        response: #"{"ok":true,"link":"https://mail.example.com/setup/passkey?token=abc","expiresInMinutes":30}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let link = try await client.adminUsers.recoveryLink(id: "usr_1", stepUpToken: "step_token_123")
            #expect(link.link == URL(string: "https://mail.example.com/setup/passkey?token=abc") && link.expiresInMinutes == 30)
        }),
    APICase(
        name: "adminUsers.accountMailboxes", method: "GET", path: "\(accounts)/usr_1/mailboxes",
        response: #"{"mailboxes":[{"id":"mb_1","localPart":"bob","displayName":null,"domainId":"dom_1","hostname":"example.com"}]}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let mailboxes = try await client.adminUsers.accountMailboxes(id: "usr_1")
            let first = try #require(mailboxes.first)
            #expect(first.id == "mb_1" && first.displayName == nil && first.address == "bob@example.com" && first.domainId == "dom_1")
            // An older server does not report type, storage or limits.
            #expect(first.type == nil && first.storageUsedBytes == nil && first.storageLimitBytes == nil && first.dailySendLimit == nil)
        }),
    APICase(
        name: "adminUsers.accountMailboxes.withStorage", method: "GET", path: "\(accounts)/usr_1/mailboxes",
        response: #"""
        {"mailboxes":[{"id":"mb_1","localPart":"bob","displayName":null,"domainId":"dom_1","hostname":"example.com","type":"personal",
          "storageUsedBytes":1500,"storageLimitBytes":5368709120,"dailySendLimit":200},
         {"id":"mb_2","localPart":"team","displayName":"Team","domainId":"dom_1","hostname":"example.com","type":"shared",
          "storageUsedBytes":0,"storageLimitBytes":null,"dailySendLimit":null}]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let mailboxes = try await client.adminUsers.accountMailboxes(id: "usr_1")
            #expect(mailboxes.count == 2)
            let personal = mailboxes[0]
            #expect(personal.type == .personal && personal.storageUsedBytes == 1500)
            #expect(personal.storageLimitBytes == 5_368_709_120 && personal.dailySendLimit == 200)
            let shared = mailboxes[1]
            #expect(shared.type == .shared && shared.storageUsedBytes == 0)
            #expect(shared.storageLimitBytes == nil && shared.dailySendLimit == nil)
        }),
    APICase(
        name: "adminUsers.accounts.withStorage", method: "GET", path: accounts,
        response: #"{"accounts":[\#(accountJSON.replacingOccurrences(of: "\"deletedAt\":null", with: "\"deletedAt\":null,\"storageUsedBytes\":2048"))],"seats":{"limit":null,"used":1}}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let account = try #require(try await client.adminUsers.accounts().accounts.first)
            expectBob(account)
            #expect(account.storageUsedBytes == 2048)
        }),
    APICase(
        name: "adminUsers.deleteAccounts", method: "DELETE", path: accounts,
        body: #"{"ids":["usr_1","usr_2"],"transferToId":"usr_3"}"#, response: #"{"ok":true,"deleted":2}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let deleted = try await client.adminUsers.deleteAccounts(ids: ["usr_1", "usr_2"], transferToID: "usr_3")
            #expect(deleted == 2)
        }),
    APICase(
        name: "adminUsers.deleteAccounts.withoutTransfer", method: "DELETE", path: accounts,
        body: #"{"ids":["usr_1"]}"#, response: #"{"ok":true,"deleted":1}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            _ = try await client.adminUsers.deleteAccounts(ids: ["usr_1"])
        }),
    APICase(
        name: "adminUsers.restoreAccount", method: "POST", path: "\(accounts)/usr_1/restore", idempotent: false,
        run: { try await $0.adminUsers.restoreAccount(id: "usr_1") }),
    APICase(
        name: "adminUsers.createMailbox", method: "POST", path: mailboxes,
        body: #"{"domainId":"dom_1","localPart":"team","displayName":"Team","type":"shared"}"#,
        response: #"{"id":"mb_9","address":"team@example.com","type":"shared"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let created = try await client.adminUsers.createMailbox(
                AdminMailboxCreate(domainID: "dom_1", localPart: "team", displayName: "Team", type: .shared))
            #expect(created.id == "mb_9" && created.address == "team@example.com" && created.type == .shared)
        }),
    APICase(
        name: "adminUsers.createMailbox.forOwner", method: "POST", path: mailboxes,
        body: #"{"domainId":"dom_1","localPart":"bob2","ownerUserId":"usr_1"}"#,
        response: #"{"id":"mb_10","address":"bob2@example.com","type":"personal"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let created = try await client.adminUsers.createMailbox(
                AdminMailboxCreate(domainID: "dom_1", localPart: "bob2", ownerUserID: "usr_1"))
            #expect(created.type == .personal)
        }),
    APICase(
        name: "adminUsers.mailbox", method: "GET", path: "\(mailboxes)/mb_1", response: mailboxJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let mailbox = try await client.adminUsers.mailbox(id: "mb_1")
            #expect(mailbox.id == "mb_1" && mailbox.hostname == "example.com" && mailbox.type == "shared")
            #expect(mailbox.permission == "full_access" && mailbox.canManageSharing && !mailbox.isPrimary)
        }),
    APICase(
        name: "adminUsers.updateMailbox", method: "PATCH", path: "\(mailboxes)/mb_1",
        body: #"{"displayName":"Team Mail","signature":null,"autoReplyEnabled":true,"useAllDomains":false,"storageLimitGb":0,"dailySendLimit":null}"#,
        response: mailboxJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let mailbox = try await client.adminUsers.updateMailbox(
                id: "mb_1",
                AdminMailboxUpdate(
                    displayName: .set("Team Mail"), signature: .clear, autoReplyEnabled: true, useAllDomains: false,
                    storageLimitGb: .set(0), dailySendLimit: .clear))
            #expect(mailbox.id == "mb_1")
        }),
    APICase(
        name: "adminUsers.updateMailbox.limitsOnly", method: "PATCH", path: "\(mailboxes)/mb_1",
        body: #"{"storageLimitGb":2.5,"dailySendLimit":500}"#, response: mailboxJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            _ = try await client.adminUsers.updateMailbox(
                id: "mb_1", AdminMailboxUpdate(storageLimitGb: .set(2.5), dailySendLimit: .set(500)))
        }),
    APICase(
        name: "adminUsers.deleteMailbox", method: "DELETE", path: "\(mailboxes)/mb_1", idempotent: false,
        run: { try await $0.adminUsers.deleteMailbox(id: "mb_1") }),
    APICase(
        name: "adminUsers.storage", method: "GET", path: "\(mailboxes)/mb_1/storage",
        response: #"""
        {"storage":{"usedBytes":1048576,"limitBytes":5368709120,"dailySendLimit":null,"sentToday":4,
         "own":{"storageLimitBytes":null,"dailySendLimit":null},"defaults":{"storageBytes":5368709120,"dailySend":null},
         "canEditLimits":true}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let storage = try await client.adminUsers.storage(mailboxID: "mb_1")
            #expect(storage.usedBytes == 1_048_576 && storage.limitBytes == 5_368_709_120 && storage.dailySendLimit == nil)
            #expect(storage.sentToday == 4 && storage.own.storageLimitBytes == nil && storage.defaults.storageBytes == 5_368_709_120)
            #expect(storage.defaults.dailySend == nil && storage.canEditLimits)
        }),
    APICase(
        name: "adminUsers.storage.detail", method: "GET", path: "\(mailboxes)/mb_1/storage", query: ["detail": "1"],
        response: #"""
        {"storage":{"usedBytes":0,"limitBytes":null,"dailySendLimit":null,"sentToday":0,
         "own":{"storageLimitBytes":0,"dailySendLimit":null},"defaults":{"storageBytes":null,"dailySend":null},"canEditLimits":false}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let storage = try await client.adminUsers.storage(mailboxID: "mb_1", detail: true)
            #expect(storage.limitBytes == nil && storage.own.storageLimitBytes == 0 && !storage.canEditLimits)
        }),
    APICase(
        name: "adminUsers.ownership", method: "GET", path: "\(mailboxes)/mb_1/ownership",
        response: #"""
        {"type":"personal","ownerUserId":"usr_1","ownerName":"Bob","ownerEmail":"bob@example.com","isPrimary":false,"canChange":true,
         "accounts":[{"id":"usr_1","name":"Bob","email":"bob@example.com"}]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let ownership = try await client.adminUsers.ownership(mailboxID: "mb_1")
            #expect(ownership.type == .personal && ownership.ownerUserId == "usr_1" && ownership.ownerName == "Bob")
            #expect(ownership.ownerEmail == "bob@example.com" && !ownership.isPrimary && ownership.canChange)
            #expect(ownership.accounts.map(\.id) == ["usr_1"])
        }),
    APICase(
        name: "adminUsers.changeOwnership.shared", method: "POST", path: "\(mailboxes)/mb_1/ownership",
        body: #"{"type":"shared"}"#, idempotent: true,
        run: { try await $0.adminUsers.changeOwnership(mailboxID: "mb_1", to: .shared) }),
    APICase(
        name: "adminUsers.changeOwnership.personal", method: "POST", path: "\(mailboxes)/mb_1/ownership",
        body: #"{"type":"personal","ownerUserId":"usr_2"}"#, idempotent: true,
        run: { try await $0.adminUsers.changeOwnership(mailboxID: "mb_1", to: .personal(ownerUserID: "usr_2")) }),
    APICase(
        name: "adminUsers.access", method: "GET", path: "\(mailboxes)/mb_1/access",
        response: #"""
        {"members":[{"id":"mac_1","userId":"usr_2","userEmail":"eve@example.com","userName":"Eve","permission":"send_on_behalf",
          "createdAt":"2026-11-05T09:00:00.000Z"}],
         "availableUsers":[{"id":"usr_3","email":"kim@example.com","name":"Kim","role":"admin"}]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let list = try await client.adminUsers.access(mailboxID: "mb_1")
            let member = try #require(list.members.first)
            #expect(member.id == "mac_1" && member.userId == "usr_2" && member.userEmail == "eve@example.com")
            #expect(member.userName == "Eve" && member.permission == .sendOnBehalf && member.createdAt == date("2026-11-05T09:00:00.000Z"))
            #expect(list.availableUsers.first?.role == .admin && list.availableUsers.first?.email == "kim@example.com")
        }),
    APICase(
        name: "adminUsers.grantAccess", method: "POST", path: "\(mailboxes)/mb_1/access",
        body: #"{"userId":"usr_2","permission":"full_access"}"#, idempotent: true,
        run: { try await $0.adminUsers.grantAccess(mailboxID: "mb_1", userID: "usr_2", permission: .fullAccess) }),
    APICase(
        name: "adminUsers.revokeAccess", method: "DELETE", path: "\(mailboxes)/mb_1/access", query: ["userId": "usr_2"],
        idempotent: true,
        run: { try await $0.adminUsers.revokeAccess(mailboxID: "mb_1", userID: "usr_2") }),
    APICase(
        name: "adminUsers.aliases", method: "GET", path: "\(mailboxes)/mb_1/aliases",
        response: #"{"aliases":[],"availableDomains":[{"id":"dom_1","hostname":"example.com"}]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let list = try await client.adminUsers.aliases(mailboxID: "mb_1")
            #expect(list.aliases.isEmpty && list.availableDomains.map(\.hostname) == ["example.com"])
        }),
    APICase(
        name: "adminUsers.addAlias", method: "POST", path: "\(mailboxes)/mb_1/aliases",
        body: #"{"domainId":"dom_1","localPart":"info"}"#, response: aliasesJSON, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            try expectInfoAlias(try await client.adminUsers.addAlias(mailboxID: "mb_1", domainID: "dom_1", localPart: "info"))
        }),
    APICase(
        name: "adminUsers.removeAlias", method: "DELETE", path: "\(mailboxes)/mb_1/aliases", query: ["aliasId": "als_1"],
        response: #"{"aliases":[]}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let aliases = try await client.adminUsers.removeAlias(mailboxID: "mb_1", aliasID: "als_1")
            #expect(aliases.isEmpty)
        }),
]
