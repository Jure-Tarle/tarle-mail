import Foundation
import Testing
import TMJMAP
import TMModel
import TMStore
@testable import TMSync

/// A harness that has synced a server with a few inbox emails.
func syncedDevice(
    emails count: Int = 3, undoDelay: Duration = .zero, permissions: (any MailboxPermissionProvider)? = nil,
    server: FakeMailServer = makeServer(), store: AccountStore? = nil, clock: TestClock = TestClock()
) async throws -> Harness {
    for i in 0..<count { server.addEmail(email("m\(i)", at: Double(i))) }
    let device = try Harness(server: server, store: store, undoDelay: undoDelay, permissions: permissions, clock: clock)
    #expect(await device.engine.sync().isUpToDate)
    return device
}

let lostResponse = JMAPError.http(.transport(.timedOut))

@Suite struct OutboxMutationTests {
    /// Q6 O2: offline changes show at once, wait in the outbox and go out after reconnecting.
    @Test func offlineChangesApplyLocallyAndFlushAfterReconnect() async throws {
        let device = try await syncedDevice()
        device.server.setOffline(true)

        try await device.outbox.setKeywords(emailId: "m0", add: [.seen, .flagged])
        try await device.outbox.move(emailId: "m1", from: inbox, to: archive)
        try await device.outbox.delete(emailId: "m2")
        await device.outbox.process()

        #expect(try await device.store.email(id: "m0")?.keywords == [.seen, .flagged])
        #expect(try await device.store.email(id: "m1")?.mailboxIds == [archive])
        #expect(try await device.store.email(id: "m2")?.mailboxIds == [trash])
        #expect(try await device.store.outbox().count == 3)
        #expect(try await device.store.outbox(states: [.pending]).count == 3)
        // A sync while the changes wait does not undo them.
        device.server.setOffline(false)
        device.server.addEmail(email("new", at: 10))
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.email(id: "m1")?.mailboxIds == [archive])

