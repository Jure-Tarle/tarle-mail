#if DEBUG
import Foundation
import TMNetworking

/// Domains, routing rules and the system area of ``FakeAdminServer``.
extension FakeAdminServer {
    // MARK: Domains

    private func domainJSON(_ domain: Domain) -> [String: Any] {
        [
            "id": domain.id, "userId": "u-ada@example.test", "hostname": domain.hostname, "zoneId": "zone-\(domain.id)",
            "status": domain.status, "routingStatus": "enabled", "sendingSubdomainTag": NSNull(),
            "sendingProvider": domain.sendingProvider, "receivingProvider": domain.receivingProvider,
            "sendingRequested": domain.sendingEnabled, "sendingEnabled": domain.sendingEnabled, "routingEnabled": domain.status == "active",
            "dnsSkipped": domain.dnsSkipped, "createdAt": Self.iso(Date(timeIntervalSince1970: 1_700_000_000)),
        ]
    }

    private func record(_ type: String, _ name: String, _ content: String, priority: Int? = nil) -> [String: Any] {
        var record: [String: Any] = ["id": "rec-\(name)-\(type)", "type": type, "name": name, "content": content, "ttl": 1, "proxied": false]
        if let priority { record["priority"] = priority }
        return record
    }

    private func dnsJSON(_ domain: Domain) -> [String: Any] {
        let pending = domain.status == "pending"
        func check(_ id: String, _ label: String, _ status: String) -> [String: Any] {
            ["record": id, "label": label, "name": domain.hostname, "status": status, "found": [String]()]
        }
        return [
            "routing": [
                "records": [record("MX", domain.hostname, "route1.mx.cloudflare.net", priority: 10)],
                "missing": pending ? [record("MX", domain.hostname, "route1.mx.cloudflare.net", priority: 10)] : [[String: Any]](),
                "status": pending ? "pending" : "ok",
            ],
            "sending": domain.sendingEnabled
                ? [record("TXT", domain.hostname, "v=spf1 include:_spf.mx.cloudflare.net ~all"), record("TXT", "_dmarc.\(domain.hostname)", "v=DMARC1; p=none")]
                : [],
            "sendingEnabled": domain.sendingEnabled, "dkimSelector": "tarle",
            "audit": [
                "mx": check("mx", "MX", pending ? "missing" : "ok"), "spf": check("spf", "SPF", "ok"),
                "dkim": check("dkim", "DKIM", "ok"), "dmarc": check("dmarc", "DMARC", "unknown"),
            ],
        ]
    }

    private func healthJSON(_ domain: Domain) -> [String: Any] {
        let pending = domain.status == "pending"
        return [
            "hostname": domain.hostname, "manual": false, "checkedAt": Self.iso(Date()),
            "checks": [
                ["id": "mx", "label": "MX", "status": pending ? "missing" : "ok", "message": pending ? "No MX record" : "MX is correct", "found": [String](), "expected": ["route1.mx.cloudflare.net"]],
                ["id": "spf", "label": "SPF", "status": "ok", "message": "SPF is correct", "found": [String](), "expected": [String]()],
            ],
            "plan": pending ? [["key": "mx.create", "checkId": "mx", "summary": "Create the MX record"]] : [[String: Any]](),
        ]
    }

    private func bimiJSON(_ domain: Domain) -> [String: Any] {
        [
            "hasLogo": domain.hasLogo, "logoUrl": "https://\(UITesting.serverHost)/bimi/\(domain.hostname).svg", "https": true,
            "record": ["name": "default._bimi.\(domain.hostname)", "expected": "v=BIMI1; l=https://\(UITesting.serverHost)/bimi/\(domain.hostname).svg", "state": domain.hasLogo ? "ok" : "missing"],
            "dmarc": ["enforced": false], "managed": true,
        ]
    }

