import Foundation
@testable import UsageCore

// OpenBot-style split: quota/menu-bar refresh must not pay Today-tab chart walks.
// Accuracy: today totals + limits path unchanged; preservingTodayAnalytics carries prior chrome.

private func dtcTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("aipet-dtc-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func dtcEvent(_ id: String, at ts: Date, input: Int) -> UsageEvent {
    UsageEvent(id: id, providerId: "codex", projectId: "p-\(id)", projectName: "P",
               modelId: "m1", timestamp: ts, tokens: TokenBreakdown(input: input), sourceKind: "test")
}

private func dtcCoordinator(events: [UsageEvent]) -> UsageCoordinator {
    let dir = dtcTempDir()
    _ = UsageLedger(fileURL: ledgerFile(dir)).add(events)
    var settings = CoreSettings(enabledProviders: [])
    settings.retentionDays = 3650
    return UsageCoordinator(dataDir: dir, settings: settings, adapters: [])
}

private func dtcWalks(_ coord: UsageCoordinator) -> Int {
    m2bBridge { await coord.ledgerForEachWalkCount }
}

private func dtcDashboard(_ coord: UsageCoordinator, now: Date, todayChrome: Bool) -> DashboardState {
    m2bBridge { await coord.dashboard(now: now, todayChrome: todayChrome) }
}

final class DashboardTodayChromeTests: XCTestCase {

    /// Owner decision 2026-12-20: the app's "today" (Today tab, cost, burn, pet) is the local day; only the
    /// L0 surfaces read `todayUTC`. At UTC+9, 16:00Z on the previous UTC date is local-today only.
    func testTodayTotalsUseLocalDayAndTodayUTCUsesUTCDay() {
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo")!
        defer { NSTimeZone.default = saved }

        let now = date("2026-08-15T12:00:00Z")                      // 21:00 local
        XCTAssertEqual(DateInterval.today(now: now).start, date("2026-08-14T15:00:00Z"))
        let events = [
            dtcEvent("localOnly", at: date("2026-08-14T16:00:00Z"), input: 100),   // local today, prior UTC day
            dtcEvent("both", at: date("2026-08-15T01:00:00Z"), input: 10),         // both days
            dtcEvent("neither", at: date("2026-08-14T14:00:00Z"), input: 1000),    // before both starts
        ]
        let coord = dtcCoordinator(events: events)
        let dash = dtcDashboard(coord, now: now, todayChrome: false)

        XCTAssertEqual(dash.todayTotals.input, 110, "local day: localOnly + both")
        XCTAssertEqual(dash.todayUTC.totals.input, 10, "UTC day: both only")
        XCTAssertEqual(dash.todayUTC.tokensByProvider["codex"]?.input, 10)

        // Negative offset: at UTC-7 (Los Angeles, August) the UTC day starts first.
        NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertEqual(DateInterval.today(now: now).start, date("2026-08-15T07:00:00Z"))
        let west = dtcCoordinator(events: [
            dtcEvent("utcOnly", at: date("2026-08-15T02:00:00Z"), input: 100),     // UTC today, prior local day
            dtcEvent("both", at: date("2026-08-15T08:00:00Z"), input: 10),
            dtcEvent("neither", at: date("2026-08-14T23:00:00Z"), input: 1000),
        ])
        let westDash = dtcDashboard(west, now: now, todayChrome: false)
        XCTAssertEqual(westDash.todayTotals.input, 10, "local day: both only")
        XCTAssertEqual(westDash.todayUTC.totals.input, 110, "UTC day: utcOnly + both")
    }

