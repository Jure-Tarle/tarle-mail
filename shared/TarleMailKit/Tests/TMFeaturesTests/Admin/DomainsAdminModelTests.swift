import Foundation
import Testing
import TMNetworking
import TMServerAPI
@testable import TMFeatures

@MainActor
struct DomainsAdminModelTests {
    private let domains = "\(adminBase)/domains"
    private let rules = "\(adminBase)/routing-rules"

    private let dnsJSON = """
        {"domain":\(domainJSON()),"dns":{"routing":{"records":[{"id":"r1","type":"MX","name":"example.com","content":"route1.mx.cloudflare.net","priority":10,"ttl":1}],
         "missing":[]},"sending":[{"type":"TXT","name":"example.com","content":"v=spf1 ~all"}],"sendingEnabled":true}}
        """

    private let healthJSON = """
        {"health":{"hostname":"example.com","manual":false,"checkedAt":"2026-11-22T10:00:00.000Z",
         "checks":[{"id":"spf","label":"SPF","status":"missing","message":"No SPF","found":[],"expected":["v=spf1"]}],
         "plan":[{"key":"create-dns:TXT:example.com","checkId":"spf","summary":"Add SPF"}]}}
        """

    private func bimiJSON(hasLogo: Bool = true) -> String {
        """
        {"hasLogo":\(hasLogo),"logoUrl":"https://mail.example.test/bimi/example.com.svg","https":true,
         "record":{"name":"default._bimi.example.com","expected":"v=BIMI1; l=https://x","current":null,"state":"missing"},
         "dmarc":{"record":"v=DMARC1; p=reject","enforced":true},"managed":true,"dnsError":null}
        """
    }