    func domains(_ call: Call) -> HTTPResponse {
        let route = call.route
        if route.count == 2 {
            switch call.method {
            case .get:
                return state.withLock { state in
                    var dns: [String: Any] = [:]
                    for domain in state.domains {
                        let pending = domain.status == "pending"
                        dns[domain.id] = [
                            "routing": ["configured": !pending, "missing": pending ? ["MX"] : [String]()],
                            "sending": ["configured": domain.sendingEnabled, "records": [String]()],
                            "auth": ["mx": pending ? "missing" : "ok", "spf": "ok", "dkim": "ok", "dmarc": domain.id == "d2" ? "missing" : "ok"],
                        ] as [String: Any]
                    }
                    var json: [String: Any] = ["domains": state.domains.map { domainJSON($0) }]
                    if call.value("includeDns") == "true" { json["dns"] = dns }
                    return Self.json(200, json)
                }
            case .post:
                guard let hostname = call.string("hostname") else { return Self.json(400, ["error": "hostname required"]) }
                if hostname == "conflict.test", call.bool("replaceMxRecords") != true {
                    return Self.json(409, ["error": "Other MX records exist", "code": "MX_RECORDS_CONFLICT"])
                }
                let domain = state.withLock { state -> Domain in
                    state.counter += 1
                    let domain = Domain(id: "d-\(state.counter + 10)", hostname: hostname, status: "pending", sendingProvider: "none", sendingEnabled: false)
                    state.domains.append(domain)
                    state.log.append("connect \(hostname)\(call.bool("replaceMxRecords") == true ? " replaceMx" : "")")
                    return domain
                }
                return Self.json(200, ["domain": domainJSON(domain), "dns": dnsJSON(domain)])
            default: break
            }
            return Self.json(404, ["error": "not found"])
        }
        if route.count == 3, route[2] == "check", call.method == .post {
            guard let hostname = call.string("hostname") else { return Self.json(400, ["error": "hostname required"]) }
            return Self.json(200, ["domain": ["hostname": hostname, "zone": ["id": "zone-1", "name": hostname]]])
        }
        let id = route[2]
        guard let domain = state.withLock({ $0.domains.first { $0.id == id } }) else { return Self.json(404, ["error": "Domain not found"]) }
        if route.count == 3 {
            switch call.method {
            case .get: return Self.json(200, ["domain": domainJSON(domain)])
            case .patch:
                state.withLock { state in
                    if let index = state.domains.firstIndex(where: { $0.id == id }) { state.domains[index].dnsSkipped = call.bool("dnsSkipped") ?? false }
                }
                return Self.json(200, ["domain": domainJSON(state.withLock { $0.domains.first { $0.id == id } ?? domain })])
            case .delete:
                state.withLock { state in
                    state.domains.removeAll { $0.id == id }
                    state.log.append("delete-domain \(domain.hostname)")
                }
                return Self.json(200, [:])
            default: break
            }
        }
        guard route.count >= 4 else { return Self.json(404, ["error": "not found"]) }
        switch (route[3], call.method) {
        case ("dns", .get): return Self.json(200, ["domain": domainJSON(domain), "dns": dnsJSON(domain)])
        case ("health", .get): return Self.json(200, ["health": healthJSON(domain)])
        case ("health", .post):
            let keys = call.body["keys"] as? [String] ?? []
            state.withLock { state in
                if keys.contains("mx.create"), let index = state.domains.firstIndex(where: { $0.id == id }) { state.domains[index].status = "active" }
                state.log.append("repair \(keys.joined(separator: ","))")
            }
            let after = state.withLock { $0.domains.first { $0.id == id } ?? domain }
            return Self.json(
                200, ["results": keys.map { ["key": $0, "summary": "Repaired", "ok": true] }, "health": healthJSON(after)])
        case ("fallback", .get): return Self.json(200, ["fallback": domain.fallback])
        case ("fallback", .put):
            let providers = call.body["fallback"] as? [String] ?? []
            state.withLock { state in
                if let index = state.domains.firstIndex(where: { $0.id == id }) { state.domains[index].fallback = providers }
            }
            return Self.json(200, ["fallback": providers])
        case ("tracking", .get): return Self.json(200, ["hostname": domain.tracking ?? NSNull(), "available": true])
        case ("tracking", .put):
            let host = call.body["hostname"] as? String
            state.withLock { state in
                if let index = state.domains.firstIndex(where: { $0.id == id }) { state.domains[index].tracking = host }
            }
            return Self.json(200, ["hostname": host ?? NSNull(), "available": true])
        case ("bimi", .get): return Self.json(200, bimiJSON(domain))
        case ("bimi", .put), ("bimi", .delete):
            state.withLock { state in
                if let index = state.domains.firstIndex(where: { $0.id == id }) { state.domains[index].hasLogo = call.method == .put }
                state.log.append(call.method == .put ? "bimi+ \(id)" : "bimi- \(id)")
            }
            return Self.json(200, bimiJSON(state.withLock { $0.domains.first { $0.id == id } ?? domain }))
        case ("sending", .get):
            return Self.json(200, ["cloudflare": domain.sendingProvider == "cloudflare", "resend": false, "ses": false])
        case ("sending", .put):
            guard let provider = call.string("provider") else { return Self.json(400, ["error": "provider required"]) }
            if provider == "cloudflare", domain.foreignMX, call.bool("replaceMx") != true {
                return Self.json(
                    409,
                    [
                        "error": "Other MX records exist", "code": "MX_CONFLICT",
                        "records": [["content": "aspmx.l.google.com", "priority": 1]],
                    ])
            }
            let changed = state.withLock { state -> Domain in
                guard let index = state.domains.firstIndex(where: { $0.id == id }) else { return domain }
                state.domains[index].sendingProvider = provider
                state.domains[index].sendingEnabled = provider != "none"
                if call.bool("replaceMx") == true { state.domains[index].foreignMX = false }
                state.log.append("sending \(domain.hostname) \(provider)\(call.bool("replaceMx") == true ? " replaceMx" : "")")
                return state.domains[index]
            }
            return Self.json(200, ["domain": domainJSON(changed)])
        case ("sending", .delete), ("receiving", .delete):
            return Self.json(200, [:])
        case ("receiving", .get): return Self.json(200, ["cloudflare": true, "resend": false, "ses": false])
        case ("receiving", .put):
            guard let provider = call.string("provider") else { return Self.json(400, ["error": "provider required"]) }
            let changed = state.withLock { state -> Domain in
                guard let index = state.domains.firstIndex(where: { $0.id == id }) else { return domain }
                state.domains[index].receivingProvider = provider
                return state.domains[index]
            }
            return Self.json(200, ["domain": domainJSON(changed)])
        default: return Self.json(404, ["error": "not found"])
        }
    }

