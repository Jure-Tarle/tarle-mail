import Foundation
import Testing
import TMModel
import TMNetworking
import TMServerAPI
@testable import TMFeatures

@MainActor
struct MailboxesAdminModelTests {
    private let accounts = "\(adminBase)/accounts"
    private let mailboxes = "\(adminBase)/mailboxes"

    private func mailboxList(_ id: String, _ local: String) -> String {
        #"{"mailboxes":[{"id":"\#(id)","localPart":"\#(local)","displayName":null,"domainId":"dom_1","hostname":"example.com"}]}"#
    }

    private func settingsJSON(_ id: String, local: String, type: String = "shared") -> String {
        """
        {"mailbox":{"id":"\(id)","userId":"u2","domainId":"dom_1","localPart":"\(local)","hostname":"example.com",
         "displayName":"Team","signature":null,"autoReplyEnabled":false,"autoReplySubject":"","autoReplyBody":"",
         "useAllDomains":true,"type":"\(type)","disabled":false,"hasAvatar":false,"permission":"full_access",
         "canManageSharing":true,"isPrimary":false,"createdAt":"2026-10-01T08:00:00.000Z"}}
        """
    }

    private func storageJSON(canEdit: Bool = true) -> String {
        """
        {"storage":{"usedBytes":1000,"limitBytes":null,"dailySendLimit":null,"sentToday":3,
         "own":{"storageLimitBytes":null,"dailySendLimit":null},"defaults":{"storageBytes":null,"dailySend":200},
         "canEditLimits":\(canEdit)}}
        """
    }

    private func ownershipJSON(type: String = "shared", canChange: Bool = true, primary: Bool = false) -> String {
        """
        {"type":"\(type)","ownerUserId":"u2","ownerName":"Bob","ownerEmail":"bob@example.com","isPrimary":\(primary),
         "canChange":\(canChange),"accounts":[{"id":"u3","name":"Carla","email":"carla@example.com"}]}
        """
    }

    private let accessJSON = """
        {"members":[{"id":"a1","userId":"u3","userEmail":"carla@example.com","userName":"Carla","permission":"read_only",
          "createdAt":"2026-10-02T08:00:00.000Z"}],
         "availableUsers":[{"id":"u4","email":"dora@example.com","name":"Dora","role":"user"}]}
        """

    private let aliasesJSON = """
        {"aliases":[{"id":"als_1","domainId":"dom_1","localPart":"info","hostname":"example.com","createdAt":"2026-10-02T08:00:00.000Z"}],
         "availableDomains":[{"id":"dom_1","hostname":"example.com"}]}
        """

    private func make(canEditLimits: Bool = true, type: String = "shared") async throws -> (model: MailboxesAdminModel, f: AdminFixture) {
        let f = try await AdminFixture.unlocked()
        f.http.json("GET", accounts, accountListJSON([accountJSON("u2", name: "Bob"), accountJSON("u3", name: "Carla", deleted: true)]))
        f.http.json("GET", "\(accounts)/u2/mailboxes", mailboxList("mb_1", "team"))
        f.http.json("GET", "\(mailboxes)/mb_1", settingsJSON("mb_1", local: "team", type: type))
        f.http.json("GET", "\(mailboxes)/mb_1/storage", storageJSON(canEdit: canEditLimits))
        f.http.json("GET", "\(mailboxes)/mb_1/ownership", ownershipJSON(type: type))
        f.http.json("GET", "\(mailboxes)/mb_1/access", accessJSON)
        f.http.json("GET", "\(mailboxes)/mb_1/aliases", aliasesJSON)
        return (MailboxesAdminModel(context: f.context), f)
    }

    @Test func listsTheMailboxesOfActiveAccounts() async throws {
        let (model, f) = try await make()
        await model.load()
        #expect(model.state == .loaded && model.rows.map(\.address) == ["team@example.com"])
        #expect(model.rows.first?.ownerName == "Bob")
        // The deleted account's mailboxes are not asked for.
        #expect(f.http.requests("GET", "\(accounts)/u3/mailboxes").isEmpty)
        model.query = "bob"
        #expect(model.filteredRows.count == 1)
        model.query = "nobody"
        #expect(model.filteredRows.isEmpty)
    }