    private func make() async throws -> (model: DomainsAdminModel, f: AdminFixture) {
        let f = try await AdminFixture.unlocked()
        f.http.json("GET", domains, #"{"domains":[\#(domainJSON())]}"#)
        f.http.json("GET", "\(domains)/dom_1/dns", dnsJSON)
        f.http.json("GET", "\(domains)/dom_1/health", healthJSON)
        f.http.json("GET", "\(domains)/dom_1/fallback", #"{"fallback":["resend"]}"#)
        f.http.json("GET", "\(domains)/dom_1/tracking", #"{"hostname":null,"available":true}"#)
        f.http.json("GET", "\(domains)/dom_1/bimi", bimiJSON(hasLogo: false))
        f.http.json("GET", "\(domains)/dom_1/sending", #"{"cloudflare":true,"resend":true,"ses":false}"#)
        f.http.json("GET", "\(domains)/dom_1/receiving", #"{"cloudflare":true}"#)
        return (DomainsAdminModel(context: f.context), f)
    }

    // MARK: List

    @Test func domainListShowsDNSStatusLights() async throws {
        let f = try await AdminFixture.unlocked()
        let model = DomainsAdminModel(context: f.context)
        f.http.json(
            "GET", domains,
            """
            {"domains":[\(domainJSON("d_ok", host: "ok.test")),\(domainJSON("d_warn", host: "warn.test")),
              \(domainJSON("d_bad", host: "bad.test", status: "error")),\(domainJSON("d_mx", host: "mx.test")),
              \(domainJSON("d_pending", host: "pending.test", status: "pending")),\(domainJSON("d_none", host: "none.test"))],
             "dns":{
              "d_ok":{"routing":{"configured":true,"missing":[]},"sending":{"configured":true,"records":[]},"auth":{"mx":"ok","spf":"ok","dkim":"ok","dmarc":"ok"}},
              "d_warn":{"routing":{"configured":true,"missing":[]},"sending":{"configured":true,"records":[]},"auth":{"mx":"ok","spf":"missing","dkim":"ok","dmarc":"ok"}},
              "d_bad":{"routing":{"configured":true,"missing":[]},"sending":{"configured":true,"records":[]}},
              "d_mx":{"routing":{"configured":true,"missing":[]},"sending":{"configured":true,"records":[]},"auth":{"mx":"missing","spf":"ok","dkim":"ok","dmarc":"ok"}},
              "d_pending":{"routing":{"configured":true,"missing":[]},"sending":{"configured":true,"records":[]},"auth":{"mx":"ok","spf":"ok","dkim":"ok","dmarc":"ok"}}}}
            """)
        await model.load()
        let light = { (id: String) in model.light(for: model.domains.first { $0.id == id }!) }
        #expect(light("d_ok") == .ok && light("d_warn") == .warning && light("d_bad") == .problem)
        #expect(light("d_mx") == .problem && light("d_pending") == .warning && light("d_none") == .unknown)
        #expect(queryItems(try #require(f.http.requests("GET", domains).last))["includeDns"] == "true")
    }

    // MARK: Detail, DNS text, health

    @Test func detailGathersTheSectionsAndOffersCopyableDNS() async throws {
        let (model, f) = try await make()
        f.http.fail("GET", "\(domains)/dom_1/tracking", .server(status: 500, body: Data()))
        await model.loadDetail(id: "dom_1")
        let detail = try #require(model.detail)
        #expect(model.detailState == .loaded && detail.health?.plan.count == 1 && detail.fallback == [.resend])
        #expect(detail.tracking == nil, "a section the server could not answer is left out")
        #expect(detail.sending?.resend == true && detail.bimi?.hasLogo == false)
        #expect(detail.copyableDNS == "MX\texample.com\t10 route1.mx.cloudflare.net\nTXT\texample.com\tv=spf1 ~all")
        let partial = try JSONDecoder().decode(DNSRecord.self, from: Data(#"{"type":"MX"}"#.utf8))
        #expect(DomainsAdminModel.copyableText([partial]) == "")
    }

    @Test func repairsPickedHealthItems() async throws {
        let (model, f) = try await make()
        f.http.json(
            "POST", "\(domains)/dom_1/health",
            #"{"results":[{"key":"create-dns:TXT:example.com","summary":"Add SPF","ok":true}],"health":{"hostname":"example.com","manual":false,"checkedAt":"2026-11-22T10:05:00.000Z","checks":[],"plan":[]}}"#)
        await model.loadDetail(id: "dom_1")
        #expect(await model.repairHealth(keys: []) == false && model.problem == .invalid("Pick 1 to 50 repairs."))
        #expect(await model.repairHealth(keys: ["create-dns:TXT:example.com"]))
        #expect(model.repairResult?.results.first?.ok == true && model.detail?.health?.plan.isEmpty == true)
        #expect(try jsonBody(try #require(f.http.requests("POST", "\(domains)/dom_1/health").last))["keys"] as? [String] == ["create-dns:TXT:example.com"])
    }

    // MARK: MX conflict

    @Test func connectingWithOtherMXRecordsAsksBeforeReplacing() async throws {
        let (model, f) = try await make()
        let connected = #"{"domain":\#(domainJSON()),"dns":{"routing":{"records":[],"missing":[]},"sending":[],"sendingEnabled":false},"changes":{}}"#
        f.http.fail("POST", domains, .client(status: 409, body: mxConflictBody(code: "MX_RECORDS_CONFLICT")))
        #expect(await model.connect(DomainConnect(hostname: " Example.COM ", enableRouting: true)) == nil)
        let prompt = try #require(model.mxPrompt)
        #expect(prompt.conflict.code == "MX_RECORDS_CONFLICT" && prompt.conflict.records.first?.content == "mx.other.net")
        #expect(model.problem == nil)
        var first = try jsonBody(try #require(f.http.requests("POST", domains).last))
        #expect(first["hostname"] as? String == "example.com" && first["replaceMxRecords"] == nil)

        // Declining sends nothing more.
        model.cancelMXConflict()
        let confirmed = await model.confirmReplaceMX()
        #expect(model.mxPrompt == nil && confirmed == false)
        #expect(f.http.requests("POST", domains).count == 1)

        // Confirming repeats the request with replaceMxRecords.
        _ = await model.connect(DomainConnect(hostname: "example.com", enableRouting: true))
        f.http.json("POST", domains, connected, status: 201)
        #expect(await model.confirmReplaceMX())
        first = try jsonBody(try #require(f.http.requests("POST", domains).last))
        #expect(first["replaceMxRecords"] as? Bool == true && first["enableRouting"] as? Bool == true)
        #expect(model.mxPrompt == nil && model.lastConnected?.domain.hostname == "example.com")
    }

    @Test func choosingCloudflareSendingAsksBeforeReplacingMX() async throws {
        let (model, f) = try await make()
        await model.loadDetail(id: "dom_1")
        f.http.fail("PUT", "\(domains)/dom_1/sending", .client(status: 409, body: mxConflictBody()))
        #expect(await model.setSending(.cloudflare) == false)
        #expect(model.mxPrompt?.action == .setSending(domainID: "dom_1", provider: .cloudflare))
        #expect(try jsonBody(try #require(f.http.requests("PUT", "\(domains)/dom_1/sending").last))["replaceMx"] == nil)

        f.http.json("PUT", "\(domains)/dom_1/sending", #"{"domain":\#(domainJSON()),"warning":null}"#)
        #expect(await model.confirmReplaceMX())
        let sent = try jsonBody(try #require(f.http.requests("PUT", "\(domains)/dom_1/sending").last))
        #expect(sent["replaceMx"] as? Bool == true && sent["provider"] as? String == "cloudflare")
        #expect(model.mxPrompt == nil)
    }

    @Test func receivingSetupAsksBeforeReplacingMX() async throws {
        let (model, f) = try await make()
        await model.loadDetail(id: "dom_1")
        f.http.fail("POST", "\(domains)/dom_1/receiving/resend", .client(status: 409, body: mxConflictBody()))
        #expect(await model.runReceivingSetup(.resend) == false)
        #expect(model.mxPrompt?.action == .receivingSetup(domainID: "dom_1", provider: .resend))
        f.http.json("POST", "\(domains)/dom_1/receiving/resend", #"{"ok":true}"#)
        f.http.json("GET", "\(domains)/dom_1/receiving/resend", #"{"credentials":true,"view":{"steps":[],"ready":true,"dnsManaged":true}}"#)
        #expect(await model.confirmReplaceMX())
        #expect(try jsonBody(try #require(f.http.requests("POST", "\(domains)/dom_1/receiving/resend").last))["replaceMx"] as? Bool == true)
    }

    @Test func aSendingChangeWarningIsShownButTheChoiceStands() async throws {
        let (model, f) = try await make()
        await model.loadDetail(id: "dom_1")
        f.http.json("PUT", "\(domains)/dom_1/sending", #"{"domain":\#(domainJSON()),"warning":"Enabling failed"}"#)
        #expect(await model.setSending(.resend))
        #expect(model.problem == .rejected("Enabling failed"))
    }

    // MARK: Fallback, tracking, BIMI

    @Test func fallbackTrackingAndRemovals() async throws {
        let (model, f) = try await make()
        await model.loadDetail(id: "dom_1")
        f.http.json("PUT", "\(domains)/dom_1/fallback", #"{"fallback":["ses","resend"]}"#)
        #expect(await model.setFallback([.resend, .resend]) == false && model.problem == .invalid("Each provider can appear once."))
        #expect(await model.setFallback([.none]) == false)
        #expect(await model.setFallback([.ses, .resend]) && model.detail?.fallback == [.ses, .resend])

        f.http.json("PUT", "\(domains)/dom_1/tracking", #"{"hostname":"t.example.com","available":true}"#)
        #expect(await model.setTracking(hostname: " T.example.com "))
        #expect(try jsonBody(try #require(f.http.requests("PUT", "\(domains)/dom_1/tracking").last))["hostname"] as? String == "t.example.com")
        #expect(await model.setTracking(hostname: ""))
        #expect(try jsonBody(try #require(f.http.requests("PUT", "\(domains)/dom_1/tracking").last))["hostname"] is NSNull)

        f.http.json("DELETE", "\(domains)/dom_1/sending", #"{"ok":true}"#)
        #expect(await model.removeSending(.resend))
        #expect(try jsonBody(try #require(f.http.requests("DELETE", "\(domains)/dom_1/sending").last))["target"] as? String == "resend")
    }

    @Test func bimiLogoOver32KBIsRefusedBeforeTheUpload() async throws {
        let (model, f) = try await make()
        await model.loadDetail(id: "dom_1")
        f.http.json("PUT", "\(domains)/dom_1/bimi", bimiJSON())
        f.http.json("DELETE", "\(domains)/dom_1/bimi", bimiJSON(hasLogo: false))
        let atLimit = "<svg>" + String(repeating: "a", count: DomainsAdminModel.bimiMaxBytes - 11) + "</svg>"
        #expect(atLimit.utf8.count == DomainsAdminModel.bimiMaxBytes)
        let tooBig = atLimit + "x"
        #expect(await model.setBIMILogo(svg: tooBig) == false)
        #expect(model.problem == .invalid("The logo is larger than 32 KB."))
        #expect(await model.setBIMILogo(svg: "  ") == false)
        #expect(f.http.requests("PUT", "\(domains)/dom_1/bimi").isEmpty)

        #expect(await model.setBIMILogo(svg: atLimit))
        #expect(model.detail?.bimi?.hasLogo == true)
        #expect(await model.removeBIMILogo())
        #expect(model.detail?.bimi?.hasLogo == false)
    }

    // MARK: Routing rules

    private func loadRules(_ model: DomainsAdminModel, _ f: AdminFixture, _ list: [String]) async {
        f.http.json(
            "GET", rules, #"{"rules":[\#(list.joined(separator: ","))],"mailboxes":[{"id":"mb_1","localPart":"info","displayName":null,"disabled":false}]}"#)
        await model.loadRules(domainID: "dom_1")
    }

    @Test func rulesAreOrderedByPriorityWithTheCatchAllApart() async throws {
        let (model, f) = try await make()
        await loadRules(
            model, f,
            [ruleJSON("r1", value: "a", priority: 5), ruleJSON("r2", value: "b", priority: 50), ruleJSON("r3", value: "*", priority: 0),
             ruleJSON("r4", value: "c", action: "spam", priority: 20, mailbox: nil)])
        #expect(model.rulesState == .loaded && model.orderedRules.map(\.id) == ["r2", "r4", "r1"])
        #expect(model.catchAll?.id == "r3")
        #expect(queryItems(try #require(f.http.requests("GET", rules).last))["domainId"] == "dom_1")
        #expect(model.isEditable(model.orderedRules[0]) && !model.isEditable(model.orderedRules[1]))
    }

    @Test func createsAValidatedRule() async throws {
        let (model, f) = try await make()
        f.http.json("POST", rules, #"{"id":"r9"}"#, status: 201)
        await loadRules(model, f, [])
        var draft = DomainsAdminModel.RuleDraft()
        #expect(await model.createRule(domainID: "dom_1", draft) == false)
        #expect(model.problem == .invalid("Enter what the rule matches."))
        draft.matchValue = "sales"
        #expect(await model.createRule(domainID: "dom_1", draft) == false)
        #expect(model.problem == .invalid("Pick the mailbox that receives the mail."))
        draft.action = .forward
        draft.forwardTo = "nobody"
        #expect(await model.createRule(domainID: "dom_1", draft) == false)
        draft.action = .store
        draft.mailboxID = "mb_1"
        draft.matchOperator = .regex
        draft.matchValue = "("
        #expect(await model.createRule(domainID: "dom_1", draft) == false)
        #expect(model.problem == .invalid("The pattern is not a valid regular expression."))
        draft.matchValue = "^sales"
        draft.priority = 1001
        #expect(await model.createRule(domainID: "dom_1", draft) == false)
        #expect(f.http.requests("POST", rules).isEmpty)

        draft.priority = 100
        #expect(await model.createRule(domainID: "dom_1", draft))
        let sent = try jsonBody(try #require(f.http.requests("POST", rules).last))
        #expect(sent["domainId"] as? String == "dom_1" && sent["matchValue"] as? String == "^sales")
        #expect(sent["matchOperator"] as? String == "regex" && sent["action"] as? String == "store")
        #expect(sent["mailboxId"] as? String == "mb_1" && sent["priority"] as? Int == 100 && sent["forwardTo"] == nil)
    }

    @Test func updatesTogglesAndDeletesRules() async throws {
        let (model, f) = try await make()
        f.http.json("PATCH", "\(rules)/r1", #"{"ok":true}"#)
        f.http.json("DELETE", "\(rules)/r1", #"{"ok":true}"#)
        await loadRules(model, f, [ruleJSON("r1", value: "a"), ruleJSON("r4", value: "c", action: "trash", mailbox: nil)])
        let rule = try #require(model.rules?.rules.first { $0.id == "r1" })
        #expect(await model.setRule(rule, enabled: false))
        let sent = try jsonBody(try #require(f.http.requests("PATCH", "\(rules)/r1").last))
        #expect(sent["enabled"] as? Bool == false && sent["matchValue"] as? String == "a" && sent["mailboxId"] as? String == "mb_1")
        let trash = try #require(model.rules?.rules.first { $0.id == "r4" })
        #expect(await model.setRule(trash, enabled: false) == false && model.problem == .forbidden)
        #expect(await model.deleteRule(rule))
        #expect(model.rules?.rules.map(\.id) == ["r4"])
    }

    @Test func catchAllIsCreatedOnceAndThenUpdated() async throws {
        let (model, f) = try await make()
        f.http.json("POST", rules, #"{"id":"r7"}"#, status: 201)
        f.http.json("PATCH", "\(rules)/r7", #"{"ok":true}"#)
        await loadRules(model, f, [])
        #expect(await model.setCatchAll(domainID: "dom_1", .catchAll(action: .reject, rejectReason: "No such user")))
        let created = try jsonBody(try #require(f.http.requests("POST", rules).last))
        #expect(created["matchValue"] as? String == "*" && created["action"] as? String == "reject")
        #expect(created["rejectReason"] as? String == "No such user" && created["matchField"] == nil)

        await loadRules(model, f, [ruleJSON("r7", value: "*", action: "reject", priority: 0, mailbox: nil)])
        #expect(model.catchAll?.id == "r7")
        #expect(await model.setCatchAll(domainID: "dom_1", .catchAll(action: .store, mailboxID: "mb_1")))
        #expect(f.http.requests("POST", rules).count == 1)
        let updated = try jsonBody(try #require(f.http.requests("PATCH", "\(rules)/r7").last))
        #expect(updated["matchValue"] as? String == "*" && updated["action"] as? String == "store")
    }

    // MARK: Connect and delete

    @Test func checkAndDeleteAreGuarded() async throws {
        let (model, f) = try await make()
        f.http.json("POST", "\(domains)/check", #"{"domain":{"hostname":"example.com","zone":{"id":"zone_1","name":"example.com"}}}"#)
        f.http.json("DELETE", "\(domains)/dom_1", #"{"ok":true}"#)
        #expect(await model.check(hostname: "nodomain") == nil && model.problem == .invalid("Enter a domain such as example.com."))
        #expect(await model.check(hostname: "Example.com")?.zone.id == "zone_1")
        await model.load()
        let domain = try #require(model.domains.first)
        #expect(await model.delete(domain, confirmation: "other.com") == false && model.problem == .confirmationMismatch)
        #expect(f.http.requests("DELETE", "\(domains)/dom_1").isEmpty)
        #expect(await model.delete(domain, confirmation: "example.com") && model.domains.isEmpty)
    }
}