    // MARK: Routing rules

    private func ruleJSON(_ rule: Rule) -> [String: Any] {
        [
            "id": rule.id, "userId": "u-ada@example.test", "domainId": rule.domainID, "name": rule.name ?? NSNull(), "enabled": rule.enabled,
            "matchField": rule.field, "matchOperator": rule.op, "matchValue": rule.value, "action": rule.action,
            "mailboxId": rule.mailboxID ?? NSNull(), "forwardTo": rule.forwardTo ?? NSNull(), "keepCopy": rule.keepCopy,
            "rejectReason": rule.rejectReason ?? NSNull(), "priority": rule.priority, "lastMatchedAt": NSNull(), "matchCount": 3,
            "createdAt": Self.iso(Date(timeIntervalSince1970: 1_700_000_000)),
        ]
    }

    func routingRules(_ call: Call) -> HTTPResponse {
        let route = call.route
        if route.count == 2 {
            switch call.method {
            case .get:
                if call.value("list") == "true" {
                    return state.withLock { state in
                        Self.json(200, ["domains": state.domains.filter { $0.status == "active" }.map { domainJSON($0) }])
                    }
                }
                let domainID = call.value("domainId") ?? ""
                return state.withLock { state in
                    let rules = state.rules.filter { $0.domainID == domainID }.sorted { $0.priority > $1.priority }.map { ruleJSON($0) }
                    let boxes = state.boxes.filter { $0.domainID == domainID }.map { box -> [String: Any] in
                        ["id": box.id, "localPart": box.localPart, "displayName": box.displayName ?? NSNull(), "disabled": false]
                    }
                    return Self.json(200, ["rules": rules, "mailboxes": boxes])
                }
            case .post:
                guard let domainID = call.string("domainId"), let value = call.string("matchValue"), let action = call.string("action") else {
                    return Self.json(400, ["error": "domainId, matchValue and action required"])
                }
                return state.withLock { state in
                    state.counter += 1
                    let rule = Rule(
                        id: "r-\(state.counter + 10)", domainID: domainID, name: call.string("name"), enabled: call.bool("enabled") ?? true,
                        field: call.string("matchField") ?? "recipient", op: call.string("matchOperator") ?? "contains", value: value,
                        action: action, mailboxID: call.string("mailboxId"), forwardTo: call.string("forwardTo"),
                        keepCopy: call.bool("keepCopy") ?? false, rejectReason: call.string("rejectReason"), priority: call.int("priority") ?? 0)
                    state.rules.append(rule)
                    state.log.append("rule+ \(value)")
                    return Self.json(200, ["id": rule.id])
                }
            default: break
            }
            return Self.json(404, ["error": "not found"])
        }
        let id = route[2]
        return state.withLock { state in
            guard let index = state.rules.firstIndex(where: { $0.id == id }) else { return Self.json(404, ["error": "Rule not found"]) }
            switch call.method {
            case .patch:
                state.rules[index].name = call.string("name")
                state.rules[index].enabled = call.bool("enabled") ?? true
                state.rules[index].field = call.string("matchField") ?? state.rules[index].field
                state.rules[index].op = call.string("matchOperator") ?? state.rules[index].op
                state.rules[index].value = call.string("matchValue") ?? state.rules[index].value
                state.rules[index].action = call.string("action") ?? state.rules[index].action
                state.rules[index].mailboxID = call.string("mailboxId")
                state.rules[index].forwardTo = call.string("forwardTo")
                state.rules[index].rejectReason = call.string("rejectReason")
                state.rules[index].priority = call.int("priority") ?? state.rules[index].priority
                state.log.append("rule~ \(id)")
                return Self.json(200, [:])
            case .delete:
                state.rules.remove(at: index)
                state.log.append("rule- \(id)")
                return Self.json(200, [:])
            default:
                return Self.json(404, ["error": "not found"])
            }
        }
    }

