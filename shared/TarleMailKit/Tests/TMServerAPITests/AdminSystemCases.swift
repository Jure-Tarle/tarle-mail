import Foundation
import Testing
@testable import TMServerAPI

// Samples come from docs/native-api-b9.md and src/lib/admin-system/*.ts of the web repo (branch native-api).

private let system = "/api/v1/admin/system"

private let webhookJSON = #"""
{"id":"wh_1","url":"https://hooks.example.com/in","description":null,"events":["message.inbound","message.failed"],
 "enabled":true,"maxAttempts":5,"createdAt":"2026-10-05T08:00:00.000Z"}
"""#

private let deliveryJSON = #"""
{"id":"del_1","eventType":"message.inbound","status":"retrying","attempts":2,"maxAttempts":5,"responseStatus":500,"error":"HTTP 500",
 "durationMs":120,"lastAttemptAt":"2026-11-22T09:00:00.000Z","nextRetryAt":"2026-11-22T09:05:00.000Z",
 "createdAt":"2026-11-22T08:59:00.000Z","payload":"{\"type\":\"message.inbound\"}"}
"""#

private let usageJSON = #"""
{"timeZone":"Europe/Berlin",
 "billing":{"day":15,"start":"2026-11-15T00:00:00.000Z","end":"2026-12-15T00:00:00.000Z","days":30,"elapsedDays":7.5},
 "daily":[{"date":"2026-11-21","received":10,"spam":2,"sent":4,"failed":1}],
 "totals":{"received":300,"spam":20,"sent":100,"failed":3},
 "meters":[{"id":"d1Read","group":"d1","kind":"flow","unit":"count","available":true,"used":1200,"projected":5000,"included":25000000,"level":"ok","cost":0},
           {"id":"provider:resend","group":"sending","kind":"flow","unit":"count","available":true,"used":50,"projected":200,"included":null,"level":null,"cost":0,
            "provider":{"label":"Resend","today":3,"perDay":100}},
           {"id":"r2Storage","group":"r2","kind":"storage","unit":"bytes","available":false,"reason":"No R2 analytics"}],
 "forecast":{"base":5,"overage":1.5,"total":6.5,"lines":[{"id":"workers","cost":1.5}],"curve":[{"day":0,"cost":0},{"day":7.5,"cost":0.4}]},
 "services":[{"id":"d1","available":true,"cost":1.5,"soFar":0.4,"curve":[{"day":7.5,"cost":0.4}],"status":{"kind":"expected","day":22},
              "items":[{"id":"d1Read","ratio":0.2,"cost":1.5}]},
             {"id":"r2","available":false,"cost":0,"soFar":0,"curve":[],"status":{"kind":"within"},"items":[]},
             {"id":"worker","available":true,"cost":0,"soFar":0,"curve":[],"status":{"kind":"exceeded","day":3},"items":[]}],
 "users":[{"id":"usr_1","name":"Bob","email":"bob@example.com","role":"user","mailboxes":2,"sharedMailboxes":1,"received":100,"sent":40,
           "spam":5,"failed":0,"storageBytes":2048,"sendShare":0.4,"cost":0.1}],
 "flow":[{"id":"msg_1","createdAt":"2026-11-22T08:00:00.000Z","direction":"inbound","status":"delivered","from":"a@x.y","to":"bob@example.com","detail":null}]}