        await device.outbox.process()
        #expect(try await device.store.outbox().isEmpty)
        #expect(device.server.email("m0")?.keywords == [.seen, .flagged])
        #expect(device.server.email("m1")?.mailboxIds == [archive])
        #expect(device.server.email("m2")?.mailboxIds == [trash])
        #expect(await device.engine.sync().isUpToDate)
        for id in ["m0", "m1", "m2"] {
            #expect(try await device.store.email(id: id) == device.server.email(id))
        }
    }

    @Test func deleteInTrashDestroysForGood() async throws {
        let server = makeServer()
        server.addEmail(email("t", in: trash, at: 1))
        let device = try await syncedDevice(emails: 0, server: server)
        try await device.outbox.delete(emailId: "t")
        #expect(try await device.store.email(id: "t") == nil)
        await device.outbox.process()
        #expect(device.server.email("t") == nil)
        #expect(try await device.store.outbox().isEmpty)
    }

    /// Q6 O3: a rejected change is rolled back visibly and stays as failed.
    @Test func rejectedChangeRollsBackAndIsMarkedFailed() async throws {
        let device = try await syncedDevice()
        let events = await device.outbox.events()
        device.server.setOffline(true)
        let id = try await device.outbox.setKeywords(emailId: "m0", add: [.flagged])
        try await device.outbox.setKeywords(emailId: "m1", add: [.seen])
        #expect(try await device.store.email(id: "m0")?.keywords == [.flagged])

        device.server.setReadOnly(account)
        device.server.setOffline(false)
        await device.outbox.process()

        #expect(try await device.store.email(id: "m0")?.keywords == [])
        #expect(try await device.store.email(id: "m1")?.keywords == [])
        let failed = try await device.store.outbox(states: [.failed])
        #expect(failed.count == 2)
        #expect(failed.first?.id == id)
        #expect(failed.first?.lastError == "forbidden")
        var iterator = events.makeAsyncIterator()
        let event = await iterator.next()
        #expect(event == .failed(OutboxFailure(id: id, kind: .setKeywords, emailIds: ["m0"], reason: "forbidden", isForbidden: true)))

        // A later sync does not bring the optimistic state back, and the failed items can be dropped.
        #expect(await device.engine.sync().isUpToDate)
        #expect(try await device.store.email(id: "m0")?.keywords == [])
        try await device.outbox.discard(id: id)
        #expect(try await device.store.outbox(states: [.failed]).count == 1)
    }

    @Test func rollbackWaitsWhenTheServerIsUnreachable() async throws {
        let device = try await syncedDevice()
        device.server.setOffline(true)
        try await device.outbox.setKeywords(emailId: "m0", add: [.flagged])
        await device.outbox.process()
        device.server.setOffline(false)
        device.server.inject(.failing(.http(.client(status: 400, body: Data()))), into: "update")
        device.server.inject(.failing(.http(.transport(.notConnectedToInternet))), into: "fetch")
        await device.outbox.process()
        #expect(try await device.store.email(id: "m0")?.keywords == [.flagged])
        #expect(try await device.store.outbox(states: [.failed]).count == 1)

        await device.outbox.process()
        #expect(try await device.store.email(id: "m0")?.keywords == [])
    }

    /// Q6 O7: the same mail moved on two devices; the server's final state wins on both after a sync.
    @Test(arguments: [true, false]) func concurrentMovesEndInTheServerState(otherDeviceFirst: Bool) async throws {
        let device = try await syncedDevice()
        let other = try Harness(server: device.server)
        #expect(await other.engine.sync().isUpToDate)

        device.server.setOffline(true)
        try await device.outbox.move(emailId: "m0", from: inbox, to: archive)
        try await other.outbox.move(emailId: "m0", from: inbox, to: folder)
        await device.outbox.process()
        await other.outbox.process()
        device.server.setOffline(false)

        if otherDeviceFirst {
            await other.outbox.process()
            await device.outbox.process()
        } else {
            await device.outbox.process()
            await other.outbox.process()
        }
        let final = try #require(device.server.email("m0"))
        #expect(final.mailboxIds == [otherDeviceFirst ? archive : folder])
        #expect(await device.engine.sync().isUpToDate)
        #expect(await other.engine.sync().isUpToDate)
        #expect(try await device.store.email(id: "m0") == final)
        #expect(try await other.store.email(id: "m0") == final)
    }

    @Test func transientErrorsKeepTheOrderAndBackOff() async throws {
        let device = try await syncedDevice()
        device.server.setOffline(true)
        try await device.outbox.setKeywords(emailId: "m0", add: [.seen])
        try await device.outbox.move(emailId: "m1", from: inbox, to: archive)
        await device.outbox.process()
        device.server.setOffline(false)
        device.server.inject(.failing(.http(.server(status: 502, body: Data()))), into: "update")
        await device.outbox.process()
        #expect(try await device.store.outbox(states: [.pending]).count == 2)
        #expect(device.server.email("m1")?.mailboxIds == [inbox], "the later item waits for the earlier one")
        await device.outbox.process()
        #expect(try await device.store.outbox().isEmpty)
        #expect(device.server.email("m0")?.keywords == [.seen])
        #expect(device.server.email("m1")?.mailboxIds == [archive])
        #expect(device.sleep.recorded.contains(.seconds(2)))
    }

    /// Q6 O9: a key revoked while offline: the outbox keeps its items until the user decides.
    @Test func revokedKeyKeepsTheOutbox() async throws {
        let device = try await syncedDevice()
        let events = await device.outbox.events()
        device.server.setOffline(true)
        try await device.outbox.setKeywords(emailId: "m0", add: [.seen])
        try await device.outbox.send(device.draft())
        await device.outbox.process()

        device.server.setOffline(false)
        device.server.setUnauthorized(true)
        await device.outbox.process()
        #expect(await device.engine.sync() == .authFailed)
        #expect(try await device.store.outbox(states: [.pending]).count == 2)
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == .authFailed)
        #expect(device.server.submissions.isEmpty)

        device.server.setUnauthorized(false)
        await device.outbox.resumeAfterSignIn()
        await device.outbox.process()
        #expect(try await device.store.outbox().isEmpty)
        #expect(device.server.submissions.count == 1)
    }

    @Test func savedDraftIdCarriesOverToLaterSavesAndTheSend() async throws {
        let device = try await syncedDevice()
        var draft = device.draft()
        device.server.setOffline(true)
        try await device.outbox.saveDraft(draft)
        draft.subject = "Second"
        try await device.outbox.saveDraft(draft)
        try await device.outbox.send(draft)
        await device.outbox.process()
        device.server.setOffline(false)
        await device.outbox.process()

        #expect(try await device.store.outbox().isEmpty)
        #expect(device.server.submissions.count == 1)
        // Every saved copy was replaced or cleaned up: no draft is left on the server.
        #expect(device.server.emails.filter { $0.keywords.contains(.draft) }.isEmpty)
    }
}