    @Test func rowsCarryTypeStorageAndSendLimitWhenTheServerReportsThem() async throws {
        let f = try await AdminFixture.unlocked()
        f.http.json("GET", accounts, accountListJSON([accountJSON("u2", name: "Bob")]))
        f.http.json(
            "GET", "\(accounts)/u2/mailboxes",
            """
            {"mailboxes":[
             {"id":"mb_1","localPart":"bob","displayName":null,"domainId":"dom_1","hostname":"example.com","type":"personal",
              "storageUsedBytes":1500,"storageLimitBytes":5368709120,"dailySendLimit":200},
             {"id":"mb_2","localPart":"team","displayName":"Team","domainId":"dom_1","hostname":"example.com","type":"shared",
              "storageUsedBytes":0,"storageLimitBytes":null,"dailySendLimit":null}]}
            """)
        let model = MailboxesAdminModel(context: f.context)
        await model.load()
        let personal = try #require(model.rows.first { $0.id == "mb_1" })
        #expect(personal.type == .personal && personal.storageUsedBytes == 1500)
        #expect(personal.storageLimitBytes == 5_368_709_120 && personal.dailySendLimit == 200)
        // A shared mailbox without limits: used is known, both limits are nil (unlimited).
        let shared = try #require(model.rows.first { $0.id == "mb_2" })
        #expect(shared.type == .shared && shared.storageUsedBytes == 0 && shared.storageLimitBytes == nil && shared.dailySendLimit == nil)
    }

    @Test func rowsFromAnOlderServerHaveNoTypeOrStorage() async throws {
        let (model, _) = try await make()
        await model.load()
        let row = try #require(model.rows.first)
        #expect(row.type == nil && row.storageUsedBytes == nil && row.storageLimitBytes == nil && row.dailySendLimit == nil)
    }

    @Test func detailCollectsSettingsStorageOwnershipAccessAndAliases() async throws {
        let (model, _) = try await make()
        await model.loadDetail(id: "mb_1")
        let detail = try #require(model.detail)
        #expect(model.detailState == .loaded && detail.address == "team@example.com" && detail.isShared)
        #expect(detail.storage.sentToday == 3 && detail.ownership.ownerName == "Bob")
        #expect(detail.access?.members.map(\.userName) == ["Carla"] && detail.aliases?.aliases.map(\.address) == ["info@example.com"])
        #expect(model.permissionLevels == [.readOnly, .sendOnBehalf, .sendAs, .fullAccess])
    }

    @Test func aPersonalMailboxHasNoAccessList() async throws {
        let (model, f) = try await make(type: "personal")
        await model.loadDetail(id: "mb_1")
        #expect(model.detail?.access == nil)
        #expect(f.http.requests("GET", "\(mailboxes)/mb_1/access").isEmpty)
        #expect(await model.grant(userID: "u4", permission: .readOnly) == false && model.problem == .forbidden)
    }

