import Foundation
@testable import UsageCore

final class AntigravityQuotaThrottleTests: XCTestCase {
    private let t0 = date("2026-12-07T00:00:00Z")

    private func snapshot() -> AntigravityQuotaSnapshot {
        AntigravityQuotaSnapshot(fetchedAt: t0, groups: [
            AntigravityQuotaGroup(name: "Gemini Models", buckets: [
                AntigravityQuotaBucket(id: "five", label: "Five Hour", windowMinutes: 300,
                                       usedPercent: 10, remainingPercent: 90,
                                       resetsAt: t0.addingTimeInterval(3600)),
                AntigravityQuotaBucket(id: "week", label: "Weekly", windowMinutes: 10_080,
                                       usedPercent: 20, remainingPercent: 80,
                                       resetsAt: t0.addingTimeInterval(86_400))])])
    }

    private func adapter(now: @escaping () -> Date,
                         fetcher: @escaping () -> AntigravityQuotaSnapshot?) -> AgyAdapter {
        AgyAdapter(brainRoots: [], conversationMetadataURLs: [], enableOfficialQuotaFetch: true,
                   now: now, quotaFetcher: fetcher)
    }

    func testFirstRefreshFetchesSnapshotAndReading() throws {
        let now = t0
        var calls = 0
        let a = adapter(now: { now }, fetcher: { calls += 1; return self.snapshot() })
        let (result, _) = try a.refreshUsage(state: ScanState())
        XCTAssertEqual(calls, 1)
        XCTAssertNotNil(result.antigravityQuota)
        XCTAssertEqual(result.rateLimits.count, 1)
    }

    func testSecondRefreshAt299SecondsSkipsAndReturnsNoObservation() throws {
        var now = t0
        var calls = 0
        let a = adapter(now: { now }, fetcher: { calls += 1; return self.snapshot() })
        _ = try a.refreshUsage(state: ScanState())
        now = t0.addingTimeInterval(299)
        let (result, _) = try a.refreshUsage(state: ScanState())
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(result.rateLimits.isEmpty)
        XCTAssertNil(result.antigravityQuota)
    }

    func testRefreshAtExactly300SecondsFetches() throws {
        var now = t0
        var calls = 0
        let a = adapter(now: { now }, fetcher: { calls += 1; return self.snapshot() })
        _ = try a.refreshUsage(state: ScanState())
        now = t0.addingTimeInterval(300)
        _ = try a.refreshUsage(state: ScanState())
        XCTAssertEqual(calls, 2)
    }

    func testNilFetchStillConsumesSlotUntil300Seconds() throws {
        var now = t0
        var calls = 0
        let a = adapter(now: { now }, fetcher: { calls += 1; return nil })
        _ = try a.refreshUsage(state: ScanState())
        now = t0.addingTimeInterval(10)
        _ = try a.refreshUsage(state: ScanState())
        now = t0.addingTimeInterval(300)
        _ = try a.refreshUsage(state: ScanState())
        XCTAssertEqual(calls, 2)
    }

    func testClockMovingBackwardsFetches() throws {
        var now = t0
        var calls = 0
        let a = adapter(now: { now }, fetcher: { calls += 1; return nil })
        _ = try a.refreshUsage(state: ScanState())
        now = t0.addingTimeInterval(-60)
        _ = try a.refreshUsage(state: ScanState())
        XCTAssertEqual(calls, 2)
    }

    func testDisabledAdapterNeverFetchesAcrossTimes() throws {
        var now = t0
        var calls = 0
        let a = AgyAdapter(brainRoots: [], conversationMetadataURLs: [], enableOfficialQuotaFetch: false,
                           now: { now }, quotaFetcher: { calls += 1; return self.snapshot() })
        _ = try a.refreshUsage(state: ScanState())
        now = t0.addingTimeInterval(10_000)
        _ = try a.refreshUsage(state: ScanState())
        XCTAssertEqual(calls, 0)
    }