"""#

private func expectCloudflareSending(_ provider: ProviderStatus) {
    #expect(provider.provider == .cloudflare && provider.configured && provider.summary == nil)
    #expect(provider.limit == ProviderLimit(daily: 1000, monthly: nil) && provider.usage.today == 3 && provider.usage.month == 40)
}

let adminSystemCases: [APICase] = [
    APICase(
        name: "adminSystem.general", method: "GET", path: "\(system)/general",
        response: #"{"outboundAttachmentMaxMb":25,"driveStorageLimitGb":10.5,"defaultMailboxStorageLimitGb":null,"defaultMailboxDailySendLimit":200}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let general = try await client.adminSystem.general()
            #expect(general.outboundAttachmentMaxMb == 25 && general.driveStorageLimitGb == 10.5)
            #expect(general.defaultMailboxStorageLimitGb == nil && general.defaultMailboxDailySendLimit == 200)
        }),
    APICase(
        name: "adminSystem.updateGeneral", method: "PUT", path: "\(system)/general",
        body: #"{"outboundAttachmentMaxMb":20,"driveStorageLimitGb":null,"defaultMailboxStorageLimitGb":5,"defaultMailboxDailySendLimit":null}"#,
        response: #"{"outboundAttachmentMaxMb":20,"driveStorageLimitGb":null,"defaultMailboxStorageLimitGb":5,"defaultMailboxDailySendLimit":null}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let general = try await client.adminSystem.updateGeneral(
                GeneralSettingsUpdate(
                    outboundAttachmentMaxMb: 20, driveStorageLimitGb: .clear, defaultMailboxStorageLimitGb: .set(5),
                    defaultMailboxDailySendLimit: .clear))
            #expect(general.outboundAttachmentMaxMb == 20 && general.driveStorageLimitGb == nil)
            #expect(general.defaultMailboxStorageLimitGb == 5 && general.defaultMailboxDailySendLimit == nil)
        }),
    APICase(
        name: "adminSystem.updateGeneral.subset", method: "PUT", path: "\(system)/general", body: #"{"defaultMailboxDailySendLimit":50}"#,
        response: #"{"outboundAttachmentMaxMb":25,"driveStorageLimitGb":null,"defaultMailboxStorageLimitGb":null,"defaultMailboxDailySendLimit":50}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            _ = try await client.adminSystem.updateGeneral(GeneralSettingsUpdate(defaultMailboxDailySendLimit: .set(50)))
        }),
    APICase(
        name: "adminSystem.providers", method: "GET", path: "\(system)/providers",
        response: #"""
        {"providers":[{"provider":"cloudflare","configured":true,"summary":null,"limit":{"daily":1000,"monthly":null},"usage":{"today":3,"month":40}},
                      {"provider":"ses","configured":true,"summary":"eu-west-1 (…AB12)","limit":{"daily":null,"monthly":null},"usage":{"today":0,"month":0}}]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let providers = try await client.adminSystem.providers()
            #expect(providers.map(\.provider) == [.cloudflare, .ses] && providers.map(\.id) == [.cloudflare, .ses])
            expectCloudflareSending(providers[0])
            #expect(providers[1].summary == "eu-west-1 (…AB12)")
        }),
    APICase(
        name: "adminSystem.setProviderLimit", method: "PUT", path: "\(system)/providers/cloudflare",
        body: #"{"limit":{"daily":1000,"monthly":null}}"#,
        response: #"{"status":{"provider":"cloudflare","configured":true,"summary":null,"limit":{"daily":1000,"monthly":null},"usage":{"today":3,"month":40}}}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            expectCloudflareSending(try #require(try await client.adminSystem.setProviderLimit(
                provider: .cloudflare, ProviderLimit(daily: 1000, monthly: nil))))
        }),
    APICase(
        name: "adminSystem.usage", method: "GET", path: "\(system)/usage", response: usageJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in expectUsage(try await client.adminSystem.usage()) }),
    APICase(
        name: "adminSystem.usage.timeZone", method: "GET", path: "\(system)/usage", query: ["timeZone": "Europe/Zagreb"],
        response: usageJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in _ = try await client.adminSystem.usage(timeZone: "Europe/Zagreb") }),
    APICase(
        name: "adminSystem.setBillingDay", method: "PUT", path: "\(system)/usage", body: #"{"billingDay":15}"#,
        response: #"{"billingDay":15}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.adminSystem.setBillingDay(15) == 15)
        }),
    APICase(
        name: "adminSystem.aiUsage", method: "GET", path: "\(system)/ai-usage", query: ["page": "2"],
        response: #"""
        {"totals":{"requests":25,"inputTokens":1000,"outputTokens":500,"costUsdMicros":12000,"pricedRequests":20,"totalTokens":1500},
         "daily":[{"date":"2026-11-21","requests":3,"inputTokens":100,"outputTokens":50}],"timeZone":"UTC",
         "rows":[{"id":"ai_1","createdAt":"2026-11-21T10:00:00.000Z","provider":"anthropic","model":"m","source":"agent",
                  "inputTokens":10,"outputTokens":null,"costUsdMicros":null}],
         "page":2,"pageSize":20,"totalPages":2}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let page = try await client.adminSystem.aiUsage(page: 2)
            #expect(page.totals.requests == 25 && page.totals.totalTokens == 1500 && page.totals.pricedRequests == 20)
            #expect(page.daily.first?.date == "2026-11-21" && page.timeZone == "UTC")
            #expect(page.page == 2 && page.pageSize == 20 && page.totalPages == 2)
            let row = try #require(page.rows.first)
            #expect(row.id == "ai_1" && row.inputTokens == 10 && row.outputTokens == nil && row.costUsdMicros == nil)
            #expect(row.createdAt == date("2026-11-21T10:00:00.000Z") && row.model == "m")
        }),
    APICase(
        name: "adminSystem.auditLogs", method: "GET", path: "\(system)/audit-logs", query: ["limit": "50", "offset": "100"],
        response: #"""
        {"auditLogs":[{"id":"al_1","action":"auth.login","metadata":"{\"ip\":\"1.2.3.4\"}","createdAt":"2026-11-22T07:00:00.000Z",
          "actorEmail":"anna@example.com","targetEmail":null,"mailboxLocalPart":null,"mailboxHostname":null}]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let entries = try await client.adminSystem.auditLogs(limit: 50, offset: 100)
            let entry = try #require(entries.first)
            #expect(entry.id == "al_1" && entry.action == "auth.login" && entry.metadata == #"{"ip":"1.2.3.4"}"#)
            #expect(entry.createdAt == date("2026-11-22T07:00:00.000Z") && entry.actorEmail == "anna@example.com")
            #expect(entry.targetEmail == nil && entry.mailboxLocalPart == nil && entry.mailboxHostname == nil)
        }),
    APICase(
        name: "adminSystem.auditLogs.defaults", method: "GET", path: "\(system)/audit-logs", response: #"{"auditLogs":[]}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.adminSystem.auditLogs().isEmpty) }),
    APICase(
        name: "adminSystem.activity", method: "GET", path: "\(system)/activity", query: ["limit": "10"],
        response: #"{"activities":[{"id":"al_2","action":"auth.logout","metadata":null,"createdAt":"2026-11-22T07:30:00.000Z","actorEmail":null}]}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let entry = try #require(try await client.adminSystem.activity(limit: 10).first)
            #expect(entry.action == "auth.logout" && entry.metadata == nil && entry.actorEmail == nil)
        }),
    APICase(
        name: "adminSystem.webhooks", method: "GET", path: "\(system)/webhooks",
        response: #"""
        {"webhooks":[{"id":"wh_1","url":"https://hooks.example.com/in","description":"Main","events":["message.inbound"],"enabled":true,
          "maxAttempts":5,"createdAt":"2026-10-05T08:00:00.000Z",
          "stats":{"total":10,"delivered":7,"failing":2,"pending":1,"lastAttemptAt":1795248000000}}]}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let hook = try #require(try await client.adminSystem.webhooks().first)
            #expect(hook.id == "wh_1" && hook.description == "Main" && hook.events == [.messageInbound] && hook.enabled)
            #expect(hook.maxAttempts == 5 && hook.createdAt == date("2026-10-05T08:00:00.000Z"))
            let stats = try #require(hook.stats)
            #expect(stats.total == 10 && stats.delivered == 7 && stats.failing == 2 && stats.pending == 1)
            #expect(stats.lastAttemptAt == Date(timeIntervalSince1970: 1_795_248_000))
        }),
    APICase(
        name: "adminSystem.createWebhook", method: "POST", path: "\(system)/webhooks",
        body: #"{"url":"https://hooks.example.com/in","events":["message.inbound","message.outbound"],"description":"Main","maxAttempts":3}"#,
        response: #"{"id":"wh_1","url":"https://hooks.example.com/in","secret":"whsec_abc","events":["message.inbound","message.outbound"]}"#,
        idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let created = try await client.adminSystem.createWebhook(
                WebhookCreate(
                    url: "https://hooks.example.com/in", events: [.messageInbound, .messageOutbound], description: "Main",
                    maxAttempts: 3))
            #expect(created.id == "wh_1" && created.secret == "whsec_abc" && created.events == [.messageInbound, .messageOutbound])
        }),
    APICase(
        name: "adminSystem.webhook", method: "GET", path: "\(system)/webhooks/wh_1", response: #"{"webhook":\#(webhookJSON)}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let hook = try await client.adminSystem.webhook(id: "wh_1")
            #expect(hook.events == [.messageInbound, .messageFailed] && hook.description == nil && hook.stats == nil)
        }),
    APICase(
        name: "adminSystem.updateWebhook", method: "PATCH", path: "\(system)/webhooks/wh_1",
        body: #"{"url":"https://hooks.example.com/v2","description":null,"events":["message.failed"],"enabled":false,"maxAttempts":2}"#,
        response: #"{"ok":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let secret = try await client.adminSystem.updateWebhook(
                id: "wh_1",
                WebhookUpdate(
                    url: "https://hooks.example.com/v2", description: .clear, events: [.messageFailed], enabled: false,
                    maxAttempts: 2))
            #expect(secret == nil)
        }),
    APICase(
        name: "adminSystem.updateWebhook.rotateSecret", method: "PATCH", path: "\(system)/webhooks/wh_1",
        body: #"{"rotateSecret":true}"#, response: #"{"ok":true,"secret":"whsec_new"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.adminSystem.updateWebhook(id: "wh_1", WebhookUpdate(rotateSecret: true)) == "whsec_new")
        }),
    APICase(
        name: "adminSystem.deleteWebhook", method: "DELETE", path: "\(system)/webhooks/wh_1", idempotent: false,
        run: { try await $0.adminSystem.deleteWebhook(id: "wh_1") }),
    APICase(
        name: "adminSystem.testWebhook", method: "POST", path: "\(system)/webhooks/wh_1/test",
        response: #"{"deliveryId":"del_9","status":"delivered"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let result = try await client.adminSystem.testWebhook(id: "wh_1")
            #expect(result.deliveryId == "del_9" && result.status == .delivered)
        }),
    APICase(
        name: "adminSystem.webhookDeliveries", method: "GET", path: "\(system)/webhooks/wh_1/deliveries",
        query: ["limit": "10", "status": "retrying"], response: #"{"deliveries":[\#(deliveryJSON)]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let deliveries = try await client.adminSystem.webhookDeliveries(id: "wh_1", limit: 10, status: .retrying)
            let delivery = try #require(deliveries.first)
            #expect(delivery.id == "del_1" && delivery.eventType == "message.inbound" && delivery.status == .retrying)
            #expect(delivery.attempts == 2 && delivery.maxAttempts == 5 && delivery.responseStatus == 500 && delivery.error == "HTTP 500")
            #expect(delivery.durationMs == 120 && delivery.lastAttemptAt == date("2026-11-22T09:00:00.000Z"))
            #expect(delivery.nextRetryAt == date("2026-11-22T09:05:00.000Z") && delivery.payload == #"{"type":"message.inbound"}"#)
        }),
    APICase(
        name: "adminSystem.webhookDeliveries.defaults", method: "GET", path: "\(system)/webhooks/wh_1/deliveries",
        response: #"{"deliveries":[]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.adminSystem.webhookDeliveries(id: "wh_1").isEmpty)
        }),
    APICase(
        name: "adminSystem.retryWebhookDelivery", method: "POST", path: "\(system)/webhooks/wh_1/deliveries/del_1/retry",
        response: #"{"status":"exhausted"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.adminSystem.retryWebhookDelivery(webhookID: "wh_1", deliveryID: "del_1") == .exhausted)
        }),
    APICase(
        name: "adminSystem.backups", method: "GET", path: "\(system)/backups",
        response: #"""
        {"settings":{"id":"default","enabled":true,"scheduleType":"daily","scheduleValue":null,"retentionEnabled":true,"retentionDays":30,
          "excludedTableGroups":["logs"],"updatedAt":"2026-10-01T08:00:00.000Z"},
         "backups":[{"id":"bak_1","status":"completed","trigger":"scheduled","r2Key":"backups/a.json","filename":"a.json","size":2048,
          "error":null,"createdByUserId":null,"createdAt":"2026-11-22T02:00:00.000Z","startedAt":"2026-11-22T02:00:01.000Z",
          "completedAt":"2026-11-22T02:00:09.000Z"}],
         "configuration":{"configured":true,"missing":[]}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let overview = try await client.adminSystem.backups()
            let settings = try #require(overview.settings)
            #expect(settings.enabled && settings.scheduleType == "daily" && settings.scheduleValue == nil)
            #expect(settings.retentionEnabled && settings.retentionDays == 30 && settings.excludedTableGroups == ["logs"])
            let backup = try #require(overview.backups.first)
            #expect(backup.id == "bak_1" && backup.status == .completed && backup.trigger == .scheduled)
            #expect(backup.filename == "a.json" && backup.size == 2048 && backup.error == nil && backup.createdByUserId == nil)
            #expect(backup.completedAt == date("2026-11-22T02:00:09.000Z") && backup.startedAt == date("2026-11-22T02:00:01.000Z"))
            #expect(overview.configuration.configured && overview.configuration.missing.isEmpty)
        }),
    APICase(
        name: "adminSystem.backups.withoutSettings", method: "GET", path: "\(system)/backups",
        response: #"{"backups":[],"configuration":{"configured":false,"missing":["BACKUP_BUCKET"]}}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let overview = try await client.adminSystem.backups()
            #expect(overview.settings == nil && overview.backups.isEmpty && overview.configuration.missing == ["BACKUP_BUCKET"])
        }),
    APICase(
        name: "adminSystem.createBackup", method: "POST", path: "\(system)/backups", response: #"{"backupId":"bak_2"}"#,
        idempotent: false,
        run: { (client: ServerAPIClient) async throws in #expect(try await client.adminSystem.createBackup() == "bak_2") }),
    APICase(
        name: "adminSystem.deleteBackup", method: "DELETE", path: "\(system)/backups/bak_1", idempotent: false,
        run: { try await $0.adminSystem.deleteBackup(id: "bak_1") }),
    APICase(
        name: "adminSystem.branding", method: "GET", path: "\(system)/branding",
        response: #"{"appName":"Tarle Mail","hasCustomIcon":false,"canCustomizeBranding":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let branding = try await client.adminSystem.branding()
            #expect(branding.appName == "Tarle Mail" && !branding.hasCustomIcon && branding.canCustomizeBranding)
        }),
]