    /// The Fable row on the Claude card: Claude Code only, Fable models only, `[now - 7 days, now)`.
    func testFableWeekCountsOnlyClaudeCodeFableInSevenDays() {
        let now = date("2026-08-15T12:00:00Z")
        func ev(_ id: String, _ provider: String, _ model: String?, daysAgo: Double, input: Int) -> UsageEvent {
            UsageEvent(id: id, providerId: provider, projectId: "fable", projectName: "fable", modelId: model,
                       timestamp: now.addingTimeInterval(-daysAgo * 86400), tokens: TokenBreakdown(input: input),
                       sourceKind: "test")
        }
        func week(_ events: [UsageEvent], enabled: Set<String> = ["claude-code"]) -> FableWeekUsage? {
            let dir = dtcTempDir()
            _ = UsageLedger(fileURL: ledgerFile(dir)).add(events)
            let coord = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: enabled), adapters: [])
            return dtcDashboard(coord, now: now, todayChrome: false).fableWeek
        }
        let use = week([
            ev("a", "claude-code", "claude-fable-5", daysAgo: 1, input: 1_000_000),
            ev("edge", "claude-code", "Claude-Fable-5-1", daysAgo: 7, input: 1_000_000),
            ev("old", "claude-code", "claude-fable-5", daysAgo: 7.001, input: 7),
            ev("future", "claude-code", "claude-fable-5", daysAgo: 0, input: 7),
            ev("opus", "claude-code", "claude-opus-5-6", daysAgo: 1, input: 7),
            ev("none", "claude-code", nil, daysAgo: 1, input: 7),
            ev("cursor", "cursor-ide", "claude-fable-5-2-medium", daysAgo: 1, input: 7),
        ])
        XCTAssertEqual(use?.tokens.total, 2_000_000)
        XCTAssertTrue((use?.cost.knownUSD ?? 0) >= 10, "priced: \(String(describing: use?.cost))")
        XCTAssertEqual(week([]), FableWeekUsage(), "no Fable use is 0, not missing")
        XCTAssertNil(week([], enabled: ["codex"]))
    }

    func testTodayChromeFalseSkipsThreeLedgerWalks() {
        // Pin the zone: in a UTC+12 zone local midnight would equal `now` and exclude every event.
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo")!
        defer { NSTimeZone.default = saved }
        let now = date("2026-08-15T12:00:00Z")
        let todayStart = DateInterval.today(now: now).start
        let events = (0..<8).map { dtcEvent("e\($0)", at: todayStart.addingTimeInterval(Double($0) * 120), input: 100 + $0) }
        let coord = dtcCoordinator(events: events)

        let before = dtcWalks(coord)
        let lite = dtcDashboard(coord, now: now, todayChrome: false)
        let liteWalks = dtcWalks(coord) - before
        XCTAssertEqual(lite.todayTotals.total, 8 * 100 + (0...7).reduce(0, +))
        XCTAssertFalse(lite.todayAnalyticsIncluded)
        XCTAssertTrue(lite.hourly.isEmpty)
        XCTAssertTrue(lite.topProjects.isEmpty)
        XCTAssertTrue(lite.models.isEmpty)

        let beforeFull = dtcWalks(coord)
        let full = dtcDashboard(coord, now: now, todayChrome: true)
        let fullWalks = dtcWalks(coord) - beforeFull
        XCTAssertFalse(full.hourly.isEmpty)
        XCTAssertFalse(full.topProjects.isEmpty)
        XCTAssertFalse(full.models.isEmpty)
        XCTAssertEqual(lite.todayTotals, full.todayTotals)
        XCTAssertTrue(fullWalks >= liteWalks + 3,
                      "full dashboard must pay at least hourly + projects + models walks")
    }

    /// `aipet usage --json` builds its dashboard with `todayChrome: false`; the JSON must not depend on chart data.
    /// The fixture carries both today's tokens and a live limit reading, so both payloads are compared.
    func testUsageJSONIdenticalWithoutTodayChrome() {
        let now = date("2026-08-15T12:00:00Z")
        let dir = dtcTempDir()
        _ = UsageLedger(fileURL: ledgerFile(dir))
            .add((0..<4).map { dtcEvent("u\($0)", at: now.addingTimeInterval(-Double($0 + 1) * 600), input: 50 + $0) })
        var settings = CoreSettings(enabledProviders: ["codex"])
        settings.retentionDays = 3650
        let reading = RateLimitReading(
            providerId: "codex", observedAt: now.addingTimeInterval(-300),
            primary: RateLimitWindowReading(usedPercent: 30, windowMinutes: 300, resetsAt: now.addingTimeInterval(3600)),
            secondary: RateLimitWindowReading(usedPercent: 42, windowMinutes: 10080, resetsAt: now.addingTimeInterval(2 * 86400)))
        _ = LimitEngine(dataDir: dir)
            .ingest(readings: [reading], settings: settings, now: now.addingTimeInterval(-300))
        // Limits are reported per configured adapter; the read-only dashboard never calls refreshUsage.
        let adapter = MockAdapter("codex") { _ in fatalError("dashboard must not refresh") }
        let coord = UsageCoordinator(dataDir: dir, settings: settings, adapters: [adapter])
        func json(_ chrome: Bool) -> String {
            UsageCLIJSON.renderSchema1(dashboard: dtcDashboard(coord, now: now, todayChrome: chrome),
                                       enabledProviders: ["codex"], pricesAsOf: "2026-08-01", now: now)
        }
        let lite = json(false)
        XCTAssertTrue(lite.contains(#""tokens_today":{"cache_read":0,"cache_write":0,"input":206,"output":0}"#),
                      "fixture must carry codex's tokens for today (50+51+52+53): \(lite)")
        XCTAssertTrue(lite.contains(#""used_percent":42"#) && lite.contains(#""window":"week""#),
                      "fixture must carry codex's live weekly limit: \(lite)")
        XCTAssertEqual(lite, json(true))
    }

    func testPreservingTodayAnalyticsCarriesCharts() {
        let now = date("2026-08-15T12:00:00Z")
        let full = DashboardState(
            generatedAt: now, snapshots: [], limitStates: [], reportedLimits: [],
            todayTotals: .zero, todayCost: .zero, todayByProvider: [],
            burnRateTokensPerHour: 0, burnCostPerHour: 0,
            hourly: [HourBucket(start: now, tokens: 1, byProvider: ["codex": 1], breakdown: TokenBreakdown(input: 1))],
            topProjects: [ProjectSummary(projectId: "p", projectName: "P", tokens: .zero, cost: .zero,
                                        providers: ["codex"], topModel: nil, lastActive: now, shareOfPeriod: 1)],
            models: [], dataQuality: [], lastRefreshAt: now, antigravityQuota: nil)
        var freshLite = full
        freshLite.todayTotals = TokenBreakdown(input: 99)
        freshLite.hourly = []
        freshLite.topProjects = []
        freshLite.models = []
        freshLite.todayAnalyticsIncluded = false
        let merged = freshLite.preservingTodayAnalytics(from: full)
        XCTAssertEqual(merged.todayTotals.input, 99)
        XCTAssertEqual(merged.hourly.count, 1)
        XCTAssertEqual(merged.topProjects.count, 1)
    }

    func testOutOfOrderAppendComesBackSorted() {
        let dir = dtcTempDir()
        let ledger = UsageLedger(fileURL: ledgerFile(dir))
        let t0 = date("2026-08-15T10:00:00Z")
        XCTAssertEqual(ledger.add([dtcEvent("a", at: t0, input: 1)]), 1)
        XCTAssertEqual(ledger.add([dtcEvent("b", at: t0.addingTimeInterval(60), input: 2)]), 1)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["a", "b"])
        XCTAssertEqual(ledger.add([dtcEvent("c", at: t0.addingTimeInterval(-120), input: 3)]), 1)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["c", "a", "b"])
    }
}