    // MARK: System

    func system(_ call: Call) -> HTTPResponse {
        let route = Array(call.route.dropFirst(2))
        guard let area = route.first else { return Self.json(404, ["error": "not found"]) }
        switch (area, call.method) {
        case ("general", .get): return Self.json(200, state.withLock { generalJSON($0) })
        case ("general", .put):
            guard !call.body.isEmpty else { return Self.json(400, ["error": "Nothing to change"]) }
            return state.withLock { state in
                if let mb = call.int("outboundAttachmentMaxMb") { state.general.attachmentMb = mb }
                if call.body.keys.contains("driveStorageLimitGb") { state.general.drive = call.body["driveStorageLimitGb"] as? Double }
                if call.body.keys.contains("defaultMailboxStorageLimitGb") { state.general.mailbox = call.body["defaultMailboxStorageLimitGb"] as? Double }
                if call.body.keys.contains("defaultMailboxDailySendLimit") { state.general.send = call.body["defaultMailboxDailySendLimit"] as? Int }
                state.log.append("general")
                return Self.json(200, generalJSON(state))
            }
        case ("providers", .get):
            return state.withLock { state in
                Self.json(200, ["providers": ["cloudflare", "resend", "ses"].map { providerJSON($0, state) }])
            }
        case ("providers", .put):
            let provider = route.count > 1 ? route[1] : ""
            let limit = call.body["limit"] as? [String: Any] ?? [:]
            return state.withLock { state in
                state.limits[provider] = (limit["daily"] as? Int, limit["monthly"] as? Int)
                state.log.append("provider-limit \(provider)")
                return Self.json(200, ["status": providerJSON(provider, state)])
            }
        case ("usage", .get): return Self.json(200, usageJSON())
        case ("usage", .put): return Self.json(200, ["billingDay": call.int("billingDay") ?? 1])
        case ("ai-usage", .get): return Self.json(200, aiUsageJSON(page: Int(call.value("page") ?? "1") ?? 1))
        case ("audit-logs", .get), ("activity", .get):
            let limit = Int(call.value("limit") ?? "100") ?? 100
            let offset = Int(call.value("offset") ?? "0") ?? 0
            let total = 140
            let rows = (offset..<min(total, offset + limit)).map { index -> [String: Any] in
                var row: [String: Any] = [
                    "id": "\(area)-\(index)", "action": index % 3 == 0 ? "auth.logout" : "auth.login",
                    "createdAt": Self.iso(Date().addingTimeInterval(-Double(index) * 600)), "actorEmail": "ada@example.test",
                ]
                if area == "audit-logs" { row["targetEmail"] = "grace@example.test" }
                return row
            }
            return Self.json(200, [area == "audit-logs" ? "auditLogs" : "activities": rows])
        case ("webhooks", _): return webhooks(call, Array(route.dropFirst()))
        case ("backups", _): return backups(call, Array(route.dropFirst()))
        default: return Self.json(404, ["error": "not found"])
        }
    }

