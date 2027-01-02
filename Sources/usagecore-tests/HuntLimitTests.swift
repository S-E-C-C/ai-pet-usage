import Foundation
@testable import UsageCore

final class HuntLimitTests: XCTestCase {
    private let settings = CoreSettings(warnThresholdPercent: 80)
    private let t0 = date("2026-11-01T04:00:00Z")

    private func reading(_ percent: Double, at: Date, reset: Date) -> RateLimitReading {
        RateLimitReading(providerId: "codex", observedAt: at,
                         primary: RateLimitWindowReading(usedPercent: percent, windowMinutes: 300,
                                                         resetsAt: reset), secondary: nil)
    }

    func testWeeklyOnlyWarningsAndEmptyData() {
        let ledger = openLedger(makeTempDir())
        for (percent, expected) in [(100.0, WarningState.exhausted), (85.0, .warning), (0.0, .ok)] {
            let engine = LimitEngine()
            let weekly = RateLimitWindowReading(usedPercent: percent, windowMinutes: 10080,
                                               resetsAt: t0.addingTimeInterval(7 * 86400))
            _ = engine.ingestTransitions(readings: [RateLimitReading(providerId: "codex", observedAt: t0, primary: nil,
                                                                     secondary: weekly)], settings: settings)
            let state = engine.limitState(providerId: "codex", ledger: ledger, settings: settings,
                                          now: t0.addingTimeInterval(1))
            XCTAssertNil(state.fiveHour.usedPercent)
            XCTAssertEqual(state.weekly.usedPercent, percent)
            XCTAssertEqual(state.lastReadingAt, t0)
            XCTAssertEqual(state.warning, expected)
        }
        let empty = LimitEngine().limitState(providerId: "codex", ledger: ledger, settings: settings, now: t0)
        XCTAssertNil(empty.lastReadingAt)
        XCTAssertEqual(empty.warning, .noData)
    }

    func testPrimaryWarningsStayUnchanged() {
        let ledger = openLedger(makeTempDir())
        for (percent, expected) in [(100.0, WarningState.exhausted), (85.0, .warning), (0.0, .ok)] {
            let engine = LimitEngine()
            _ = engine.ingestTransitions(readings: [reading(percent, at: t0, reset: t0.addingTimeInterval(3600))],
                                         settings: settings)
            let state = engine.limitState(providerId: "codex", ledger: ledger, settings: settings,
                                          now: t0.addingTimeInterval(1))
            XCTAssertEqual(state.fiveHour.usedPercent, percent)
            XCTAssertEqual(state.warning, expected)
        }
    }

    func testDecreaseReplayWithAndWithoutRestart() {
        for restart in [false, true] {
            let dir = makeTempDir()
            var engine = LimitEngine(dataDir: dir)
            let reset = t0.addingTimeInterval(3600)
            let candidate = reading(50, at: t0.addingTimeInterval(100.5), reset: reset)
            _ = engine.ingestTransitions(readings: [reading(60, at: t0, reset: reset)], settings: settings)
            _ = engine.ingestTransitions(readings: [candidate], settings: settings)
            XCTAssertEqual(storedLimits(dir)["codex"]?.primary?.pendingDecrease?.count, 1)
            XCTAssertEqual(storedLimits(dir)["codex"]?.primary?.pendingDecrease?.observedAt,
                           t0.addingTimeInterval(100))
            if restart { engine = LimitEngine(dataDir: dir) }
            let ledger = openLedger(dir)
            let replay = engine.ingestTransitions(readings: [candidate], settings: settings)
            let state = engine.limitState(providerId: "codex", ledger: ledger, settings: settings,
                                          now: t0.addingTimeInterval(101))
            XCTAssertEqual(replay.count, 0)
            XCTAssertEqual(state.fiveHour.usedPercent, 60)
            XCTAssertFalse(state.fiveHour.corrected)
            XCTAssertEqual(storedLimits(dir)["codex"]?.primary?.pendingDecrease?.count, 1)

            _ = engine.ingestTransitions(readings: [reading(50, at: t0.addingTimeInterval(102.5), reset: reset)],
                                         settings: settings)
            let confirmed = engine.limitState(providerId: "codex", ledger: ledger, settings: settings,
                                              now: t0.addingTimeInterval(103))
            XCTAssertEqual(confirmed.fiveHour.usedPercent, 50)
            XCTAssertTrue(confirmed.fiveHour.corrected)
            XCTAssertNil(storedLimits(dir)["codex"]?.primary?.pendingDecrease)
        }
    }