@Suite struct OutboxSendTests {
    /// Q6 O5: sending offline keeps the mail queued and sends it exactly once after reconnecting.
    @Test func offlineSendGoesOutOnceAfterReconnect() async throws {
        let device = try await syncedDevice()
        device.server.setOffline(true)
        let id = try await device.outbox.send(device.draft())
        await device.outbox.process()
        await device.outbox.process()
        #expect(try await device.store.outbox().map(\.id) == [id])

        device.server.setOffline(false)
        await device.outbox.process()
        await device.outbox.process()
        #expect(device.server.submissions.count == 1)
        #expect(try await device.store.outbox().isEmpty)
        let sentMail = device.server.emails.filter { $0.mailboxIds == [sent] }
        #expect(sentMail.count == 1)
        #expect(sentMail.first?.subject == "Hello")
    }

    @Test func sendCreatesTheDraftInTheIdentitysDraftsThenSubmits() async throws {
        let device = try await syncedDevice()
        let events = await device.outbox.events()
        let id = try await device.outbox.send(device.draft())
        await device.outbox.process()
        let submission = try #require(device.server.submissions.first)
        #expect(submission.identityId == identityId)
        #expect(submission.draftEmailId.hasPrefix("draft"))
        #expect(device.server.allCalls.filter { ["createDraft", "submit", "lookup"].contains($0) } == ["createDraft", "submit"])
        var iterator = events.makeAsyncIterator()
        guard case .sent(let sentId, _, let submissionId) = await iterator.next() else {
            Issue.record("expected a sent event")
            return
        }
        #expect(sentId == id)
        #expect(submissionId == submission.id)
    }

    /// plans/03 S8 acceptance 1 and Q6 O6: the response of a successful submission is lost; the retry finds the
    /// draft gone and does not submit again.
    @Test func timeoutAfterSuccessfulSubmissionDoesNotSendTwice() async throws {
        let clock = TestClock()
        let device = try await syncedDevice(undoDelay: .seconds(10), clock: clock)
        device.server.inject(.afterApplying(lostResponse), into: "submit")
        try await device.outbox.send(device.draft())
        await device.outbox.process()
        clock.advance(11)
        await device.outbox.process()
        #expect(device.server.submissions.count == 1)
        #expect(try await device.store.outbox(states: [.pending]).count == 1)

        await device.outbox.process()
        #expect(device.server.submissions.count == 1)
        #expect(device.server.calls("submit") == 1)
        #expect(device.server.calls("lookup") == 1)
        #expect(try await device.store.outbox().isEmpty)
    }

    @Test func timeoutBeforeTheSubmissionReachedTheServerSendsOnce() async throws {
        let clock = TestClock()
        let device = try await syncedDevice(undoDelay: .seconds(10), clock: clock)
        device.server.inject(.failing(lostResponse), into: "submit")
        try await device.outbox.send(device.draft())
        await device.outbox.process()
        clock.advance(11)
        await device.outbox.process()
        #expect(device.server.submissions.isEmpty)
        await device.outbox.process()
        #expect(device.server.submissions.count == 1)
        #expect(device.server.calls("createDraft") == 1)
    }

    /// The server stores the client's Message-ID on the draft, so the retry finds the first copy and reuses it.
    @Test func lostDraftResponseIsFoundByMessageIdAndNoSecondDraftIsCreated() async throws {
        let device = try await syncedDevice()
        device.server.inject(.afterApplying(lostResponse), into: "createDraft")
        try await device.outbox.send(device.draft())
        await device.outbox.process()
        await device.outbox.process()
        #expect(device.server.submissions.count == 1)
        #expect(device.server.calls("createDraft") == 1)
        #expect(device.server.calls("lookup") == 1)
        #expect(device.server.emails.filter { $0.keywords.contains(.draft) }.isEmpty)
    }