    private func generalJSON(_ state: State) -> [String: Any] {
        [
            "outboundAttachmentMaxMb": state.general.attachmentMb, "driveStorageLimitGb": state.general.drive ?? NSNull(),
            "defaultMailboxStorageLimitGb": state.general.mailbox ?? NSNull(), "defaultMailboxDailySendLimit": state.general.send ?? NSNull(),
        ]
    }

    private func providerJSON(_ provider: String, _ state: State) -> [String: Any] {
        let limit = state.limits[provider]
        return [
            "provider": provider, "configured": provider == "cloudflare", "summary": provider == "cloudflare" ? NSNull() : "us-east-1",
            "limit": ["daily": limit?.daily.map { $0 as Any } ?? NSNull(), "monthly": limit?.monthly.map { $0 as Any } ?? NSNull()] as [String: Any],
            "usage": ["today": 12, "month": 340],
        ]
    }

    private func usageJSON() -> [String: Any] {
        let now = Date()
        let daily = (0..<30).map { offset -> [String: Any] in
            let day = now.addingTimeInterval(-Double(29 - offset) * 86400)
            return [
                "date": day.formatted(.iso8601.year().month().day()), "received": 20 + offset % 7 * 5, "spam": offset % 4,
                "sent": 8 + offset % 5 * 3, "failed": offset % 9 == 0 ? 1 : 0,
            ]
        }
        let meterFigures: [String: Any] = [
            "id": "d1Read", "group": "d1", "kind": "flow", "unit": "count", "available": true, "used": 120_000.0, "projected": 400_000.0,
            "included": 25_000_000.0, "level": "ok", "cost": 0.0,
        ]
        let missing: [String: Any] = [
            "id": "r2Storage", "group": "r2", "kind": "storage", "unit": "bytes", "available": false, "reason": "Not configured",
        ]
        return [
            "timeZone": "UTC",
            "billing": ["day": 1, "start": Self.iso(now.addingTimeInterval(-10 * 86400)), "end": Self.iso(now.addingTimeInterval(20 * 86400)), "days": 30, "elapsedDays": 10],
            "daily": daily, "totals": ["received": 900, "spam": 40, "sent": 400, "failed": 3],
            "meters": [meterFigures, missing],
            "forecast": ["base": 5.0, "overage": 0.0, "total": 5.0, "lines": [["id": "workers", "cost": 5.0]], "curve": [["day": 1, "cost": 0.5], ["day": 10, "cost": 5.0]]],
            "services": [[String: Any]](),
            "users": [
                [
                    "id": "u-ada@example.test", "name": "Ada", "email": "ada@example.test", "role": "admin", "mailboxes": 2, "sharedMailboxes": 1,
                    "received": 500, "sent": 200, "spam": 10, "failed": 1, "storageBytes": 150_000_000.0, "sendShare": 0.5, "cost": 0.0,
                ]
            ],
            "flow": [
                [
                    "id": "ev1", "createdAt": Self.iso(now), "direction": "inbound", "status": "delivered", "from": "news@example.net",
                    "to": "ada@example.test",
                ]
            ],
        ]
    }

