import Foundation
import Testing
@testable import TMServerAPI

// Samples come from docs/native-api-b8.md and src/lib/domains/admin-*.ts of the web repo (branch native-api).

private let domains = "/api/v1/admin/domains"
private let rules = "/api/v1/admin/routing-rules"

private let domainJSON = #"""
{"id":"dom_1","userId":"usr_1","hostname":"example.com","zoneId":"zone_1","status":"active","routingStatus":"ready",
 "sendingSubdomainTag":null,"sendingProvider":"cloudflare","sendingFallback":"[\"resend\"]","receivingProvider":"cloudflare",
 "sendingRequested":true,"sendingEnabled":true,"routingEnabled":true,"dnsSkipped":false,"createdAt":"2026-10-01T08:00:00.000Z"}
"""#

private func expectDomain(_ domain: ManagedDomain) {
    #expect(domain.id == "dom_1" && domain.userId == "usr_1" && domain.hostname == "example.com" && domain.zoneId == "zone_1")
    #expect(domain.status == .active && domain.routingStatus == "ready" && domain.sendingSubdomainTag == nil)
    #expect(domain.sendingProvider == .cloudflare && domain.receivingProvider == .cloudflare)
    #expect(domain.sendingRequested && domain.sendingEnabled && domain.routingEnabled && !domain.dnsSkipped)
    #expect(domain.createdAt == date("2026-10-01T08:00:00.000Z"))
}

private let dnsJSON = #"""
{"routing":{"records":[{"id":"r1","type":"MX","name":"example.com","content":"route1.mx.cloudflare.net","priority":10,"ttl":1}],
  "missing":[{"type":"TXT","name":"example.com","content":"v=spf1 include:_spf.mx.cloudflare.net ~all"}],"status":"ready"},
 "sending":[],"sendingEnabled":false,"dkimSelector":"cf2024","sendingSubdomain":{"name":"cf-bounce.example.com","tag":"tag1"}}
"""#

private func expectDNS(_ dns: DomainDNS) {
    #expect(dns.routing.records.first?.type == "MX" && dns.routing.records.first?.priority == 10)
    #expect(dns.routing.missing.first?.content?.hasPrefix("v=spf1") == true && dns.routing.missing.first?.id == nil)
    #expect(dns.routing.status == "ready" && dns.sending.isEmpty && !dns.sendingEnabled)
    #expect(dns.dkimSelector == "cf2024" && dns.sendingSubdomain == .init(name: "cf-bounce.example.com", tag: "tag1"))
}

private let healthJSON = #"""
{"hostname":"example.com","manual":false,"checkedAt":"2026-11-22T10:00:00.000Z",
 "checks":[{"id":"spf","label":"SPF","status":"missing","message":"No SPF record","found":[],"expected":["v=spf1 ..."],"actions":[{"kind":"create-dns"}]},
           {"id":"mx","label":"MX","status":"ok","message":"MX is set","found":["route1"],"expected":["route1"],"actions":[]}],
 "plan":[{"key":"create-dns:TXT:example.com","checkId":"spf","summary":"Add the SPF record"}]}
"""#

private func expectHealth(_ health: DomainHealth) {
    #expect(health.hostname == "example.com" && !health.manual && health.checkedAt == date("2026-11-22T10:00:00.000Z"))
    #expect(health.checks.map(\.id) == ["spf", "mx"] && health.checks.map(\.status) == [.missing, .ok])
    #expect(health.checks[0].message == "No SPF record" && health.checks[1].found == ["route1"])
    #expect(health.plan == [.init(key: "create-dns:TXT:example.com", checkId: "spf", summary: "Add the SPF record")])
}

private let bimiJSON = #"""
{"hasLogo":true,"logoUrl":"https://mail.example.com/bimi/example.com.svg","https":true,
 "record":{"name":"default._bimi.example.com","expected":"v=BIMI1; l=https://mail.example.com/bimi/example.com.svg;","current":null,"state":"missing"},
 "dmarc":{"record":"v=DMARC1; p=reject","enforced":true},"managed":true}
