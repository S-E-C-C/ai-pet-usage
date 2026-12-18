import Foundation
@testable import UsageCore

/// Grok stamps each limit reading with the refresh time, so an unchanged billing line is re-read
/// with a newer `observedAt` on every refresh. That re-read must not change limits state, bump the
/// reconcile generation, or rewrite `limits-state.json` / `scan-state.json`.
final class GrokIdleRefreshTests: XCTestCase {
    private let reset = date("2099-01-01T00:00:00.123Z")

    private func reading(_ percent: Double, observed: Date, source: Date?, reset: Date? = nil) -> RateLimitReading {
        RateLimitReading(providerId: "grok-code", observedAt: observed, primary: nil,
                         secondary: RateLimitWindowReading(usedPercent: percent, windowMinutes: 10_080,
                                                           resetsAt: reset ?? self.reset, sourceObservedAt: source))
    }

    private func persisted(_ url: URL) -> LimitEngine.PersistedProvider {
        try! AtomicJSON.decoder().decode([String: LimitEngine.PersistedProvider].self,
                                         from: Data(contentsOf: url))["grok-code"]!
    }

    private func runRefresh(_ c: UsageCoordinator) -> RefreshOutcome {
        let sem = DispatchSemaphore(value: 0)
        var out: RefreshOutcome?
        Task { out = await c.refresh(); sem.signal() }
        sem.wait()
        return out!
    }

    private func fileIdentity(_ url: URL) -> (inode: Int, bytes: Data) {
        let attrs = try! FileManager.default.attributesOfItem(atPath: url.path)
        return ((attrs[.systemFileNumber] as! NSNumber).intValue, try! Data(contentsOf: url))
    }