    private func aiUsageJSON(page: Int) -> [String: Any] {
        let rows = (0..<20).map { index -> [String: Any] in
            [
                "id": "ai-\(page)-\(index)", "createdAt": Self.iso(Date().addingTimeInterval(-Double(index + page * 20) * 900)),
                "provider": "anthropic", "model": "claude", "source": "assistant", "inputTokens": 1200, "outputTokens": 300, "costUsdMicros": 4500,
            ]
        }
        let days = (0..<30).map { offset -> [String: Any] in
            let day = Date().addingTimeInterval(-Double(29 - offset) * 86400)
            var row: [String: Any] = ["date": day.formatted(.iso8601.year().month().day())]
            row["requests"] = 5 + offset % 6
            row["inputTokens"] = 6000 + offset * 100
            row["outputTokens"] = 1500 + offset * 20
            return row
        }
        return [
            "totals": ["requests": 200, "inputTokens": 240_000, "outputTokens": 60_000, "totalTokens": 300_000, "costUsdMicros": 900_000, "pricedRequests": 200],
            "daily": days, "timeZone": "UTC", "rows": rows, "page": page, "pageSize": 20, "totalPages": 3,
        ]
    }

    // MARK: Webhooks

    private func hookJSON(_ hook: Hook, stats: Bool) -> [String: Any] {
        var json: [String: Any] = [
            "id": hook.id, "url": hook.url, "description": hook.description ?? NSNull(), "events": hook.events, "enabled": hook.enabled,
            "maxAttempts": hook.maxAttempts, "createdAt": Self.iso(Date(timeIntervalSince1970: 1_700_000_000)),
        ]
        if stats { json["stats"] = ["total": 4, "delivered": 3, "failing": 1, "pending": 0, "lastAttemptAt": Date().timeIntervalSince1970 * 1000] }
        return json
    }

