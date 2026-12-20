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
    _ = UsageLedger(fileURL: dir.appendingPathComponent("ledger.jsonl")).append(events)
    var settings = CoreSettings(enabledProviders: [])
    settings.retentionDays = 3650
    return UsageCoordinator(dataDir: dir, settings: settings, adapters: [], readOnly: true)
}

private func dtcWalks(_ coord: UsageCoordinator) -> Int {
    m2bBridge { await coord.ledgerForEachWalkCount }
}

private func dtcDashboard(_ coord: UsageCoordinator, now: Date, todayChrome: Bool) -> DashboardState {
    m2bBridge { await coord.dashboard(now: now, todayChrome: todayChrome) }
}

final class DashboardTodayChromeTests: XCTestCase {

    func testTodayChromeFalseSkipsThreeLedgerWalks() {
        let now = date("2026-08-15T12:00:00Z")
        let todayStart = DateInterval.today(now: now, calendar: WidgetSnapshot.utcDayCalendar).start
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

    func testMonotonicAppendSkipsFullSort() {
        let dir = dtcTempDir()
        let ledger = UsageLedger(fileURL: dir.appendingPathComponent("ledger.jsonl"))
        let t0 = date("2026-08-15T10:00:00Z")
        XCTAssertEqual(ledger.append([dtcEvent("a", at: t0, input: 1)]), 1)
        XCTAssertEqual(ledger.append([dtcEvent("b", at: t0.addingTimeInterval(60), input: 2)]), 1)
        XCTAssertEqual(ledger.events.map(\.id), ["a", "b"])
        XCTAssertEqual(ledger.append([dtcEvent("c", at: t0.addingTimeInterval(-120), input: 3)]), 1)
        XCTAssertEqual(ledger.events.map(\.id), ["c", "a", "b"])
    }
}