private func expectUsage(_ usage: UsageOverview) {
    #expect(usage.timeZone == "Europe/Berlin" && usage.billing.day == 15 && usage.billing.days == 30 && usage.billing.elapsedDays == 7.5)
    #expect(usage.billing.start == date("2026-11-15T00:00:00.000Z") && usage.billing.end == date("2026-12-15T00:00:00.000Z"))
    #expect(usage.daily == [.init(date: "2026-11-21", received: 10, spam: 2, sent: 4, failed: 1)])
    #expect(usage.totals == .init(received: 300, spam: 20, sent: 100, failed: 3))
    #expect(usage.meters.count == 3)
    let read = usage.meters[0]
    #expect(read.id == "d1Read" && read.group == "d1" && read.kind == "flow" && read.unit == "count" && read.available)
    #expect(read.figures?.used == 1200 && read.figures?.projected == 5000 && read.figures?.included == 25_000_000)
    #expect(read.figures?.level == .ok && read.figures?.cost == 0 && read.figures?.provider == nil && read.reason == nil)
    let provider = usage.meters[1].figures
    #expect(provider?.included == nil && provider?.level == nil && provider?.provider == .init(label: "Resend", today: 3, perDay: 100))
    #expect(!usage.meters[2].available && usage.meters[2].figures == nil && usage.meters[2].reason == "No R2 analytics")
    #expect(usage.forecast.base == 5 && usage.forecast.overage == 1.5 && usage.forecast.total == 6.5)
    #expect(usage.forecast.lines == [.init(id: "workers", cost: 1.5)] && usage.forecast.curve.map(\.day) == [0, 7.5])
    #expect(usage.services.map(\.status) == [.expected(day: 22), .within, .exceeded(day: 3)])
    #expect(usage.services[0].items == [.init(id: "d1Read", ratio: 0.2, cost: 1.5)] && !usage.services[1].available)
    let user = usage.users[0]
    #expect(user.id == "usr_1" && user.role == "user" && user.mailboxes == 2 && user.sharedMailboxes == 1 && user.sent == 40)
    #expect(user.storageBytes == 2048 && user.sendShare == 0.4 && user.cost == 0.1)
    #expect(usage.flow[0].direction == "inbound" && usage.flow[0].status == "delivered" && usage.flow[0].detail == nil)
    #expect(usage.flow[0].createdAt == date("2026-11-22T08:00:00.000Z") && usage.flow[0].to == "bob@example.com")
}