    func testStructCopySharesThrottle() throws {
        var now = t0
        var calls = 0
        let a = adapter(now: { now }, fetcher: { calls += 1; return nil })
        let b = a
        _ = try a.refreshUsage(state: ScanState())
        now = t0.addingTimeInterval(1)
        _ = try b.refreshUsage(state: ScanState())
        XCTAssertEqual(calls, 1)
    }

    func testNewAdapterFetchesImmediately() throws {
        var now = t0
        var calls = 0
        let a = adapter(now: { now }, fetcher: { calls += 1; return nil })
        _ = try a.refreshUsage(state: ScanState())
        now = t0.addingTimeInterval(1)
        let b = adapter(now: { now }, fetcher: { calls += 1; return nil })
        _ = try b.refreshUsage(state: ScanState())
        XCTAssertEqual(calls, 2)
    }

    func testConcurrentRefreshesClaimOnlyOneSlot() throws {
        let lock = NSLock()
        var calls = 0
        let a = adapter(now: { self.t0 }, fetcher: {
            lock.lock(); calls += 1; lock.unlock()
            Thread.sleep(forTimeInterval: 0.3)
            return nil
        })
        let group = DispatchGroup()
        for _ in 0..<2 {
            group.enter()
            DispatchQueue.global().async {
                _ = try? a.refreshUsage(state: ScanState())
                group.leave()
            }
        }
        group.wait()
        XCTAssertEqual(calls, 1)
    }

    func testThrottleNormalizesNaNAndNegativeIntervals() {
        var now = t0
        let nan = QuotaFetchThrottle(minInterval: .nan, now: { now })
        XCTAssertTrue(nan.claim())
        now = t0.addingTimeInterval(299)
        XCTAssertFalse(nan.claim())
        let negative = QuotaFetchThrottle(minInterval: -1, now: { now })
        XCTAssertTrue(negative.claim())
        XCTAssertTrue(negative.claim())
    }

    func testTranscriptEventsRemainOnThrottledRefresh() throws {
        let root = makeTempDir().appendingPathComponent("brain")
        let transcript = root.appendingPathComponent("id/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = #"{"step_index":1,"created_at":"2026-12-07T00:00:00Z","input_tokens":1,"output_tokens":1,"model":"m"}"#
        try (line + "\n").write(to: transcript, atomically: true, encoding: .utf8)
        var now = t0
        var calls = 0
        let a = AgyAdapter(brainRoots: [root], conversationMetadataURLs: [], enableOfficialQuotaFetch: true,
                           now: { now }, quotaFetcher: { calls += 1; return nil })
        let (_, state) = try a.refreshUsage(state: ScanState())
        let secondLine = #"{"step_index":2,"created_at":"2026-12-07T00:00:01Z","input_tokens":1,"output_tokens":1,"model":"m"}"#
        // Append on the same file. An atomic rewrite is a new inode and is read from byte 0.
        let handle = try FileHandle(forWritingTo: transcript)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((secondLine + "\n").utf8))
        try handle.close()
        now = t0.addingTimeInterval(1)
        let (result, _) = try a.refreshUsage(state: state)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result.events.count, 1)
        XCTAssertTrue(result.rateLimits.isEmpty)
        XCTAssertNil(result.antigravityQuota)
    }

    func testCoordinatorPreservesDashboardQuotaAcrossThrottledRefreshes() throws {
        var calls = 0
        let brain = makeTempDir().appendingPathComponent("brain")
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        let a = AgyAdapter(brainRoots: [brain], conversationMetadataURLs: [], enableOfficialQuotaFetch: true,
                           now: { self.t0 }, quotaFetcher: { calls += 1; return self.snapshot() })
        let coordinator = UsageCoordinator(dataDir: makeTempDir(),
                                           settings: CoreSettings(enabledProviders: ["antigravity"]),
                                           adapters: [a])
        let sem = DispatchSemaphore(value: 0)
        var dashboard: DashboardState?
        Task {
            _ = await coordinator.refresh()
            _ = await coordinator.refresh()
            dashboard = await coordinator.dashboard()
            sem.signal()
        }
        sem.wait()
        XCTAssertEqual(calls, 1)
        XCTAssertNotNil(dashboard?.antigravityQuota)
    }
}