    @Test func lostSaveDraftResponseReusesTheServerDraft() async throws {
        let device = try await syncedDevice()
        device.server.inject(.afterApplying(lostResponse), into: "createDraft")
        try await device.outbox.saveDraft(device.draft())
        await device.outbox.process()
        await device.outbox.process()
        #expect(device.server.calls("createDraft") == 1)
        #expect(device.server.emails.filter { $0.keywords.contains(.draft) }.count == 1)
        #expect(try await device.store.outbox().isEmpty)
    }

    /// The draft is gone after a submission, so the retry finds the sent copy by the Message-ID and does not resubmit.
    @Test func sentCopyIsFoundByMessageIdAfterALostSubmitResponse() async throws {
        let device = try await syncedDevice()
        let draft = device.draft()
        device.server.inject(.afterApplying(lostResponse), into: "submit")
        try await device.outbox.send(draft)
        await device.outbox.process()
        await device.outbox.process()
        #expect(device.server.submissions.count == 1)
        #expect(device.server.calls("submit") == 1)
        let found = try await device.server.lookupSend(messageId: draft.messageId, draftEmailId: nil)
        let sent = try #require(found.messages.first)
        #expect(found.messages.count == 1 && !OutboxProcessor.isDraft(sent))
        #expect(try await device.store.outbox().isEmpty)
    }

    /// plans/03 S8 acceptance 2: the app ends during the undo delay; after the restart the send waits out the rest
    /// and goes out once.
    @Test func restartDuringUndoDelayResumes() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "tmsync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock()
        let server = makeServer()
        do {
            let device = try await syncedDevice(
                undoDelay: .seconds(10), server: server, store: try AccountStore(directory: directory), clock: clock)
            try await device.outbox.send(device.draft())
            clock.advance(4)
            await device.outbox.process()
            #expect(server.submissions.isEmpty)
            await device.outbox.stop()
        }

        let relaunched = try Harness(server: server, store: try AccountStore(directory: directory), clock: clock)
        try await relaunched.outbox.start()
        await relaunched.outbox.process()
        #expect(server.submissions.isEmpty, "the rest of the delay still applies")
        // The wake timer starts in its own task (OutboxProcessor.scheduleWake), so its sleep is recorded
        // shortly after process() returns; wait for it instead of reading it at once.
        #expect(try await eventually { relaunched.sleep.recorded.contains { $0 > .seconds(5) && $0 <= .seconds(6) } })

