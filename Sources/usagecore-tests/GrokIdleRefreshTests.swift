import Foundation
@testable import UsageCore

/// Grok stamps each limit reading with the refresh time, so an unchanged billing line is re-read
/// with a newer `observedAt` on every refresh. That re-read must not change limits state, or write
/// the limits or the scan marks.
final class GrokIdleRefreshTests: XCTestCase {
    private let reset = date("2099-01-01T00:00:00.123Z")

    private func reading(_ percent: Double, observed: Date, source: Date?, reset: Date? = nil) -> RateLimitReading {
        RateLimitReading(providerId: "grok-code", observedAt: observed, primary: nil,
                         secondary: RateLimitWindowReading(usedPercent: percent, windowMinutes: 10_080,
                                                           resetsAt: reset ?? self.reset, sourceObservedAt: source))
    }

    private func persisted(_ dir: URL) -> LimitEngine.PersistedProvider { storedLimits(dir)["grok-code"]! }

    private func runRefresh(_ c: UsageCoordinator) -> RefreshOutcome {
        let sem = DispatchSemaphore(value: 0)
        var out: RefreshOutcome?
        Task { out = await c.refresh(); sem.signal() }
        sem.wait()
        return out!
    }

    func testIdenticalReReadIsUnchangedAndWritesNothing() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        // Real billing lines carry milliseconds; the database stores whole seconds and each refresh reads it again.
        let s1 = date("2026-12-07T10:00:00.650Z"), r1 = date("2026-12-07T11:00:00.250Z"), r2 = date("2026-12-07T11:05:00.750Z")
        guard case .committed = e.ingest(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(),
                                         now: r1) else {
            XCTAssertTrue(false, "first reading must commit"); return
        }
        let observer = openLedger(dir), revision = observer.revision
        let e2 = LimitEngine(dataDir: dir)   // production reads the limits again at the start of every refresh
        let result = e2.ingest(readings: [reading(28, observed: r2, source: s1)], settings: CoreSettings(),
                              now: r2)
        guard case .unchanged = result else { XCTAssertTrue(false, "identical re-read must be .unchanged, got \(result)"); return }
        let r3 = date("2026-12-07T11:10:00.900Z")
        let again = e2.ingest(readings: [reading(28, observed: r3, source: s1)], settings: CoreSettings(),
                              now: r3)
        guard case .unchanged = again else { XCTAssertTrue(false, "second re-read must be .unchanged, got \(again)"); return }
        XCTAssertEqual(observer.revision, revision, "an identical re-read writes nothing")
        XCTAssertTrue(abs(persisted(dir).secondary!.observedAt.timeIntervalSince(r1)) < 1)
    }

    /// Guard: an incumbent re-read (same source line) must still cancel a pending window-change candidate.
    func testIncumbentReReadStillCancelsPendingWindow() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        let s1 = date("2026-12-07T10:00:00Z"), s2 = date("2026-12-07T10:30:00Z")
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z"), r3 = date("2026-12-07T11:10:00Z")
        _ = e.ingestTransitions(readings: [reading(50, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(0, observed: r2, source: s2, reset: date("2099-02-01T00:00:00Z"))],
                                settings: CoreSettings(), now: r2)
        XCTAssertNotNil(persisted(dir).secondary!.pending, "jitter reading must open a candidate")
        _ = e.ingestTransitions(readings: [reading(50, observed: r3, source: s1)], settings: CoreSettings(), now: r3)
        XCTAssertNil(persisted(dir).secondary!.pending)
        XCTAssertEqual(persisted(dir).secondary!.percent, 50, accuracy: 0.001)
        XCTAssertEqual(persisted(dir).secondary!.observedAt, r3, "with a candidate pending the re-read folds as before")
    }

    /// Guard: an incumbent re-read must still cancel a pending decrease (it proves the old value is current).
    func testIncumbentReReadStillCancelsPendingDecrease() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        let s1 = date("2026-12-07T10:00:00Z"), s2 = date("2026-12-07T10:30:00Z")
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z"), r3 = date("2026-12-07T11:10:00Z")
        _ = e.ingestTransitions(readings: [reading(60, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(40, observed: r2, source: s2)], settings: CoreSettings(), now: r2)
        XCTAssertNotNil(persisted(dir).secondary!.pendingDecrease, "lower reading must open a decrease candidate")
        _ = e.ingestTransitions(readings: [reading(60, observed: r3, source: s1)], settings: CoreSettings(), now: r3)
        XCTAssertNil(persisted(dir).secondary!.pendingDecrease)
    }

    /// Accepted trade-off (owner, 2026-12-19): an idle re-read keeps the stored `observedAt` at the last real
    /// reading, so a later-delivered reading stamped between that time and the skipped refresh now passes every
    /// stored-`observedAt` gate in `fold` (same window, new window, nil rollover) instead of being inert.
    /// Grok stamps readings with the refresh wall clock, so this needs the clock to step backwards; the old
    /// behaviour would then have ignored a genuinely new billing line.
    func testReadingStampedBeforeSkippedRefreshNowApplies() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        let s1 = date("2026-12-07T10:00:00Z"), s2 = date("2026-12-07T11:02:00Z")
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z"), r3 = date("2026-12-07T11:03:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: s1)], settings: CoreSettings(), now: r2)
        let idle = persisted(dir).secondary!
        XCTAssertEqual(idle.observedAt, r1, "the idle re-read keeps the stored watermark")
        XCTAssertEqual(idle.history.count, 1, "the idle re-read appends no history sample")
        XCTAssertEqual(idle.history.last!.percent, idle.percent, accuracy: 0.001)
        _ = e.ingestTransitions(readings: [reading(31, observed: r3, source: s2)], settings: CoreSettings(), now: r3)
        XCTAssertEqual(persisted(dir).secondary!.percent, 31, accuracy: 0.001, "stamped after the stored watermark, so it applies")
        XCTAssertEqual(persisted(dir).secondary!.observedAt, r3)
    }

    /// The stale warning compares the latest ledger event with `primary?.observedAt`; Grok has no primary
    /// window, so a frozen secondary `observedAt` cannot raise it. `lastReadingAt` (CLI "last data", diagnostic
    /// data age) now reports the last billing-line change instead of the last refresh.
    func testIdleReReadKeepsWarningOkWhileGrokIsInUse() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        let s1 = date("2026-12-07T10:00:00Z"), r1 = date("2026-12-07T11:00:00Z"), now = date("2026-12-07T14:00:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        for minutes in stride(from: 5, through: 180, by: 5) {
            let t = r1.addingTimeInterval(Double(minutes) * 60)
            _ = e.ingestTransitions(readings: [reading(28, observed: t, source: s1)], settings: CoreSettings(), now: t)
        }
        let ledger = UsageLedger(fileURL: nil)
        XCTAssertEqual(ledger.add([UsageEvent(id: "g1", providerId: "grok-code", timestamp: now,
                                                 tokens: TokenBreakdown(input: 10), sourceKind: "grok")]), 1)
        let state = e.limitState(providerId: "grok-code", ledger: ledger, settings: CoreSettings(), now: now)
        XCTAssertEqual(state.warning, .ok, "three hours of active use on an unchanged billing line is not stale")
        XCTAssertEqual(state.lastReadingAt, r1)
        XCTAssertEqual(state.weekly.observedAt, s1)
        XCTAssertEqual(state.weekly.usedPercent ?? -1, 28, accuracy: 0.001)
    }

    /// Guard: without a source time the display age falls back to `observedAt`, so it must keep advancing.
    func testReReadWithoutSourceTimeStillAdvances() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: nil)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: nil)], settings: CoreSettings(), now: r2)
        XCTAssertEqual(persisted(dir).secondary!.observedAt, r2)
    }

    /// Guard: a changed value carried with the same source time is still folded.
    func testSameSourceDifferentValueStillFolds() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        let s1 = date("2026-12-07T10:00:00Z"), r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(31, observed: r2, source: s1)], settings: CoreSettings(), now: r2)
        XCTAssertEqual(persisted(dir).secondary!.percent, 31, accuracy: 0.001)
        XCTAssertEqual(persisted(dir).secondary!.observedAt, r2)
    }

    /// Times within one second but in different stored seconds are different observations and must fold.
    func testCrossSecondSourceOrResetStillFolds() {
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z")
        do {
            let dir = makeTempDir()
            let e = LimitEngine(dataDir: dir)
            _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: date("2026-12-07T10:00:00.900Z"))], settings: CoreSettings(), now: r1)
            _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: date("2026-12-07T10:00:01.100Z"))], settings: CoreSettings(), now: r2)
            XCTAssertEqual(persisted(dir).secondary!.observedAt, r2, "source in a later second is a new line")
        }
        do {
            let dir = makeTempDir()
            let e = LimitEngine(dataDir: dir), s1 = date("2026-12-07T10:00:00Z")
            _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1, reset: date("2099-01-01T00:00:00.900Z"))], settings: CoreSettings(), now: r1)
            _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: s1, reset: date("2099-01-01T00:00:01.100Z"))], settings: CoreSettings(), now: r2)
            XCTAssertEqual(persisted(dir).secondary!.resetsAt, date("2099-01-01T00:00:01Z"), "reset in a later second must be stored")
        }
    }

    /// Guard: reset drift inside the same window (1-120 s) and a changed window length are still stored.
    func testResetDriftAndWindowLengthStillFold() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        let s1 = date("2026-12-07T10:00:00Z"), r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z"), r3 = date("2026-12-07T11:10:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        let drifted = reset.addingTimeInterval(30)
        _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: s1, reset: drifted)], settings: CoreSettings(), now: r2)
        XCTAssertEqual(persisted(dir).secondary!.resetsAt, date("2099-01-01T00:00:30Z"))
        let longer = RateLimitReading(providerId: "grok-code", observedAt: r3, primary: nil,
                                      secondary: RateLimitWindowReading(usedPercent: 28, windowMinutes: 43_200,
                                                                        resetsAt: drifted, sourceObservedAt: s1))
        _ = e.ingestTransitions(readings: [longer], settings: CoreSettings(), now: r3)
        XCTAssertEqual(persisted(dir).secondary!.windowMinutes, 43_200)
    }

    /// Guard: first contact skips the idle shortcut.
    func testFirstContactOfIdenticalLineStillFolds() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        let s1 = date("2026-12-07T10:00:00Z"), r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:05:00Z")
        _ = e.ingestTransitions(readings: [reading(28, observed: r1, source: s1)], settings: CoreSettings(), now: r1)
        _ = e.ingestTransitions(readings: [reading(28, observed: r2, source: s1)], settings: CoreSettings(), firstContact: true, now: r2)
        XCTAssertEqual(persisted(dir).secondary!.observedAt, r2)
    }

    /// Expiry: the same line re-read after its reset, then a new-window line, gives one reset and no duplicate.
    func testReReadAcrossExpiryThenNewWindow() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        let t = date("2026-12-07T12:00:00Z"), s1 = date("2026-12-07T10:00:00Z")
        _ = e.ingestTransitions(readings: [reading(60, observed: t.addingTimeInterval(-600), source: s1, reset: t)], settings: CoreSettings(), now: t.addingTimeInterval(-600))
        let swept = e.sweepExpiredWindows(now: t.addingTimeInterval(60))
        XCTAssertEqual(swept.count, 1, "expiry sweep announces the reset once")
        let reRead = e.ingestTransitions(readings: [reading(60, observed: t.addingTimeInterval(120), source: s1, reset: t)], settings: CoreSettings(), now: t.addingTimeInterval(120))
        XCTAssertTrue(reRead.isEmpty)
        XCTAssertTrue(persisted(dir).secondary!.expiryHandled)
        XCTAssertEqual(persisted(dir).secondary!.observedAt, t.addingTimeInterval(-600), "the idle skip is taken after expiry too")
        let next = e.ingestTransitions(readings: [reading(5, observed: t.addingTimeInterval(180), source: t.addingTimeInterval(170),
                                                          reset: t.addingTimeInterval(7 * 86_400))], settings: CoreSettings(), now: t.addingTimeInterval(180))
        XCTAssertTrue(next.isEmpty, "no duplicate reset after the sweep")
        XCTAssertEqual(persisted(dir).secondary!.percent, 5, accuracy: 0.001)
        XCTAssertEqual(persisted(dir).secondary!.resetsAt, t.addingTimeInterval(7 * 86_400))
    }

    /// End to end: idle refreshes write nothing; a new billing line still lands.
    func testIdleCoordinatorRefreshRewritesNoStateFiles() {
        let base = makeTempDir()
        let dataDir = base.appendingPathComponent("data"), root = base.appendingPathComponent("sessions")
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let log = base.appendingPathComponent("unified.jsonl")
        let msFormatter = ISO8601DateFormatter()
        msFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        // A real weekly reset is days away; the reader rejects one more than 400 days out.
        let periodEnd = msFormatter.string(from: Date().addingTimeInterval(3 * 86_400 + 0.123))
        func line(_ percent: Int, _ ts: Date) -> String {
            #"{"ts": "\#(msFormatter.string(from: ts))", "ctx": {"config": {"creditUsagePercent": \#(percent), "billingPeriodEnd": "\#(periodEnd)"}}}"#
        }
        try! (line(28, Date().addingTimeInterval(-3600.35)) + "\n").data(using: .utf8)!.write(to: log)
        let coord = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(enabledProviders: ["grok-code"]),
                                     adapters: [GrokCodeAdapter(roots: [root], billingLogFiles: [log])])
        _ = runRefresh(coord)
        _ = runRefresh(coord)
        let observer = openLedger(dataDir), revision = observer.revision
        for _ in 0..<2 {
            let o = runRefresh(coord)
            XCTAssertFalse(o.skipped)
        }
        XCTAssertEqual(observer.revision, revision, "idle refresh wrote to the database")

        let handle = try! FileHandle(forWritingTo: log)
        handle.seekToEndOfFile()
        handle.write((line(41, Date().addingTimeInterval(-60.35)) + "\n").data(using: .utf8)!)
        try! handle.close()
        let o = runRefresh(coord)
        XCTAssertEqual(persisted(dataDir).secondary!.percent, 41, accuracy: 0.001)
        let grok = o.dashboard.limitStates.first { $0.providerId == "grok-code" }
        XCTAssertEqual(grok?.weekly.usedPercent ?? -1, 41, accuracy: 0.001)
    }

    /// A 5h % an older build stored for Grok reaches neither the dashboard nor the CLI JSON; the weekly % stays.
    func testStoredGrokFiveHourPercentIsBlankedForEverySurface() {
        let base = makeTempDir()
        let dataDir = base.appendingPathComponent("data"), root = base.appendingPathComponent("sessions")
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let now = Date(), seen = now.addingTimeInterval(-60)
        let seed = RateLimitReading(providerId: "grok-code", observedAt: seen,
                                    primary: RateLimitWindowReading(usedPercent: 18, windowMinutes: 300,
                                                                    resetsAt: now.addingTimeInterval(3600), sourceObservedAt: seen),
                                    secondary: RateLimitWindowReading(usedPercent: 30, windowMinutes: 10_080,
                                                                      resetsAt: now.addingTimeInterval(3 * 86_400), sourceObservedAt: seen))
        guard case .committed = LimitEngine(dataDir: dataDir).ingest(readings: [seed], settings: CoreSettings(), now: seen) else {
            XCTAssertTrue(false, "seed reading must commit"); return
        }
        XCTAssertEqual(persisted(dataDir).primary?.percent ?? -1, 18, accuracy: 0.001)
        let coord = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(enabledProviders: ["grok-code"]),
                                     adapters: [GrokCodeAdapter(roots: [root], billingLogFiles: [])])
        let o = runRefresh(coord)
        guard let grok = o.dashboard.limitStates.first(where: { $0.providerId == "grok-code" }) else {
            XCTAssertTrue(false, "grok limit state missing"); return
        }
        XCTAssertNil(grok.fiveHour.usedPercent, "stored Grok 5h % must not be shown")
        XCTAssertEqual(grok.weekly.usedPercent ?? -1, 30, accuracy: 0.001)
        let json = UsageCLIJSON.renderSchema1(dashboard: o.dashboard, enabledProviders: ["grok-code"],
                                              pricesAsOf: "x", now: now)
        XCTAssertNil(json.range(of: #""used_percent"\s*:\s*18\b"#, options: .regularExpression),
                     "CLI JSON must not carry the stored Grok 5h %: \(json)")
    }

    /// Log path: a % above 100 shows clamped with the overflow flag; a normal % stays `.provided` (not .estimated).
    func testGrokLogWeeklyOverflowIsFlaggedAndPercentStaysProvided() {
        for (raw, shown, flagged) in [("104", 100.0, true), ("73", 73.0, false)] {
            let base = makeTempDir()
            let dataDir = base.appendingPathComponent("data"), root = base.appendingPathComponent("sessions")
            try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let iso = ISO8601DateFormatter()
            let now = Date()
            let log = base.appendingPathComponent("unified.jsonl")
            let line = #"{"ts": "\#(iso.string(from: now.addingTimeInterval(-60)))", "msg": "fetched credits config", "ctx": {"config": {"creditUsagePercent": \#(raw), "billingPeriodEnd": "\#(iso.string(from: now.addingTimeInterval(3 * 86_400)))", "currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY"}}}}"#
            try! (line + "\n").write(to: log, atomically: true, encoding: .utf8)
            let coord = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(enabledProviders: ["grok-code"]),
                                         adapters: [GrokCodeAdapter(roots: [root], billingLogFiles: [log])])
            let o = runRefresh(coord)
            guard let grok = o.dashboard.limitStates.first(where: { $0.providerId == "grok-code" }) else {
                XCTAssertTrue(false, "grok limit state missing for \(raw)"); continue
            }
            XCTAssertEqual(grok.weekly.usedPercent ?? -1, shown, accuracy: 0.001, "shown % for raw \(raw)")
            XCTAssertEqual(grok.weekly.reportedPercentOverflow == true, flagged, "overflow flag for raw \(raw)")
            XCTAssertTrue(grok.weekly.confidence == .high, "log % keeps .high for raw \(raw)")
            let field = o.dashboard.reportedLimits.first { $0.providerId == "grok-code" }?.weekly
            if case .provided(let p, _, _, _)? = field {
                XCTAssertEqual(p, shown, accuracy: 0.001, "reported % for raw \(raw)")
            } else {
                XCTAssertTrue(false, "Grok weekly must be .provided for raw \(raw), got \(String(describing: field))")
            }
        }
    }
}