    private func webhooks(_ call: Call, _ route: [String]) -> HTTPResponse {
        state.withLock { state in
            if route.isEmpty {
                switch call.method {
                case .get: return Self.json(200, ["webhooks": state.hooks.map { hookJSON($0, stats: true) }])
                case .post:
                    guard let url = call.string("url"), let events = call.body["events"] as? [String] else {
                        return Self.json(400, ["error": "url and events required"])
                    }
                    state.counter += 1
                    let hook = Hook(
                        id: "wh-\(state.counter + 10)", url: url, description: call.string("description"), events: events,
                        maxAttempts: call.int("maxAttempts") ?? 5, secret: "whsec_new_\(state.counter)")
                    state.hooks.append(hook)
                    state.log.append("webhook+ \(url)")
                    return Self.json(200, ["id": hook.id, "url": hook.url, "secret": hook.secret, "events": hook.events])
                default: return Self.json(404, ["error": "not found"])
                }
            }
            guard let index = state.hooks.firstIndex(where: { $0.id == route[0] }) else { return Self.json(404, ["error": "Webhook not found"]) }
            let hook = state.hooks[index]
            switch (route.count, route.count > 1 ? route[1] : "", call.method) {
            case (1, _, .get): return Self.json(200, ["webhook": hookJSON(hook, stats: false)])
            case (1, _, .patch):
                if call.bool("rotateSecret") == true {
                    state.counter += 1
                    state.hooks[index].secret = "whsec_rotated_\(state.counter)"
                    state.log.append("webhook-rotate \(hook.id)")
                    return Self.json(200, ["secret": state.hooks[index].secret])
                }
                if let url = call.string("url") { state.hooks[index].url = url }
                if call.body.keys.contains("description") { state.hooks[index].description = call.string("description") }
                if let events = call.body["events"] as? [String] { state.hooks[index].events = events }
                if let enabled = call.bool("enabled") { state.hooks[index].enabled = enabled }
                if let attempts = call.int("maxAttempts") { state.hooks[index].maxAttempts = attempts }
                state.log.append("webhook~ \(hook.id)")
                return Self.json(200, [:])
            case (1, _, .delete):
                state.hooks.remove(at: index)
                state.log.append("webhook- \(hook.id)")
                return Self.json(200, [:])
            case (2, "test", .post):
                state.counter += 1
                state.deliveries.append(Delivery(id: "dl-\(state.counter + 10)", hookID: hook.id, status: "delivered"))
                return Self.json(200, ["deliveryId": "dl-\(state.counter + 10)", "status": "delivered"])
            case (2, "deliveries", .get):
                let rows = state.deliveries.filter { $0.hookID == hook.id }.map { delivery -> [String: Any] in
                    [
                        "id": delivery.id, "eventType": "message.inbound", "status": delivery.status, "attempts": 3, "maxAttempts": hook.maxAttempts,
                        "responseStatus": delivery.status == "failed" ? 500 : 200, "error": delivery.status == "failed" ? "HTTP 500" : NSNull(),
                        "durationMs": 120, "createdAt": Self.iso(Date()), "payload": "{\"event\":\"message.inbound\"}",
                    ]
                }
                return Self.json(200, ["deliveries": rows])
            case (4, "deliveries", .post):
                if let delivery = state.deliveries.firstIndex(where: { $0.id == route[2] }) { state.deliveries[delivery].status = "delivered" }
                state.log.append("webhook-retry \(route[2])")
                return Self.json(200, ["status": "delivered"])
            default: return Self.json(404, ["error": "not found"])
            }
        }
    }

    // MARK: Backups

    private func backups(_ call: Call, _ route: [String]) -> HTTPResponse {
        state.withLock { state in
            if route.isEmpty {
                switch call.method {
                case .get:
                    let rows = state.backups.map { backup -> [String: Any] in
                        [
                            "id": backup.id, "status": backup.status, "trigger": backup.trigger, "filename": "\(backup.id).tar", "size": 4_200_000,
                            "createdAt": Self.iso(backup.createdAt),
                        ]
                    }
                    return Self.json(200, ["backups": rows, "configuration": ["configured": true, "missing": [String]()]])
                case .post:
                    state.counter += 1
                    let backup = Backup(id: "bk-\(state.counter + 10)", status: "completed", trigger: "manual", createdAt: Date())
                    state.backups.insert(backup, at: 0)
                    state.log.append("backup+")
                    return Self.json(200, ["backupId": backup.id])
                default: return Self.json(404, ["error": "not found"])
                }
            }
            guard call.method == .delete, let index = state.backups.firstIndex(where: { $0.id == route[0] }) else {
                return Self.json(404, ["error": "Backup not found"])
            }
            state.backups.remove(at: index)
            state.log.append("backup-")
            return Self.json(200, [:])
        }
    }
}
#endif