"""#

private func expectBIMI(_ bimi: DomainBIMI) {
    #expect(bimi.hasLogo && bimi.https && bimi.managed && bimi.logoUrl == URL(string: "https://mail.example.com/bimi/example.com.svg"))
    #expect(bimi.record.state == .missing && bimi.record.current == nil && bimi.record.name == "default._bimi.example.com")
    #expect(bimi.dmarc.enforced && bimi.dmarc.record == "v=DMARC1; p=reject" && bimi.dnsError == nil)
}

private let ruleJSON = #"""
{"id":"rule_1","userId":"usr_1","domainId":"dom_1","scope":"domain","name":"Catch-all","enabled":true,"pattern":"*",
 "matchField":"recipient","matchOperator":"exact","matchValue":"*","mailboxId":"mb_1","folderId":null,"action":"store",
 "forwardTo":null,"keepCopy":false,"rejectReason":null,"priority":5,"lastMatchedAt":null,"matchCount":12,
 "createdAt":"2026-10-03T08:00:00.000Z"}
"""#

let adminDomainsCases: [APICase] = [
    APICase(
        name: "adminDomains.domains", method: "GET", path: domains,
        response: #"{"domains":[\#(domainJSON)]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let list = try await client.adminDomains.domains()
            expectDomain(try #require(list.domains.first))
            #expect(list.dns == nil)
        }),
    APICase(
        name: "adminDomains.domains.includeDNS", method: "GET", path: domains, query: ["includeDns": "true"],
        response: #"""
        {"domains":[\#(domainJSON)],"dns":{"dom_1":{"routing":{"configured":true,"missing":[]},
         "sending":{"configured":false,"records":["DKIM"]},"auth":{"mx":"ok","spf":"missing","dkim":"unknown","dmarc":"ok"}}}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let list = try await client.adminDomains.domains(includeDNS: true)
            let summary = try #require(list.dns?["dom_1"])
            #expect(summary.routing.configured && summary.routing.missing.isEmpty)
            #expect(!summary.sending.configured && summary.sending.records == ["DKIM"])
            #expect(summary.auth == ["mx": .ok, "spf": .missing, "dkim": .unknown, "dmarc": .ok])
        }),
    APICase(
        name: "adminDomains.check", method: "POST", path: "\(domains)/check", body: #"{"hostname":"example.com"}"#,
        response: #"{"domain":{"hostname":"example.com","zone":{"id":"zone_1","name":"example.com"}}}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let result = try await client.adminDomains.check(hostname: "example.com")
            #expect(result.hostname == "example.com" && result.zone.id == "zone_1" && result.zone.name == "example.com")
        }),
    APICase(
        name: "adminDomains.connect", method: "POST", path: domains,
        body: #"{"hostname":"example.com","enableRouting":true,"enableSending":false,"replaceMxRecords":true,"skipDns":false,"receivingProvider":"cloudflare","sendingProvider":"none"}"#,
        response: #"{"domain":\#(domainJSON),"dns":\#(dnsJSON),"changes":{"zoneId":"zone_1","enabledEmailRouting":true,"createdSendingSubdomainTag":null,"previousCatchAll":null,"createdAddressRules":[],"deletedMxRecords":[]}}"#,
        idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let connected = try await client.adminDomains.connect(
                DomainConnect(
                    hostname: "example.com", enableRouting: true, enableSending: false, replaceMxRecords: true, skipDns: false,
                    receivingProvider: .cloudflare, sendingProvider: DomainSendingProvider.none))
            expectDomain(connected.domain)
            expectDNS(connected.dns)
            #expect(connected.dns.audit == nil)
        }),
    APICase(
        name: "adminDomains.connect.minimal", method: "POST", path: domains, body: #"{"hostname":"example.com"}"#,
        response: #"{"domain":\#(domainJSON),"dns":\#(dnsJSON),"changes":{}}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            _ = try await client.adminDomains.connect(DomainConnect(hostname: "example.com"))
        }),
    APICase(
        name: "adminDomains.domain", method: "GET", path: "\(domains)/dom_1", response: #"{"domain":\#(domainJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in expectDomain(try await client.adminDomains.domain(id: "dom_1")) }),
    APICase(
        name: "adminDomains.setDNSSkipped", method: "PATCH", path: "\(domains)/dom_1", body: #"{"dnsSkipped":false}"#,
        response: #"{"domain":\#(domainJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            expectDomain(try await client.adminDomains.setDNSSkipped(domainID: "dom_1", false))
        }),
    APICase(
        name: "adminDomains.deleteDomain", method: "DELETE", path: "\(domains)/dom_1", idempotent: false,
        run: { try await $0.adminDomains.deleteDomain(id: "dom_1") }),
    APICase(
        name: "adminDomains.dns", method: "GET", path: "\(domains)/dom_1/dns",
        response: #"""
        {"domain":\#(domainJSON),"dns":{"routing":{"records":[],"missing":[]},"sending":[],"sendingEnabled":true,
         "audit":{"mx":{"record":"mx","label":"MX","name":"example.com","status":"ok","found":["route1.mx.cloudflare.net"]},
                  "spf":{"record":"spf","label":"SPF","name":"example.com","status":"missing","found":[]},
                  "dkim":{"record":"dkim","label":"DKIM","name":"cf2024._domainkey.example.com","status":"unknown","found":[]},
                  "dmarc":{"record":"dmarc","label":"DMARC","name":"_dmarc.example.com","status":"ok","found":["v=DMARC1; p=none"]}}}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let view = try await client.adminDomains.dns(domainID: "dom_1")
            expectDomain(view.domain)
            #expect(view.dns.sendingEnabled && view.dns.audit?.mx.status == .ok && view.dns.audit?.spf.status == .missing)
            #expect(view.dns.audit?.dkim.name == "cf2024._domainkey.example.com" && view.dns.audit?.dmarc.found == ["v=DMARC1; p=none"])
        }),
    APICase(
        name: "adminDomains.health", method: "GET", path: "\(domains)/dom_1/health", response: #"{"health":\#(healthJSON)}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in expectHealth(try await client.adminDomains.health(domainID: "dom_1")) }),
    APICase(
        name: "adminDomains.repairHealth", method: "POST", path: "\(domains)/dom_1/health",
        body: #"{"keys":["create-dns:TXT:example.com"]}"#,
        response: #"{"results":[{"key":"create-dns:TXT:example.com","summary":"Add the SPF record","ok":false,"error":"Zone not writable"}],"health":\#(healthJSON)}"#,
        idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let result = try await client.adminDomains.repairHealth(domainID: "dom_1", keys: ["create-dns:TXT:example.com"])
            #expect(result.results.count == 1 && !result.results[0].ok && result.results[0].error == "Zone not writable")
            expectHealth(result.health)
        }),
    APICase(
        name: "adminDomains.fallback", method: "GET", path: "\(domains)/dom_1/fallback", response: #"{"fallback":["resend","ses"]}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.adminDomains.fallback(domainID: "dom_1") == [.resend, .ses])
        }),
    APICase(
        name: "adminDomains.setFallback", method: "PUT", path: "\(domains)/dom_1/fallback", body: #"{"fallback":["ses","smtp"]}"#,
        response: #"{"fallback":["ses","smtp"]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.adminDomains.setFallback(domainID: "dom_1", [.ses, .smtp]) == [.ses, .smtp])
        }),
    APICase(
        name: "adminDomains.tracking", method: "GET", path: "\(domains)/dom_1/tracking",
        response: #"{"hostname":"track.example.com","available":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let tracking = try await client.adminDomains.tracking(domainID: "dom_1")
            #expect(tracking.hostname == "track.example.com" && tracking.available)
        }),
    APICase(
        name: "adminDomains.setTracking", method: "PUT", path: "\(domains)/dom_1/tracking", body: #"{"hostname":"track.example.com"}"#,
        response: #"{"hostname":"track.example.com","available":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.adminDomains.setTracking(domainID: "dom_1", hostname: "track.example.com").hostname == "track.example.com")
        }),
    APICase(
        name: "adminDomains.setTracking.null", method: "PUT", path: "\(domains)/dom_1/tracking", body: #"{"hostname":null}"#,
        response: #"{"hostname":null,"available":true}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.adminDomains.setTracking(domainID: "dom_1", hostname: nil).hostname == nil)
        }),
    APICase(
        name: "adminDomains.bimi", method: "GET", path: "\(domains)/dom_1/bimi", response: bimiJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in expectBIMI(try await client.adminDomains.bimi(domainID: "dom_1")) }),
    APICase(
        name: "adminDomains.setBIMILogo", method: "PUT", path: "\(domains)/dom_1/bimi", body: #"{"svg":"<svg/>"}"#,
        response: bimiJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            expectBIMI(try await client.adminDomains.setBIMILogo(domainID: "dom_1", svg: "<svg/>"))
        }),
    APICase(
        name: "adminDomains.removeBIMILogo", method: "DELETE", path: "\(domains)/dom_1/bimi", response: bimiJSON, idempotent: true,
        run: { (client: ServerAPIClient) async throws in expectBIMI(try await client.adminDomains.removeBIMILogo(domainID: "dom_1")) }),
    APICase(
        name: "adminDomains.sending", method: "GET", path: "\(domains)/dom_1/sending",
        response: #"{"cloudflare":true,"resend":null,"resendStatus":null,"ses":false,"sesVerified":null}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let presence = try await client.adminDomains.sending(domainID: "dom_1")
            #expect(presence.cloudflare && presence.resend == nil && presence.resendStatus == nil)
            #expect(presence.ses == false && presence.sesVerified == nil)
        }),
    APICase(
        name: "adminDomains.setSending", method: "PUT", path: "\(domains)/dom_1/sending",
        body: #"{"provider":"cloudflare","replaceMx":true}"#, response: #"{"domain":\#(domainJSON),"warning":"DKIM pending"}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let change = try await client.adminDomains.setSending(domainID: "dom_1", provider: .cloudflare, replaceMx: true)
            expectDomain(change.domain)
            #expect(change.warning == "DKIM pending")
        }),
    APICase(
        name: "adminDomains.setSending.withoutReplaceMx", method: "PUT", path: "\(domains)/dom_1/sending", body: #"{"provider":"smtp"}"#,
        response: #"{"domain":\#(domainJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            #expect(try await client.adminDomains.setSending(domainID: "dom_1", provider: .smtp).warning == nil)
        }),
    APICase(
        name: "adminDomains.removeSending", method: "DELETE", path: "\(domains)/dom_1/sending", body: #"{"target":"resend"}"#,
        idempotent: true,
        run: { try await $0.adminDomains.removeSending(domainID: "dom_1", target: .resend) }),
    APICase(
        name: "adminDomains.receiving", method: "GET", path: "\(domains)/dom_1/receiving",
        response: #"{"cloudflare":true,"resend":false,"ses":null}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let presence = try await client.adminDomains.receiving(domainID: "dom_1")
            #expect(presence.cloudflare && presence.resend == false && presence.ses == nil)
        }),
    APICase(
        name: "adminDomains.setReceiving", method: "PUT", path: "\(domains)/dom_1/receiving", body: #"{"provider":"ses"}"#,
        response: #"{"domain":\#(domainJSON)}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            expectDomain(try await client.adminDomains.setReceiving(domainID: "dom_1", provider: .ses))
        }),
    APICase(
        name: "adminDomains.removeReceiving", method: "DELETE", path: "\(domains)/dom_1/receiving", body: #"{"target":"ses"}"#,
        idempotent: true,
        run: { try await $0.adminDomains.removeReceiving(domainID: "dom_1", target: .ses) }),
    APICase(
        name: "adminDomains.receivingSetup", method: "GET", path: "\(domains)/dom_1/receiving/ses",
        response: #"""
        {"credentials":true,"view":{"steps":[{"key":"key","label":"AWS keys","ok":true},{"key":"rule","label":"Receipt rule","ok":false,"detail":"Missing"}],
         "ready":false,"region":"eu-west-1","mx":"inbound-smtp.eu-west-1.amazonaws.com","dnsManaged":true}}
        """#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let setup = try await client.adminDomains.receivingSetup(domainID: "dom_1", provider: .ses)
            let view = try #require(setup.view)
            #expect(setup.credentials && !view.ready && view.region == "eu-west-1" && view.dnsManaged && view.restrictedKey == nil)
            #expect(view.mx == "inbound-smtp.eu-west-1.amazonaws.com" && view.steps.map(\.ok) == [true, false])
            #expect(view.steps[0].detail == nil && view.steps[1].detail == "Missing")
        }),
    APICase(
        name: "adminDomains.receivingSetup.withoutCredentials", method: "GET", path: "\(domains)/dom_1/receiving/ses",
        response: #"{"credentials":false,"view":null}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let setup = try await client.adminDomains.receivingSetup(domainID: "dom_1", provider: .ses)
            #expect(!setup.credentials && setup.view == nil)
        }),
    APICase(
        name: "adminDomains.runReceivingSetup", method: "POST", path: "\(domains)/dom_1/receiving/resend", body: #"{"replaceMx":true}"#,
        idempotent: false,
        run: { try await $0.adminDomains.runReceivingSetup(domainID: "dom_1", provider: .resend, replaceMx: true) }),
    APICase(
        name: "adminDomains.routingDomains", method: "GET", path: rules, query: ["list": "true"],
        response: #"{"domains":[\#(domainJSON)]}"#, idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            expectDomain(try #require(try await client.adminDomains.routingDomains().first))
        }),
    APICase(
        name: "adminDomains.routingRules", method: "GET", path: rules, query: ["domainId": "dom_1"],
        response: #"{"rules":[\#(ruleJSON)],"mailboxes":[{"id":"mb_1","localPart":"info","displayName":null,"disabled":false}]}"#,
        idempotent: true,
        run: { (client: ServerAPIClient) async throws in
            let result = try await client.adminDomains.routingRules(domainID: "dom_1")
            let rule = try #require(result.rules.first)
            #expect(rule.id == "rule_1" && rule.domainId == "dom_1" && rule.name == "Catch-all" && rule.enabled)
            #expect(rule.matchField == .recipient && rule.matchOperator == .exact && rule.matchValue == "*" && rule.action == .store)
            #expect(rule.mailboxId == "mb_1" && rule.forwardTo == nil && !rule.keepCopy && rule.rejectReason == nil)
            #expect(rule.priority == 5 && rule.lastMatchedAt == nil && rule.matchCount == 12)
            #expect(rule.createdAt == date("2026-10-03T08:00:00.000Z"))
            #expect(result.mailboxes.first?.localPart == "info" && result.mailboxes.first?.disabled == false)
        }),
    APICase(
        name: "adminDomains.createRoutingRule", method: "POST", path: rules,
        body: #"{"domainId":"dom_1","name":"Catch-all","enabled":true,"matchField":"recipient","matchOperator":"starts_with","matchValue":"*","action":"store","mailboxId":"mb_1","keepCopy":false,"priority":5}"#,
        response: #"{"id":"rule_9"}"#, idempotent: false,
        run: { (client: ServerAPIClient) async throws in
            let id = try await client.adminDomains.createRoutingRule(
                DomainRoutingRuleInput(
                    domainID: "dom_1", name: "Catch-all", enabled: true, matchField: .recipient, matchOperator: .startsWith,
                    matchValue: "*", action: .store, mailboxID: "mb_1", keepCopy: false, priority: 5))
            #expect(id == "rule_9")
        }),
    APICase(
        name: "adminDomains.updateRoutingRule", method: "PATCH", path: "\(rules)/rule_1",
        body: #"{"domainId":"dom_1","matchValue":"spam@","action":"reject","rejectReason":"No"}"#, idempotent: true,
        run: { try await $0.adminDomains.updateRoutingRule(
            id: "rule_1", DomainRoutingRuleInput(domainID: "dom_1", matchValue: "spam@", action: .reject, rejectReason: "No")) }),
    APICase(
        name: "adminDomains.deleteRoutingRule", method: "DELETE", path: "\(rules)/rule_1", idempotent: false,
        run: { try await $0.adminDomains.deleteRoutingRule(id: "rule_1") }),
]