    func testNewWindowReplayWithAndWithoutRestart() {
        for restart in [false, true] {
            let dir = makeTempDir()
            var engine = LimitEngine(dataDir: dir)
            let reset = t0.addingTimeInterval(3600)
            let nextReset = t0.addingTimeInterval(7200)
            let candidate = reading(10, at: t0.addingTimeInterval(100.5), reset: nextReset)
            _ = engine.ingestTransitions(readings: [reading(60, at: t0, reset: reset)], settings: settings)
            _ = engine.ingestTransitions(readings: [candidate], settings: settings)
            XCTAssertEqual(storedLimits(dir)["codex"]?.primary?.pending?.count, 1)
            XCTAssertEqual(storedLimits(dir)["codex"]?.primary?.pending?.observedAt,
                           t0.addingTimeInterval(100))
            if restart { engine = LimitEngine(dataDir: dir) }
            let ledger = openLedger(dir)
            let replay = engine.ingestTransitions(readings: [candidate], settings: settings)
            let state = engine.limitState(providerId: "codex", ledger: ledger, settings: settings,
                                          now: t0.addingTimeInterval(101))
            XCTAssertEqual(replay.count, 0)
            XCTAssertEqual(state.fiveHour.usedPercent, 60)
            XCTAssertEqual(state.fiveHour.resetAt, reset)
            XCTAssertEqual(storedLimits(dir)["codex"]?.primary?.pending?.count, 1)

            _ = engine.ingestTransitions(readings: [reading(10, at: t0.addingTimeInterval(101.5), reset: nextReset)],
                                         settings: settings)
            let confirmed = engine.limitState(providerId: "codex", ledger: ledger, settings: settings,
                                              now: t0.addingTimeInterval(103))
            XCTAssertEqual(confirmed.fiveHour.usedPercent, 10)
            XCTAssertEqual(confirmed.fiveHour.resetAt, nextReset)
            XCTAssertNil(storedLimits(dir)["codex"]?.primary?.pending)
        }
    }

    func testCandidatesRequireADifferentPersistedSecond() {
        for newWindow in [false, true] {
            for restart in [false, true] {
                let dir = makeTempDir()
                var engine = LimitEngine(dataDir: dir)
                let reset = t0.addingTimeInterval(3600)
                let candidateReset = newWindow ? t0.addingTimeInterval(7200) : reset
                _ = engine.ingestTransitions(readings: [reading(60, at: t0, reset: reset)], settings: settings)
                _ = engine.ingestTransitions(readings: [reading(50, at: t0.addingTimeInterval(100.5), reset: candidateReset)],
                                             settings: settings)
                if restart { engine = LimitEngine(dataDir: dir) }
                _ = engine.ingestTransitions(readings: [reading(50, at: t0.addingTimeInterval(100.9), reset: candidateReset)],
                                             settings: settings)
                let ledger = openLedger(dir)
                let state = engine.limitState(providerId: "codex", ledger: ledger, settings: settings,
                                              now: t0.addingTimeInterval(101))
                XCTAssertEqual(state.fiveHour.usedPercent, 60)
                XCTAssertFalse(state.fiveHour.corrected)
                _ = engine.ingestTransitions(readings: [reading(50, at: t0.addingTimeInterval(101.5), reset: candidateReset)],
                                             settings: settings)
                let confirmed = engine.limitState(providerId: "codex", ledger: ledger, settings: settings,
                                                  now: t0.addingTimeInterval(102))
                XCTAssertEqual(confirmed.fiveHour.usedPercent, 50)
                XCTAssertEqual(confirmed.fiveHour.corrected, !newWindow)
            }
        }
    }

    private func event(_ id: String, at: String, input: Int) -> UsageEvent {
        UsageEvent(id: id, providerId: "codex", projectName: "hunt", timestamp: date(at),
                   tokens: TokenBreakdown(input: input), sourceKind: "hunt")
    }

    func testDSTRepeatedHoursStaySeparate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let ledger = openLedger(makeTempDir())
        ledger.add([event("first", at: "2026-11-01T05:30:00Z", input: 10),
                    event("second", at: "2026-11-01T06:30:00Z", input: 20)])
        let buckets = ledger.hourlyBuckets(in: DateInterval(start: date("2026-11-01T04:00:00Z"),
                                                           end: date("2026-11-02T05:00:00Z")), calendar: calendar)
        XCTAssertEqual(buckets.map(\.start), [date("2026-11-01T05:00:00Z"), date("2026-11-01T06:00:00Z")])
        XCTAssertEqual(buckets.map(\.tokens), [10, 20])
        XCTAssertEqual(buckets.map { calendar.component(.hour, from: $0.start) }, [1, 1])
        XCTAssertEqual(buckets.map { $0.byProvider["codex"] }, [10, 20])
        XCTAssertEqual(buckets.map(\.breakdown.input), [10, 20])
        XCTAssertEqual(buckets.map(\.topProject), ["hunt", "hunt"])
    }

    func testNormalHourlyBucketsAndEmptyInterval() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let ledger = openLedger(makeTempDir())
        let interval = DateInterval(start: date("2026-11-02T05:00:00Z"), end: date("2026-11-03T05:00:00Z"))
        XCTAssertEqual(ledger.hourlyBuckets(in: interval, calendar: calendar).count, 0)
        ledger.add([event("first", at: "2026-11-02T06:10:00Z", input: 10),
                    event("second", at: "2026-11-02T06:50:00Z", input: 20)])
        let sameHour = ledger.hourlyBuckets(in: interval, calendar: calendar)
        XCTAssertEqual(sameHour.map(\.start), [date("2026-11-02T06:00:00Z")])
        XCTAssertEqual(sameHour.map(\.tokens), [30])
        ledger.add([event("third", at: "2026-11-02T07:00:00Z", input: 5),
                    event("outside", at: "2026-11-03T05:00:00Z", input: 99)])
        let differentHours = ledger.hourlyBuckets(in: interval, calendar: calendar)
        XCTAssertEqual(differentHours.map(\.start), [date("2026-11-02T06:00:00Z"), date("2026-11-02T07:00:00Z")])
        XCTAssertEqual(differentHours.map(\.tokens), [30, 5])
        let empty = DateInterval(start: interval.start, duration: 0)
        XCTAssertEqual(ledger.hourlyBuckets(in: empty, calendar: calendar).count, 0)
    }
}