    func testIdenticalReReadIsUnchangedAndWritesNothing() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        // Real billing lines carry milliseconds; limits-state.json stores whole seconds and each refresh reloads it.
        let s1 = date("2026-12-07T10:00:00.650Z"), r1 = date("2026-12-07T11:00:00.250Z"), r2 = date("2026-12-07T11:05:00.750Z")
        guard case .committed = e.ingest(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(),
                                         now: r1, reconcilingProvider: "grok-code") else {
            XCTAssertTrue(false, "first reading must commit"); return
        }
        let before = fileIdentity(url)
        let e2 = LimitEngine(stateURL: url)   // production reloads limits-state.json at the start of every refresh
        let gen = e2.reconcileGeneration(for: "grok-code")
        let result = e2.ingest(readings: [reading(28, observed: r2, source: s1)], settings: CoreSettings(),
                              now: r2, reconcilingProvider: "grok-code")
        guard case .unchanged = result else { XCTAssertTrue(false, "identical re-read must be .unchanged, got \(result)"); return }
        XCTAssertEqual(e2.reconcileGeneration(for: "grok-code"), gen)
        // A freshly loaded engine makes one durable no-op confirm save (I1); content must not change.
        let confirmed = fileIdentity(url)
        XCTAssertEqual(confirmed.bytes, before.bytes)
        // From then on an identical re-read writes nothing at all.
        let r3 = date("2026-12-07T11:10:00.900Z")
        let again = e2.ingest(readings: [reading(28, observed: r3, source: s1)], settings: CoreSettings(),
                              now: r3, reconcilingProvider: "grok-code")
        guard case .unchanged = again else { XCTAssertTrue(false, "second re-read must be .unchanged, got \(again)"); return }
        XCTAssertEqual(e2.reconcileGeneration(for: "grok-code"), gen)
        let after = fileIdentity(url)
        XCTAssertEqual(after.inode, confirmed.inode)
        XCTAssertEqual(after.bytes, before.bytes)
        XCTAssertTrue(abs(persisted(url).secondary!.observedAt.timeIntervalSince(r1)) < 1)
    }

    /// Guard: an incumbent re-read (same source line) must still cancel a pending window-change candidate.
    func testIncumbentReReadStillCancelsPendingWindow() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        let s1 = date("2026-12-07T10:00:00Z"), s2 = date("2026-12-07T10:30:00Z")
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z"), r3 = date("2026-12-07T11:10:00Z")
        _ = e.ingestTransitions(readings: [reading(50, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(0, observed: r2, source: s2, reset: date("2099-02-01T00:00:00Z"))],
                                settings: CoreSettings(), now: r2)
        XCTAssertNotNil(persisted(url).secondary!.pending, "jitter reading must open a candidate")
        _ = e.ingestTransitions(readings: [reading(50, observed: r3, source: s1)], settings: CoreSettings(), now: r3)
        XCTAssertNil(persisted(url).secondary!.pending)
        XCTAssertEqual(persisted(url).secondary!.percent, 50, accuracy: 0.001)
        XCTAssertEqual(persisted(url).secondary!.observedAt, r3, "with a candidate pending the re-read folds as before")
    }

    /// Guard: an incumbent re-read must still cancel a pending decrease (it proves the old value is current).
    func testIncumbentReReadStillCancelsPendingDecrease() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        let s1 = date("2026-12-07T10:00:00Z"), s2 = date("2026-12-07T10:30:00Z")
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z"), r3 = date("2026-12-07T11:10:00Z")
        _ = e.ingestTransitions(readings: [reading(60, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(40, observed: r2, source: s2)], settings: CoreSettings(), now: r2)
        XCTAssertNotNil(persisted(url).secondary!.pendingDecrease, "lower reading must open a decrease candidate")
        _ = e.ingestTransitions(readings: [reading(60, observed: r3, source: s1)], settings: CoreSettings(), now: r3)
        XCTAssertNil(persisted(url).secondary!.pendingDecrease)
    }

    /// Accepted trade-off (owner, 2026-12-19): an idle re-read keeps the stored `observedAt` at the last real
    /// reading, so a later-delivered reading stamped between that time and the skipped refresh now passes every
    /// stored-`observedAt` gate in `fold` (same window, new window, nil rollover) instead of being inert.
    /// Grok stamps readings with the refresh wall clock, so this needs the clock to step backwards; the old
    /// behaviour would then have ignored a genuinely new billing line.
    func testReadingStampedBeforeSkippedRefreshNowApplies() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        let s1 = date("2026-12-07T10:00:00Z"), s2 = date("2026-12-07T11:02:00Z")
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z"), r3 = date("2026-12-07T11:03:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: s1)], settings: CoreSettings(), now: r2)
        let idle = persisted(url).secondary!
        XCTAssertEqual(idle.observedAt, r1, "the idle re-read keeps the stored watermark")
        XCTAssertEqual(idle.history.count, 1, "the idle re-read appends no history sample")
        XCTAssertEqual(idle.history.last!.percent, idle.percent, accuracy: 0.001)
        _ = e.ingestTransitions(readings: [reading(31, observed: r3, source: s2)], settings: CoreSettings(), now: r3)
        XCTAssertEqual(persisted(url).secondary!.percent, 31, accuracy: 0.001, "stamped after the stored watermark, so it applies")
        XCTAssertEqual(persisted(url).secondary!.observedAt, r3)
    }

    /// The stale warning compares the latest ledger event with `primary?.observedAt`; Grok has no primary
    /// window, so a frozen secondary `observedAt` cannot raise it. `lastReadingAt` (CLI "last data", diagnostic
    /// data age) now reports the last billing-line change instead of the last refresh.
    func testIdleReReadKeepsWarningOkWhileGrokIsInUse() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        let s1 = date("2026-12-07T10:00:00Z"), r1 = date("2026-12-07T11:00:00Z"), now = date("2026-12-07T14:00:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        for minutes in stride(from: 5, through: 180, by: 5) {
            let t = r1.addingTimeInterval(Double(minutes) * 60)
            _ = e.ingestTransitions(readings: [reading(28, observed: t, source: s1)], settings: CoreSettings(), now: t)
        }
        let ledger = UsageLedger(fileURL: nil)
        XCTAssertEqual(ledger.append([UsageEvent(id: "g1", providerId: "grok-code", timestamp: now,
                                                 tokens: TokenBreakdown(input: 10), sourceKind: "grok")]), 1)
        let state = e.limitState(providerId: "grok-code", ledger: ledger, settings: CoreSettings(), now: now)
        XCTAssertEqual(state.warning, .ok, "three hours of active use on an unchanged billing line is not stale")
        XCTAssertEqual(state.lastReadingAt, r1)
        XCTAssertEqual(state.weekly.observedAt, s1)
        XCTAssertEqual(state.weekly.usedPercent ?? -1, 28, accuracy: 0.001)
    }

    /// Guard: without a source time the display age falls back to `observedAt`, so it must keep advancing.
    func testReReadWithoutSourceTimeStillAdvances() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: nil)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: nil)], settings: CoreSettings(), now: r2)
        XCTAssertEqual(persisted(url).secondary!.observedAt, r2)
    }

    /// Guard: a changed value carried with the same source time is still folded.
    func testSameSourceDifferentValueStillFolds() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        let s1 = date("2026-12-07T10:00:00Z"), r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(31, observed: r2, source: s1)], settings: CoreSettings(), now: r2)
        XCTAssertEqual(persisted(url).secondary!.percent, 31, accuracy: 0.001)
        XCTAssertEqual(persisted(url).secondary!.observedAt, r2)
    }

    /// Times within one second but in different stored seconds are different observations and must fold.
    func testCrossSecondSourceOrResetStillFolds() {
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z")
        do {
            let url = makeTempDir().appendingPathComponent("limits.json")
            let e = LimitEngine(stateURL: url)
            _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: date("2026-12-07T10:00:00.900Z"))], settings: CoreSettings(), now: r1)
            _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: date("2026-12-07T10:00:01.100Z"))], settings: CoreSettings(), now: r2)
            XCTAssertEqual(persisted(url).secondary!.observedAt, r2, "source in a later second is a new line")
        }
        do {
            let url = makeTempDir().appendingPathComponent("limits.json")
            let e = LimitEngine(stateURL: url), s1 = date("2026-12-07T10:00:00Z")
            _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1, reset: date("2099-01-01T00:00:00.900Z"))], settings: CoreSettings(), now: r1)
            _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: s1, reset: date("2099-01-01T00:00:01.100Z"))], settings: CoreSettings(), now: r2)
            XCTAssertEqual(persisted(url).secondary!.resetsAt, date("2099-01-01T00:00:01Z"), "reset in a later second must be stored")
        }
    }

    /// Guard: reset drift inside the same window (1-120 s) and a changed window length are still stored.
    func testResetDriftAndWindowLengthStillFold() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        let s1 = date("2026-12-07T10:00:00Z"), r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z"), r3 = date("2026-12-07T11:10:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        let drifted = reset.addingTimeInterval(30)
        _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: s1, reset: drifted)], settings: CoreSettings(), now: r2)
        XCTAssertEqual(persisted(url).secondary!.resetsAt, date("2099-01-01T00:00:30Z"))
        let longer = RateLimitReading(providerId: "grok-code", observedAt: r3, primary: nil,
                                      secondary: RateLimitWindowReading(usedPercent: 28, windowMinutes: 43_200,
                                                                        resetsAt: drifted, sourceObservedAt: s1))
        _ = e.ingestTransitions(readings: [longer], settings: CoreSettings(), now: r3)
        XCTAssertEqual(persisted(url).secondary!.windowMinutes, 43_200)
    }

    /// Guard: a full reindex of the identical line still takes the full path.
    func testFullReindexOfIdenticalLineStillFolds() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        let s1 = date("2026-12-07T10:00:00Z"), r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: s1)], settings: CoreSettings(), fullReindex: true, now: r2)
        XCTAssertEqual(persisted(url).secondary!.observedAt, r2)
    }

    /// Expiry: the same line re-read after its reset, then a new-window line, gives one reset and no duplicate.
    func testReReadAcrossExpiryThenNewWindow() {
        let url = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: url)
        let t = date("2026-12-07T12:00:00Z"), s1 = date("2026-12-07T10:00:00Z")
        _ = e.ingestTransitions(readings: [reading(60, observed: t.addingTimeInterval(-600), source: s1, reset: t)], settings: CoreSettings(), now: t.addingTimeInterval(-600))
        let swept = e.sweepExpiredWindows(now: t.addingTimeInterval(60))
        XCTAssertEqual(swept.count, 1, "expiry sweep announces the reset once")
        let reRead = e.ingestTransitions(readings: [reading(60, observed: t.addingTimeInterval(120), source: s1, reset: t)], settings: CoreSettings(), now: t.addingTimeInterval(120))
        XCTAssertTrue(reRead.isEmpty)
        XCTAssertTrue(persisted(url).secondary!.expiryHandled)
        XCTAssertEqual(persisted(url).secondary!.observedAt, t.addingTimeInterval(-600), "the idle skip is taken after expiry too")
        let next = e.ingestTransitions(readings: [reading(5, observed: t.addingTimeInterval(180), source: t.addingTimeInterval(170),
                                                          reset: t.addingTimeInterval(7 * 86_400))], settings: CoreSettings(), now: t.addingTimeInterval(180))
        XCTAssertTrue(next.isEmpty, "no duplicate reset after the sweep")
        XCTAssertEqual(persisted(url).secondary!.percent, 5, accuracy: 0.001)
        XCTAssertEqual(persisted(url).secondary!.resetsAt, t.addingTimeInterval(7 * 86_400))
    }

    /// End to end: idle refreshes leave both state files untouched; a new billing line still lands.
    func testIdleCoordinatorRefreshRewritesNoStateFiles() {
        let base = makeTempDir()
        let dataDir = base.appendingPathComponent("data"), root = base.appendingPathComponent("sessions")
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let log = base.appendingPathComponent("unified.jsonl")
        let msFormatter = ISO8601DateFormatter()
        msFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func line(_ percent: Int, _ ts: Date) -> String {
            #"{"ts": "\#(msFormatter.string(from: ts))", "ctx": {"config": {"creditUsagePercent": \#(percent), "billingPeriodEnd": "2099-01-01T00:00:00.123Z"}}}"#
        }
        try! (line(28, Date().addingTimeInterval(-3600.35)) + "\n").data(using: .utf8)!.write(to: log)
        let coord = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(enabledProviders: ["grok-code"]),
                                     adapters: [GrokCodeAdapter(roots: [root], billingLogFiles: [log])])
        let limitsURL = dataDir.appendingPathComponent("limits-state.json")
        let scanURL = dataDir.appendingPathComponent("scan-state.json")
        _ = runRefresh(coord)
        _ = runRefresh(coord)
        let limitsBefore = fileIdentity(limitsURL), scanBefore = fileIdentity(scanURL)
        for _ in 0..<2 {
            let o = runRefresh(coord)
            XCTAssertFalse(o.skipped)
        }
        XCTAssertEqual(fileIdentity(limitsURL).inode, limitsBefore.inode, "idle refresh rewrote limits-state.json")
        XCTAssertEqual(fileIdentity(limitsURL).bytes, limitsBefore.bytes)
        XCTAssertEqual(fileIdentity(scanURL).inode, scanBefore.inode, "idle refresh rewrote scan-state.json")
        XCTAssertEqual(fileIdentity(scanURL).bytes, scanBefore.bytes)

        let handle = try! FileHandle(forWritingTo: log)
        handle.seekToEndOfFile()
        handle.write((line(41, Date().addingTimeInterval(-60.35)) + "\n").data(using: .utf8)!)
        try! handle.close()
        let o = runRefresh(coord)
        XCTAssertTrue(fileIdentity(limitsURL).bytes != limitsBefore.bytes, "new billing line was not committed")
        let grok = o.dashboard.limitStates.first { $0.providerId == "grok-code" }
        XCTAssertEqual(grok?.weekly.usedPercent ?? -1, 41, accuracy: 0.001)
    }
}
