import Foundation
import Testing
import TMNetworking
import TMServerAPI
@testable import TMFeatures

private func auditEntries(_ count: Int, from start: Int = 0) -> String {
    let entries = (start..<(start + count)).map {
        #"{"id":"a\#($0)","action":"auth.login","metadata":null,"createdAt":"2026-11-22T10:00:00.000Z","actorEmail":"a@example.com","targetEmail":null,"mailboxLocalPart":null,"mailboxHostname":null}"#
    }
    return #"{"auditLogs":[\#(entries.joined(separator: ","))]}"#
}

private func activityEntries(_ count: Int, from start: Int = 0) -> String {
    let entries = (start..<(start + count)).map {
        #"{"id":"v\#($0)","action":"auth.logout","metadata":null,"createdAt":"2026-11-22T10:00:00.000Z","actorEmail":"a@example.com"}"#
    }
    return #"{"activities":[\#(entries.joined(separator: ","))]}"#
}

@MainActor
struct SystemAdminModelTests {
    private let system = "\(adminBase)/system"

    private func make(profile: String = adminProfileJSON()) async throws -> (model: SystemAdminModel, f: AdminFixture) {
        let f = try await AdminFixture.unlocked(profile: profile)
        return (SystemAdminModel(context: f.context), f)
    }

    private let webhookJSON = """
        {"id":"wh_1","url":"https://hooks.example.com/in","description":null,"events":["message.inbound"],"enabled":true,
         "maxAttempts":5,"createdAt":"2026-11-01T08:00:00.000Z","stats":{"total":4,"delivered":3,"failing":1,"pending":0,"lastAttemptAt":1795000000000}}
        """

    // MARK: Primary only

