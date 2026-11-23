import Foundation
import Testing
import TMFeatures
import TMSync
@testable import TarleMail

@MainActor
private final class FakeTarget: LiveUpdatesTarget {
    private(set) var log: [String] = []

    func pauseLiveUpdates() async { log.append("pause") }
    func resumeLiveUpdates() async { log.append("resume") }
}

/// Live updates stop while the Mac sleeps or has no network and come back with a pass afterwards (plans/01 M7.2).
@MainActor
@Suite("Live updates")
struct LiveUpdatesTests {
    private func controller(_ targets: [FakeTarget]) -> LiveUpdatesController {
        LiveUpdatesController(targets: { targets }, holdsActivity: false)
    }

    @Test func accountsRunUntilTheMacSleeps() async {
        let target = FakeTarget()
        let live = controller([target])
        await live.apply()
        #expect(live.state == .running)
        #expect(target.log.isEmpty)

        await live.handle(.willSleep)
        #expect(live.state == .pausedForSleep)
        #expect(target.log == ["pause"])

        await live.handle(.didWake)
        #expect(live.state == .running)
        #expect(target.log == ["pause", "resume"])
    }

    @Test func aLostNetworkPausesAndAReturnedOneResumes() async {
        let target = FakeTarget()
        let live = controller([target])
        await live.setReachable(false)
        #expect(live.state == .pausedOffline)
        #expect(!live.isReachable)
        await live.setReachable(true)
        #expect(live.state == .running)
        #expect(target.log == ["pause", "resume"])
    }

    @Test func wakingUpWithoutNetworkStaysPaused() async {
        let target = FakeTarget()
        let live = controller([target])
        await live.handle(.willSleep)
        await live.setReachable(false)
        await live.handle(.didWake)
        #expect(live.state == .pausedOffline)
        #expect(target.log == ["pause"])
        await live.setReachable(true)
        #expect(target.log == ["pause", "resume"])
    }

    @Test func repeatedEventsDoNotRepeatTheWork() async {
        let target = FakeTarget()
        let live = controller([target])
        await live.handle(.willSleep)
        await live.handle(.willSleep)
        await live.setReachable(false)
        #expect(target.log == ["pause"])
        await live.setReachable(true)
        await live.handle(.didWake)
        await live.handle(.didWake)
        #expect(target.log == ["pause", "resume"])
    }

    @Test func everyAccountFollowsAndANewOneStartsPausedWhileTheMacSleeps() async {
        let first = FakeTarget()
        let second = FakeTarget()
        var all = [first]
        let live = LiveUpdatesController(targets: { all }, holdsActivity: false)
        await live.handle(.willSleep)
        all.append(second)
        await live.apply()
        #expect(first.log == ["pause"])
        #expect(second.log == ["pause"])
        await live.handle(.didWake)
        #expect(first.log == ["pause", "resume"])
        #expect(second.log == ["pause", "resume"])
    }

    @Test func aNewAccountWhileRunningIsLeftAlone() async {
        let first = FakeTarget()
        let second = FakeTarget()
        var all = [first]
        let live = LiveUpdatesController(targets: { all }, holdsActivity: false)
        await live.apply()
        all.append(second)
        await live.apply()
        #expect(first.log.isEmpty)
        #expect(second.log.isEmpty)
    }

    @Test func followsTheStreamsOfTheSystem() async {
        let target = FakeTarget()
        let live = controller([target])
        let (power, powerIn) = AsyncStream<PowerEvent>.makeStream()
        let (network, networkIn) = AsyncStream<Bool>.makeStream()
        live.start(power: power, reachability: network)
        powerIn.yield(.willSleep)
        #expect(await eventually { target.log == ["pause"] })
        powerIn.yield(.didWake)
        #expect(await eventually { target.log == ["pause", "resume"] })
        networkIn.yield(false)
        #expect(await eventually { target.log == ["pause", "resume", "pause"] })
        networkIn.yield(true)
        #expect(await eventually { target.log == ["pause", "resume", "pause", "resume"] })
        live.stop()
    }

    @Test func aSessionPausesAndResumesItsEngine() async throws {
        let (_, session) = try await signedInApp()
        await session.pauseLiveUpdates()
        await session.resumeLiveUpdates()
        // The resumed engine runs a pass.
        let status = await session.refresh()
        if case .upToDate = status {} else { Issue.record("expected up to date, got \(status)") }
    }
}
