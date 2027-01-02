import Foundation
@testable import UsageCore

/// Reading only the changed providers, and the polling loop shared by the opt-in checkers.
final class SlimTests: XCTestCase {
    // MARK: - Which providers a change belongs to

    func testWatchPlanMapsPathsToProviders() {
        let plan = WatchPlan(dirs: ["/a", "/b", "/data"],
                             providersByTrigger: ["/a/logs": ["codex"], "/b": ["claude-code", "grok-code"],
                                                  "/data/probe.json": ["claude-code"]],
                             allEnabledRootsWatched: true)
        XCTAssertEqual(plan.providers(changed: ["/a/logs/x/1.jsonl"]), ["codex"])
        XCTAssertEqual(plan.providers(changed: ["/a/logs"]), ["codex"])
        XCTAssertEqual(plan.providers(changed: ["/b/s.jsonl"]), ["claude-code", "grok-code"])
        XCTAssertEqual(plan.providers(changed: ["/a/logs/1", "/data/probe.json"]), ["codex", "claude-code"])
        XCTAssertEqual(plan.providers(changed: ["/a/logs-old/1"]), [], "a folder that only starts with the same name")
        XCTAssertEqual(plan.providers(changed: ["/data/usage-index.sqlite", "/data/probe.json.tmp"]), [], "our own files")
        XCTAssertEqual(plan.providers(changed: []), [])
    }

    func testRefreshOnlyReadsRequestedProvidersButCountsAll() {
        func adapter(_ id: String) -> MockAdapter {
            var n = 0
            return MockAdapter(id) { state in
                n += 1
                let event = UsageEvent(id: "\(id)-\(n)", providerId: id, timestamp: Date().addingTimeInterval(-1), tokens: TokenBreakdown(input: 10),
                                       sourceKind: "mock")
                return (AdapterRefreshResult(events: [event]), state)
            }
        }
        let a = adapter("codex"), b = adapter("claude-code")
        var settings = CoreSettings()
        settings.enabledProviders = ["codex", "claude-code"]
        let coordinator = UsageCoordinator(dataDir: makeTempDir(), settings: settings, adapters: [a, b])
        func refresh(_ only: Set<String>?) -> RefreshOutcome {
            let done = DispatchSemaphore(value: 0)
            var outcome: RefreshOutcome?
            Task { outcome = await coordinator.refresh(only: only); done.signal() }
            done.wait()
            return outcome!
        }
        XCTAssertEqual(refresh(nil).insertedEvents, 2)
        a.lastSeenState = nil
        b.lastSeenState = nil
        let one = refresh(["codex"])
        XCTAssertEqual(one.insertedEvents, 1)
        XCTAssertNotNil(a.lastSeenState)
        XCTAssertNil(b.lastSeenState, "claude-code was not asked for")
        XCTAssertEqual(one.dashboard.todayTotals.total, 30, "the dashboard still counts every provider")
        XCTAssertEqual(one.dashboard.snapshots.count, 2)
        let none = refresh([])
        XCTAssertEqual(none.insertedEvents, 0)
        XCTAssertFalse(none.skipped)
        XCTAssertNotNil(none.dashboard.lastRefreshAt)
    }

    // MARK: - CheckerLoop (main actor; the harness runs tests on the main thread, so the run loop is turned by hand)

    private func turn(_ seconds: TimeInterval = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func turn(until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { turn(0.01) }
    }

    func testCheckerLoopFetchesOnEnableAndRepeats() {
        MainActor.assumeIsolated {
            var calls: [Bool] = []
            let loop = CheckerLoop(interval: 0.05)
            loop.fetch = { isManual, _ in calls.append(isManual) }
            XCTAssertTrue(loop.setEnabled(true))
            XCTAssertFalse(loop.setEnabled(true), "already on")
            turn(until: { calls.count >= 3 })
            XCTAssertTrue(calls.count >= 3)
            XCTAssertFalse(calls.contains(true), "polling is not a manual refresh")
            XCTAssertTrue(loop.setEnabled(false))
            turn()
            let after = calls.count
            turn(0.2)
            XCTAssertEqual(calls.count, after, "off = no more fetches")
            loop.refreshNow()
            turn()
            XCTAssertEqual(calls.count, after, "a manual refresh does nothing while off")
        }
    }

    func testCheckerLoopRunsOneFetchAtATimeAndDropsLateResults() {
        MainActor.assumeIsolated {
            var running = 0, most = 0, started = 0
            var late: [Bool] = []
            var release = false
            let loop = CheckerLoop(interval: 60)
            loop.fetch = { _, isCurrent in
                started += 1
                running += 1
                most = max(most, running)
                XCTAssertTrue(isCurrent())
                while !release { try? await Task.sleep(nanoseconds: 2_000_000); if Task.isCancelled { break } }
                late.append(isCurrent())
                running -= 1
            }
            loop.setEnabled(true)
            turn(until: { started == 1 })
            loop.refreshNow()
            loop.refreshNow()
            turn()
            XCTAssertEqual(started, 1, "clicks during a fetch are skipped")
            loop.setEnabled(false)
            loop.setEnabled(true)   // must fetch at once although the old fetch has not ended
            turn(until: { started == 2 })
            XCTAssertEqual(started, 2)
            release = true
            turn(until: { late.count == 2 })
            XCTAssertEqual(late.filter { $0 }.count, 1, "only the newest fetch may store its result")
            loop.refreshNow()
            turn(until: { late.count == 3 })
            XCTAssertEqual(late.last, true, "the slot is free again")
            loop.setEnabled(false)
        }
    }

    func testCheckerLoopAccountChangeDropsRunningResult() {
        MainActor.assumeIsolated {
            var release = false
            var result: Bool?
            let loop = CheckerLoop(interval: 60)
            loop.fetch = { _, isCurrent in
                while !release { try? await Task.sleep(nanoseconds: 2_000_000) }
                result = isCurrent()
            }
            loop.setEnabled(true)
            turn()
            loop.accountChanged()
            release = true
            turn(until: { result != nil })
            XCTAssertEqual(result, false)
            loop.setEnabled(false)
        }
    }

    func testCheckerLoopHonoursServerPause() {
        MainActor.assumeIsolated {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let loop = CheckerLoop(interval: 900)
            XCTAssertFalse(loop.isPaused(now: now))
            for (header, seconds) in [(120.0, 120.0), (1e9, 4 * 3600), (0, 900), (-5, 900), (.nan, 900), (.infinity, 900)] {
                loop.pause(retryAfterSeconds: header, now: now)
                XCTAssertTrue(loop.isPaused(now: now.addingTimeInterval(seconds - 1)), "\(header)")
                XCTAssertFalse(loop.isPaused(now: now.addingTimeInterval(seconds)), "\(header)")
            }
            loop.pause(retryAfterSeconds: nil, now: now)
            XCTAssertTrue(loop.isPaused(now: now.addingTimeInterval(899)))

            var calls = 0
            loop.fetch = { _, _ in calls += 1 }
            loop.pause(retryAfterSeconds: 600)
            loop.setEnabled(true)
            loop.refreshNow()
            turn()
            XCTAssertEqual(calls, 0, "neither the loop nor a click may ask before the server allows it")
            loop.accountChanged()
            loop.refreshNow()
            turn(until: { calls == 1 })
            XCTAssertEqual(calls, 1, "the pause belonged to the old account")
            loop.setEnabled(false)
        }
    }
}
