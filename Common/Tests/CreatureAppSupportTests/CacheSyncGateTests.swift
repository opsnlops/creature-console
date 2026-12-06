import Testing

@testable import CreatureAppSupport

// `#expect` can't evaluate a `mutating` call, so each claim is bound to a local first.
@Suite("CacheSyncGate")
struct CacheSyncGateTests {

    @Test("starts with nothing imported and no refresh running")
    func startsIdle() {
        let gate = CacheSyncGate()
        #expect(gate.phase == .notStarted)
        #expect(gate.isRefreshing == false)
    }

    @Test("the launch import runs exactly once")
    func launchRunsOnce() {
        var gate = CacheSyncGate()
        let first = gate.beginLaunch()
        #expect(first)
        #expect(gate.phase == .launching)

        let secondWhileRunning = gate.beginLaunch()
        #expect(secondWhileRunning == false)

        gate.finishLaunch()
        #expect(gate.phase == .ready)
        let secondAfterFinish = gate.beginLaunch()
        #expect(secondAfterFinish == false)
    }

    @Test("a refresh before launch has begun is skipped")
    func refreshBeforeLaunchIsSkipped() {
        var gate = CacheSyncGate()
        let refresh = gate.beginRefresh()
        #expect(refresh == false)
        #expect(gate.isRefreshing == false)
    }

    @Test("a refresh while the launch import runs is skipped (the duplicate fetch in #319)")
    func refreshDuringLaunchIsSkipped() {
        var gate = CacheSyncGate()
        let launch = gate.beginLaunch()
        #expect(launch)

        let refresh = gate.beginRefresh()
        #expect(refresh == false)
        #expect(gate.isRefreshing == false)
    }

    @Test("a refresh after the launch import finishes runs")
    func refreshAfterLaunchRuns() {
        var gate = CacheSyncGate()
        let launch = gate.beginLaunch()
        #expect(launch)
        gate.finishLaunch()

        let refresh = gate.beginRefresh()
        #expect(refresh)
        #expect(gate.isRefreshing)
    }

    @Test("refreshes don't overlap")
    func refreshesDoNotOverlap() {
        var gate = CacheSyncGate()
        let launch = gate.beginLaunch()
        #expect(launch)
        gate.finishLaunch()

        let first = gate.beginRefresh()
        #expect(first)
        let overlapping = gate.beginRefresh()
        #expect(overlapping == false)

        gate.finishRefresh()
        #expect(gate.isRefreshing == false)
        let next = gate.beginRefresh()
        #expect(next)
    }

    @Test("gates with the same state are equal")
    func equality() {
        var a = CacheSyncGate()
        var b = CacheSyncGate()
        #expect(a == b)

        let aLaunch = a.beginLaunch()
        #expect(aLaunch)
        #expect(a != b)

        let bLaunch = b.beginLaunch()
        #expect(bLaunch)
        #expect(a == b)
    }
}