    @Test func delegatedAdminsGetNoSystemArea() async throws {
        let (model, f) = try await make(profile: adminProfileJSON(primary: false, canManageUsers: true, canManageDomains: true))
        #expect(!model.isAvailable)
        f.http.json("GET", "\(system)/general", #"{"outboundAttachmentMaxMb":10}"#)
        await model.loadGeneral()
        #expect(model.generalState == .failed(.forbidden))
        await model.loadAudit()
        #expect(model.audit.state == .failed(.forbidden))
        #expect(await model.createBackup() == nil && model.problem == .forbidden)
        #expect(f.http.requests("GET", "\(system)/general").isEmpty)
    }

    @Test func primaryAdminWithTheSystemScopeHasIt() async throws {
        let (model, _) = try await make()
        #expect(model.isAvailable)
    }

    // MARK: General, providers, usage

    @Test func generalSettingsLoadAndSaveWithValidation() async throws {
        let (model, f) = try await make()
        let general = #"{"outboundAttachmentMaxMb":10,"driveStorageLimitGb":null,"defaultMailboxStorageLimitGb":5,"defaultMailboxDailySendLimit":null}"#
        f.http.json("GET", "\(system)/general", general)
        f.http.json("PUT", "\(system)/general", general)
        await model.loadGeneral()
        #expect(model.generalState == .loaded && model.general?.outboundAttachmentMaxMb == 10)
        #expect(await model.updateGeneral(GeneralSettingsUpdate(outboundAttachmentMaxMb: 26)) == false)
        #expect(await model.updateGeneral(GeneralSettingsUpdate(driveStorageLimitGb: .set(-1))) == false)
        #expect(await model.updateGeneral(GeneralSettingsUpdate(defaultMailboxDailySendLimit: .set(-5))) == false)
        #expect(f.http.requests("PUT", "\(system)/general").isEmpty)
        #expect(await model.updateGeneral(GeneralSettingsUpdate(outboundAttachmentMaxMb: 20, defaultMailboxStorageLimitGb: .clear)))
        let sent = try jsonBody(try #require(f.http.requests("PUT", "\(system)/general").last))
        #expect(sent["outboundAttachmentMaxMb"] as? Int == 20 && sent["defaultMailboxStorageLimitGb"] is NSNull)
    }

    @Test func providersAndTheirLimits() async throws {
        let (model, f) = try await make()
        let list = #"{"providers":[{"provider":"resend","configured":true,"summary":"re_***","limit":{"daily":100,"monthly":null},"usage":{"today":3,"month":40}}]}"#
        f.http.json("GET", "\(system)/providers", list)
        f.http.json("PUT", "\(system)/providers/resend", #"{"status":null}"#)
        await model.loadProviders()
        #expect(model.providers.first?.provider == .resend && model.providers.first?.limit.daily == 100)
        #expect(await model.setProviderLimit(.resend, daily: -1, monthly: nil) == false)
        #expect(await model.setProviderLimit(.resend, daily: 200, monthly: nil))
        let sent = try jsonBody(try #require(f.http.requests("PUT", "\(system)/providers/resend").last))
        #expect((sent["limit"] as? [String: Any])?["daily"] as? Int == 200)
        #expect((sent["limit"] as? [String: Any])?["monthly"] is NSNull)
    }

    @Test func billingDayIsOneToTwentyEight() async throws {
        let (model, f) = try await make()
        f.http.json("PUT", "\(system)/usage", #"{"billingDay":15}"#)
        #expect(await model.setBillingDay(0) == false && model.problem == .invalid("The billing day is 1 to 28."))
        #expect(await model.setBillingDay(29) == false)
        #expect(f.http.requests("PUT", "\(system)/usage").isEmpty)
    }

    @Test func aiUsagePagesForwardAndBack() async throws {
        let (model, f) = try await make()
        func page(_ number: Int) -> String {
            #"{"totals":{"requests":1,"inputTokens":1,"outputTokens":1,"totalTokens":2,"costUsdMicros":0,"pricedRequests":0},"daily":[],"timeZone":"UTC","rows":[],"page":\#(number),"pageSize":20,"totalPages":2}"#
        }
        f.http.json("GET", "\(system)/ai-usage", page(1))
        await model.loadAIUsage()
        #expect(model.aiUsage?.page == 1 && model.hasNextAIUsagePage && !model.hasPreviousAIUsagePage)
        #expect(queryItems(try #require(f.http.requests("GET", "\(system)/ai-usage").last))["timeZone"] == "Europe/Zagreb")
        f.http.json("GET", "\(system)/ai-usage", page(2))
        await model.nextAIUsagePage()
        #expect(model.aiUsage?.page == 2 && !model.hasNextAIUsagePage && model.hasPreviousAIUsagePage)
        await model.nextAIUsagePage()
        #expect(f.http.requests("GET", "\(system)/ai-usage").count == 2)
        f.http.json("GET", "\(system)/ai-usage", page(1))
        await model.previousAIUsagePage()
        #expect(queryItems(try #require(f.http.requests("GET", "\(system)/ai-usage").last))["page"] == "1")
    }

    // MARK: Audit and activity paging

    @Test func auditLogReadsPagesOfOneHundred() async throws {
        let (model, f) = try await make()
        f.http.on("GET", "\(system)/audit-logs") { request in
            let offset = Int(queryItems(request)["offset"] ?? "") ?? 0
            let body = offset == 200 ? auditEntries(30, from: 200) : auditEntries(100, from: offset)
            return HTTPResponse(status: 200, headers: [:], body: Data(body.utf8))
        }
        await model.loadAudit()
        #expect(model.audit.entries.count == 100 && model.audit.hasMore && model.audit.state == .loaded)
        var query = queryItems(try #require(f.http.requests("GET", "\(system)/audit-logs").last))
        #expect(query["limit"] == "100" && query["offset"] == "0")

        await model.loadMoreAudit()
        query = queryItems(try #require(f.http.requests("GET", "\(system)/audit-logs").last))
        #expect(query["limit"] == "100" && query["offset"] == "100")
        #expect(model.audit.entries.count == 200 && model.audit.hasMore)
        #expect(model.audit.entries.last?.id == "a199")

        // A short page ends the log; asking again sends nothing.
        await model.loadMoreAudit()
        #expect(model.audit.entries.count == 230 && !model.audit.hasMore)
        await model.loadMoreAudit()
        #expect(f.http.requests("GET", "\(system)/audit-logs").count == 3)

        // Reloading starts over.
        await model.loadAudit()
        #expect(model.audit.entries.count == 100)
        #expect(queryItems(try #require(f.http.requests("GET", "\(system)/audit-logs").last))["offset"] == "0")
    }

    @Test func aFailedNextPageKeepsWhatIsShown() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(system)/audit-logs", auditEntries(100))
        await model.loadAudit()
        f.http.fail("GET", "\(system)/audit-logs", .transport(.notConnectedToInternet))
        await model.loadMoreAudit()
        #expect(model.audit.entries.count == 100 && model.audit.state == .loaded && model.problem == .offline)
        #expect(model.audit.hasMore && !model.audit.isLoadingMore)
    }

    @Test func firstPageFailureIsAStateOfTheLog() async throws {
        let (model, f) = try await make()
        f.http.fail("GET", "\(system)/activity", .transport(.notConnectedToInternet))
        await model.loadActivity()
        #expect(model.activity.state == .failed(.offline) && model.activity.entries.isEmpty)
    }

    @Test func activityPagesTheSameWay() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(system)/activity", activityEntries(100))
        await model.loadActivity()
        #expect(model.activity.hasMore)
        f.http.json("GET", "\(system)/activity", activityEntries(5, from: 100))
        await model.loadMoreActivity()
        #expect(model.activity.entries.count == 105 && !model.activity.hasMore)
        #expect(queryItems(try #require(f.http.requests("GET", "\(system)/activity").last))["offset"] == "100")
    }

    // MARK: Webhooks

    @Test func webhookSecretIsShownOnceAndNowhereElse() async throws {
        let (model, f) = try await make()
        f.http.json("POST", "\(system)/webhooks", #"{"id":"wh_1","url":"https://hooks.example.com/in","secret":"whsec_abc","events":["message.inbound"]}"#, status: 201)
        f.http.json("GET", "\(system)/webhooks", #"{"webhooks":[\#(webhookJSON)]}"#)
        #expect(await model.createWebhook(url: "https://hooks.example.com/in", events: [.messageInbound], description: " "))
        #expect(model.revealedSecret == .init(webhookID: "wh_1", url: "https://hooks.example.com/in", secret: "whsec_abc"))
        let sent = try jsonBody(try #require(f.http.requests("POST", "\(system)/webhooks").last))
        #expect(sent["events"] as? [String] == ["message.inbound"] && sent["description"] == nil)
        #expect(model.webhooks.map(\.id) == ["wh_1"])
        // The list carries no secret; once dismissed it is gone.
        model.dismissSecret()
        #expect(model.revealedSecret == nil)
        await model.loadWebhooks()
        #expect(model.revealedSecret == nil)
        #expect(model.webhooks.first?.stats?.failing == 1)
    }

    @Test func rotatingShowsTheNewSecretOnce() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(system)/webhooks", #"{"webhooks":[\#(webhookJSON)]}"#)
        f.http.json("PATCH", "\(system)/webhooks/wh_1", #"{"secret":"whsec_new"}"#)
        await model.loadWebhooks()
        let hook = try #require(model.webhooks.first)
        #expect(await model.rotateSecret(of: hook))
        #expect(model.revealedSecret?.secret == "whsec_new" && model.revealedSecret?.webhookID == "wh_1")
        #expect(try jsonBody(try #require(f.http.requests("PATCH", "\(system)/webhooks/wh_1").last))["rotateSecret"] as? Bool == true)
        model.dismissSecret()
        // A plain edit reveals nothing.
        f.http.json("PATCH", "\(system)/webhooks/wh_1", #"{"ok":true}"#)
        #expect(await model.updateWebhook(hook, WebhookUpdate(enabled: false)))
        #expect(model.revealedSecret == nil)
    }

    @Test func webhookInputIsChecked() async throws {
        let (model, f) = try await make()
        #expect(await model.createWebhook(url: "http://hooks.example.com", events: [.messageInbound]) == false)
        #expect(model.problem == .invalid("The URL must be a public https address."))
        #expect(await model.createWebhook(url: "https://hooks.example.com", events: []) == false)
        #expect(await model.createWebhook(url: "https://hooks.example.com", events: WebhookEvent.allCases + [.messageFailed]) == false)
        #expect(await model.createWebhook(url: "https://hooks.example.com", events: [.messageInbound], maxAttempts: 11) == false)
        #expect(f.http.requests("POST", "\(system)/webhooks").isEmpty)
    }

    @Test func testDeliveriesRetryAndDelete() async throws {
        let (model, f) = try await make()
        f.http.json("GET", "\(system)/webhooks", #"{"webhooks":[\#(webhookJSON)]}"#)
        f.http.json("POST", "\(system)/webhooks/wh_1/test", #"{"deliveryId":"d1","status":"delivered"}"#)
        f.http.json(
            "GET", "\(system)/webhooks/wh_1/deliveries",
            #"{"deliveries":[{"id":"d1","eventType":"message.inbound","status":"failed","attempts":1,"maxAttempts":5,"responseStatus":500,"error":null,"durationMs":20,"lastAttemptAt":null,"nextRetryAt":null,"createdAt":"2026-11-22T10:00:00.000Z","payload":"{}"}]}"#)
        f.http.json("POST", "\(system)/webhooks/wh_1/deliveries/d1/retry", #"{"status":"delivered"}"#)
        f.http.json("DELETE", "\(system)/webhooks/wh_1", #"{"ok":true}"#)
        await model.loadWebhooks()
        let hook = try #require(model.webhooks.first)
        #expect(await model.test(hook)?.status == .delivered && model.lastTest?.deliveryId == "d1")
        await model.loadDeliveries(of: hook, status: .failed)
        let query = queryItems(try #require(f.http.requests("GET", "\(system)/webhooks/wh_1/deliveries").last))
        #expect(query["status"] == "failed" && query["limit"] == "100")
        #expect(model.deliveries.map(\.id) == ["d1"])
        #expect(await model.retry(model.deliveries[0], of: hook) == .delivered)
        #expect(model.deliveries.first?.status == .delivered)
        #expect(await model.deleteWebhook(hook) && model.webhooks.isEmpty)
    }

    // MARK: Backups

    @Test func backupsListCreateAndDelete() async throws {
        let (model, f) = try await make()
        let overview = #"{"settings":null,"backups":[{"id":"b1","status":"completed","trigger":"manual","filename":"b1.zip","size":1000,"error":null,"createdByUserId":"u1","createdAt":"2026-11-20T08:00:00.000Z","startedAt":null,"completedAt":null},{"id":"b2","status":"running","trigger":"scheduled","filename":null,"size":null,"error":null,"createdByUserId":null,"createdAt":"2026-11-21T08:00:00.000Z","startedAt":null,"completedAt":null}],"configuration":{"configured":true,"missing":[]}}"#
        f.http.json("GET", "\(system)/backups", overview)
        f.http.json("POST", "\(system)/backups", #"{"backupId":"b3"}"#, status: 201)
        f.http.json("DELETE", "\(system)/backups/b1", #"{"ok":true}"#)
        f.http.fail("DELETE", "\(system)/backups/b2", .client(status: 409, body: Data(#"{"error":"Backup is running"}"#.utf8)))
        await model.loadBackups()
        #expect(model.backupsState == .loaded && model.backups?.backups.map(\.id) == ["b1", "b2"])
        #expect(await model.createBackup() == "b3")
        let running = try #require(model.backups?.backups.last)
        #expect(await model.deleteBackup(running) == false && model.problem == .conflict("Backup is running"))
        let done = try #require(model.backups?.backups.first)
        #expect(await model.deleteBackup(done))
        #expect(model.backups?.backups.map(\.id) == ["b2"])
    }
}