        clock.advance(7)
        await relaunched.outbox.process()
        #expect(server.submissions.count == 1)
        #expect(try await relaunched.store.outbox().isEmpty)
    }

    @Test func restartInTheMiddleOfASendChecksBeforeRepeating() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "tmsync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = makeServer()
        let clock = TestClock()
        let store = try AccountStore(directory: directory)
        let device = try await syncedDevice(undoDelay: .seconds(30), server: server, store: store, clock: clock)
        try await device.outbox.send(device.draft())
        // The app dies right after the submission went out: the item is still in flight with its progress.
        let entry = try #require(try await store.outbox().first)
        let claimed = try #require(try await store.claimOutbox(id: entry.id))
        var progress = Progress()
        progress.draftAttempted = true
        progress.submissionAttempted = true
        guard case .send(let draft, _) = claimed.item.payload,
              case .created(let draftId) = try await server.createDraft(
                  OutboxProcessor.emailDraft(draft, identity: identity), messageId: draft.messageId, destroying: [])
        else { throw SyncFailure.rejected("setup") }
        progress.draftEmailId = draftId
        try await store.setOutboxProgress(progress.encoded, id: entry.id)
        _ = try await server.submit(identityId: identityId, emailId: draftId)

        clock.advance(31)
        let relaunched = try Harness(server: server, store: try AccountStore(directory: directory), clock: clock)
        try await relaunched.outbox.start()
        await relaunched.outbox.process()
        #expect(server.submissions.count == 1)
        #expect(try await relaunched.store.outbox().isEmpty)
    }

    /// plans/03 S8 acceptance 2, user cancel: nothing reaches the server.
    @Test func cancelDuringUndoDelaySendsNothing() async throws {
        let clock = TestClock()
        let device = try await syncedDevice(undoDelay: .seconds(10), clock: clock)
        let draft = device.draft()
        let id = try await device.outbox.send(draft)
        await device.outbox.process()
        clock.advance(5)
        #expect(try await device.outbox.cancelSend(id: id) == draft)
        clock.advance(30)
        await device.outbox.process()
        #expect(device.server.submissions.isEmpty)
        #expect(device.server.calls("createDraft") == 0)
        #expect(try await device.store.outbox().isEmpty)
    }

    @Test func cancelIsRefusedOnceTheSendStarted() async throws {
        let clock = TestClock()
        let device = try await syncedDevice(undoDelay: .seconds(10), clock: clock)
        device.server.inject(.failing(lostResponse), into: "submit")
        let id = try await device.outbox.send(device.draft())
        await device.outbox.process()
        clock.advance(11)
        await device.outbox.process()
        #expect(try await device.store.outbox(states: [.pending]).map(\.id) == [id])
        #expect(try await device.outbox.cancelSend(id: id) == nil)
        await device.outbox.process()
        #expect(device.server.submissions.count == 1)
    }

    @Test func undoDelayIsClampedToThirtySeconds() async throws {
        let clock = TestClock()
        let device = try await syncedDevice(clock: clock)
        try await device.outbox.send(device.draft(), undoDelay: .seconds(120))
        guard case .send(_, let sendAfter) = try await device.store.outbox().first?.item.payload else {
            Issue.record("expected a send")
            return
        }
        #expect(sendAfter == clock.now.addingTimeInterval(30))
    }

    /// plans/03 S8 acceptance 3: a `read_only` mailbox cannot send, refused locally.
    @Test func readOnlyIdentityIsRefusedLocally() async throws {
        let device = try await syncedDevice(server: makeServer(maySubmit: false))
        await #expect(throws: OutboxError.notPermitted(mailboxId: account)) {
            try await device.outbox.send(device.draft())
        }
        #expect(try await device.store.outbox().isEmpty)
    }

    @Test func serverPermissionOverridesJMAPRights() async throws {
        let device = try await syncedDevice(permissions: FixedPermissions(permission: .readOnly))
        await #expect(throws: OutboxError.notPermitted(mailboxId: account)) {
            try await device.outbox.send(device.draft())
        }
        let allowed = try await syncedDevice(
            undoDelay: .seconds(30), permissions: FixedPermissions(permission: .sendAs), server: makeServer(maySubmit: false))
        try await allowed.outbox.send(allowed.draft())
        #expect(try await allowed.store.outbox().count == 1)
    }

    /// plans/03 S8 acceptance 3, server side: a refused send ends as failed with the reason.
    @Test func serverRefusalMarksTheSendFailed() async throws {
        let device = try await syncedDevice()
        let events = await device.outbox.events()
        device.server.setReadOnly(account)
        let id = try await device.outbox.send(device.draft())
        await device.outbox.process()
        let failed = try await device.store.outbox(states: [.failed])
        #expect(failed.map(\.id) == [id])
        #expect(failed.first?.lastError?.hasPrefix("forbidden") == true)
        var iterator = events.makeAsyncIterator()
        guard case .failed(let failure) = await iterator.next() else {
            Issue.record("expected a failure")
            return
        }
        #expect(failure.isForbidden)
        #expect(device.server.submissions.isEmpty)
    }

    @Test func http403OnSendMarksItFailed() async throws {
        let device = try await syncedDevice()
        device.server.inject(.failing(.http(.forbidden(body: Data()))), into: "createDraft")
        let id = try await device.outbox.send(device.draft())
        await device.outbox.process()
        #expect(try await device.store.outbox(states: [.failed]).map(\.id) == [id])
        #expect(try await device.store.outbox(states: [.failed]).first?.lastError == "forbidden")
    }
}