    @Test func createsPersonalAndSharedMailboxes() async throws {
        let (model, f) = try await make()
        f.http.json("POST", mailboxes, #"{"id":"mb_2","address":"sales@example.com","type":"shared"}"#, status: 201)
        #expect(await model.create(domainID: "dom_1", localPart: "a b") == nil)
        #expect(model.problem == .invalid("Enter the part of the address before the @."))
        #expect(f.http.requests("POST", mailboxes).isEmpty)

        let shared = await model.create(
            domainID: "dom_1", localPart: " sales ", displayName: " Sales ", type: .shared, ownerUserID: "u2")
        #expect(shared?.id == "mb_2")
        let sent = try jsonBody(try #require(f.http.requests("POST", mailboxes).last))
        #expect(sent["localPart"] as? String == "sales" && sent["type"] as? String == "shared")
        #expect(sent["displayName"] as? String == "Sales" && sent["ownerUserId"] == nil)

        _ = await model.create(domainID: "dom_1", localPart: "bob2", ownerUserID: "u2")
        let personal = try jsonBody(try #require(f.http.requests("POST", mailboxes).last))
        #expect(personal["type"] == nil && personal["ownerUserId"] as? String == "u2")
    }

    @Test func sharedMailboxWithoutTheTeamLicenceIsForbidden() async throws {
        let (model, f) = try await make()
        f.http.fail("POST", mailboxes, .forbidden(body: Data(#"{"error":"Team licence required"}"#.utf8)))
        #expect(await model.create(domainID: "dom_1", localPart: "sales", type: .shared) == nil)
        #expect(model.problem == .forbidden)
    }

    @Test func updatesLimitsAndSendsNullToFollowTheDefault() async throws {
        let (model, f) = try await make()
        f.http.json("PATCH", "\(mailboxes)/mb_1", settingsJSON("mb_1", local: "team"))
        await model.loadDetail(id: "mb_1")
        #expect(await model.updateLimits(storageLimitGb: .set(5), dailySendLimit: .clear))
        let sent = try jsonBody(try #require(f.http.requests("PATCH", "\(mailboxes)/mb_1").last))
        #expect(sent["storageLimitGb"] as? Double == 5 && sent["dailySendLimit"] is NSNull)
        #expect(await model.updateLimits(storageLimitGb: .set(-1)) == false)
        #expect(model.problem == .invalid("The storage limit must be 0 or more."))
        #expect(f.http.requests("PATCH", "\(mailboxes)/mb_1").count == 1)
    }

    @Test func limitsAreReadOnlyWithoutTheRight() async throws {
        let (model, f) = try await make(canEditLimits: false)
        await model.loadDetail(id: "mb_1")
        #expect(await model.updateLimits(dailySendLimit: .set(10)) == false && model.problem == .forbidden)
        #expect(f.http.requests("PATCH", "\(mailboxes)/mb_1").isEmpty)
    }

    @Test func deleteNeedsTheAddressTyped() async throws {
        let (model, f) = try await make()
        f.http.json("DELETE", "\(mailboxes)/mb_1", #"{"ok":true}"#)
        await model.load()
        let mailbox = try #require(model.rows.first?.mailbox)
        #expect(model.confirmationName(for: mailbox) == "team@example.com")
        #expect(await model.delete(mailbox, confirmation: "team") == false && model.problem == .confirmationMismatch)
        #expect(f.http.requests("DELETE", "\(mailboxes)/mb_1").isEmpty)
        #expect(await model.delete(mailbox, confirmation: "team@example.com"))
        #expect(model.rows.isEmpty)
    }

    @Test func changesOwnership() async throws {
        let (model, f) = try await make()
        f.http.json("POST", "\(mailboxes)/mb_1/ownership", #"{"ok":true}"#)
        await model.loadDetail(id: "mb_1")
        #expect(model.ownerCandidates.map(\.id) == ["u3"])
        #expect(await model.changeOwnership(to: .personal(ownerUserID: "u3")))
        let sent = try jsonBody(try #require(f.http.requests("POST", "\(mailboxes)/mb_1/ownership").last))
        #expect(sent["type"] as? String == "personal" && sent["ownerUserId"] as? String == "u3")
    }

    @Test func aPrimaryMailboxCannotChangeOwner() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(mailboxes)/mb_1/ownership", ownershipJSON(type: "personal", canChange: true, primary: true))
        await model.loadDetail(id: "mb_1")
        #expect(await model.changeOwnership(to: .shared) == false && model.problem == .forbidden)
        #expect(f.http.requests("POST", "\(mailboxes)/mb_1/ownership").isEmpty)
    }

    @Test func grantsAndRevokesAccessAtEachLevel() async throws {
        let (model, f) = try await make()
        f.http.json("POST", "\(mailboxes)/mb_1/access", #"{"ok":true}"#)
        f.http.json("DELETE", "\(mailboxes)/mb_1/access", #"{"ok":true}"#)
        await model.loadDetail(id: "mb_1")
        for level in model.permissionLevels {
            #expect(await model.grant(userID: "u4", permission: level))
            let sent = try jsonBody(try #require(f.http.requests("POST", "\(mailboxes)/mb_1/access").last))
            #expect(sent["userId"] as? String == "u4" && sent["permission"] as? String == level.rawValue)
        }
        #expect(f.http.requests("POST", "\(mailboxes)/mb_1/access").count == 4)
        #expect(await model.revoke(userID: "u3"))
        #expect(queryItems(try #require(f.http.requests("DELETE", "\(mailboxes)/mb_1/access").last))["userId"] == "u3")
    }

    @Test func addsAndRemovesAliases() async throws {
        let (model, f) = try await make()
        let both = #"{"aliases":[{"id":"als_1","domainId":"dom_1","localPart":"info","hostname":"example.com","createdAt":"2026-10-02T08:00:00.000Z"},{"id":"als_2","domainId":"dom_1","localPart":"sales","hostname":"example.com","createdAt":"2026-10-03T08:00:00.000Z"}]}"#
        f.http.json("POST", "\(mailboxes)/mb_1/aliases", both, status: 201)
        f.http.json("DELETE", "\(mailboxes)/mb_1/aliases", #"{"aliases":[]}"#)
        await model.loadDetail(id: "mb_1")
        #expect(await model.addAlias(domainID: "dom_1", localPart: "x@y") == false)
        #expect(await model.addAlias(domainID: "dom_1", localPart: " sales "))
        #expect(model.detail?.aliases?.aliases.map(\.localPart) == ["info", "sales"])
        let sent = try jsonBody(try #require(f.http.requests("POST", "\(mailboxes)/mb_1/aliases").last))
        #expect(sent["localPart"] as? String == "sales" && sent["domainId"] as? String == "dom_1")
        let first = try #require(model.detail?.aliases?.aliases.first)
        #expect(await model.removeAlias(first))
        #expect(queryItems(try #require(f.http.requests("DELETE", "\(mailboxes)/mb_1/aliases").last))["aliasId"] == "als_1")
        #expect(model.detail?.aliases?.aliases.isEmpty == true)
    }

    @Test func missingMailboxIsNamed() async throws {
        let (model, f) = try await make()
        f.http.fail("GET", "\(mailboxes)/mb_1", .notFound(body: Data()))
        await model.loadDetail(id: "mb_1")
        #expect(model.detailState == .failed(.notFound) && model.detail == nil)
    }
}
