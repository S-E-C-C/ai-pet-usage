import Foundation
@testable import UsageCore

final class UsageCLIJSONTests: XCTestCase {
    /// Each provider's `limit` object, keyed by provider id (parsed, not substring-matched).
    private func limitsById(_ json: String) -> [String: [String: Any]] {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let providers = obj["providers"] as? [[String: Any]] else { return [:] }
        var out: [String: [String: Any]] = [:]
        for p in providers {
            if let id = p["id"] as? String, let limit = p["limit"] as? [String: Any] { out[id] = limit }
        }
        return out
    }

    /// Schema 1: `used_percent` is present and JSON null for this provider.
    private func assertUsedPercentNull(_ json: String, provider: String, line: UInt = #line) {
        let limit = limitsById(json)[provider]
        XCTAssertNotNil(limit?.index(forKey: "used_percent"), "\(provider): used_percent key must be present", line: line)
        XCTAssertTrue(limit?["used_percent"] is NSNull, "\(provider): used_percent must be null", line: line)
    }

    private func minimalDash(at now: Date, limits: [ProviderLimitState]) -> DashboardState {
        DashboardState(
            generatedAt: now,
            snapshots: [],
            limitStates: limits,
            todayTotals: .zero,
            todayCost: .zero,
            todayByProvider: [],
            burnRateTokensPerHour: 0,
            burnCostPerHour: 0,
            hourly: [],
            topProjects: [],
            models: [],
            dataQuality: [],
            lastRefreshAt: now
        )
    }

    func testSchema1RedactionAndShape() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var five = LimitWindowState(windowMinutes: 300, confidence: .high, observedAt: now.addingTimeInterval(-120))
        five.usedPercent = 42
        var weekly = LimitWindowState(windowMinutes: 10_080, confidence: .estimated, observedAt: now.addingTimeInterval(-300))
        weekly.usedPercent = 18
        let limits = ProviderLimitState(
            providerId: "codex",
            fiveHour: five,
            weekly: weekly,
            lastEventAt: now.addingTimeInterval(-60),
            lastSourceDescription: "/Users/secret/path rollout.jsonl"
        )
        let dash = DashboardState(
            generatedAt: now,
            snapshots: [],
            limitStates: [limits],
            todayTotals: TokenBreakdown(input: 1000, output: 500, cacheRead: 200),
            todayCost: .zero,
            todayByProvider: [
                ProviderDaySummary(providerId: "codex", displayName: "Codex", tokens: TokenBreakdown(input: 1000, output: 500, cacheRead: 200), cost: .zero),
            ],
            burnRateTokensPerHour: 0,
            burnCostPerHour: 0,
            hourly: [],
            topProjects: [],
            models: [],
            dataQuality: ["/Users/secret should never appear"],
            lastRefreshAt: now,
            todayUTC: TodayUTCTotals(totals: TokenBreakdown(input: 7, output: 3),
                                     cost: .zero,
                                     tokensByProvider: ["codex": TokenBreakdown(input: 7, output: 3)])
        )
        let json = UsageCLIJSON.renderSchema1(
            dashboard: dash,
            enabledProviders: ["codex"],
            pricesAsOf: "2026-12-01",
            now: now
        )
        XCTAssertFalse(json.contains("/Users"))
        XCTAssertFalse(json.contains("rollout"))
        XCTAssertFalse(json.contains("secret"))
        XCTAssertTrue(json.contains("\"schema_version\":1"))
        XCTAssertTrue(json.contains("\"scope\":\"all\""))
        XCTAssertTrue(json.contains("\"used_percent\":18"))
        let data = json.data(using: .utf8)!
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(obj["schema_version"] as? Int, 1)
        let providers = obj["providers"] as! [[String: Any]]
        XCTAssertEqual(providers.first?["id"] as? String, "codex")
        // Totals come from the UTC day (`todayUTC`), not the local-day `todayTotals` (1000/500).
        let root = obj["totals"] as? [String: Any]
        XCTAssertEqual(root?["input"] as? Int, 7)
        XCTAssertEqual(root?["output"] as? Int, 3)
        let codexTokens = providers.first?["tokens_today"] as? [String: Any]
        XCTAssertEqual(codexTokens?["input"] as? Int, 7)
    }

    func testEmptyDashboardEncodes() {
        let json = UsageCLIJSON.renderSchema1(
            dashboard: .empty,
            enabledProviders: ["codex"],
            pricesAsOf: "2026-01-01"
        )
        XCTAssertTrue(json.contains("\"input\":0"))
        XCTAssertTrue(json.contains("\"kind\":\"unavailable\""))
        let limits = limitsById(json)
        XCTAssertFalse(limits.isEmpty)
        for id in limits.keys { assertUsedPercentNull(json, provider: id) }
    }

    func testExpiredWeeklyFallsBackToLiveFiveHour() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var weekly = LimitWindowState(windowMinutes: 10_080, confidence: .high, observedAt: now.addingTimeInterval(-60))
        weekly.usedPercent = 90
        weekly.resetAt = now.addingTimeInterval(-10)
        var five = LimitWindowState(windowMinutes: 300, confidence: .high, observedAt: now.addingTimeInterval(-30))
        five.usedPercent = 12
        five.resetAt = now.addingTimeInterval(3600)
        let limits = ProviderLimitState(
            providerId: "codex",
            fiveHour: five,
            weekly: weekly,
            lastEventAt: now,
            lastSourceDescription: ""
        )
        let dash = minimalDash(at: now, limits: [limits])
        let json = UsageCLIJSON.renderSchema1(
            dashboard: dash,
            enabledProviders: ["codex"],
            pricesAsOf: "2026-01-01",
            now: now
        )
        XCTAssertTrue(json.contains("\"used_percent\":12"))
        XCTAssertFalse(json.contains("\"used_percent\":90"))
        XCTAssertEqual(window(json, provider: "codex") as? String, "5h")
    }

    func testNonFinitePercentEncodesNullUsedPercent() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var weekly = LimitWindowState(windowMinutes: 10_080, confidence: .high, observedAt: now)
        weekly.usedPercent = .nan
        let limits = ProviderLimitState(
            providerId: "codex",
            fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
            weekly: weekly,
            lastEventAt: now,
            lastSourceDescription: ""
        )
        let dash = minimalDash(at: now, limits: [limits])
        let json = UsageCLIJSON.renderSchema1(
            dashboard: dash,
            enabledProviders: ["codex"],
            pricesAsOf: "2026-01-01",
            now: now
        )
        // Schema 1: `used_percent` is always present — an integer or explicit null, never omitted.
        assertUsedPercentNull(json, provider: "codex")
        XCTAssertTrue(window(json, provider: "codex") is NSNull, "no shown value → window null")
        XCTAssertTrue(json.contains("\"kind\":\"unavailable\""))
    }

    func testScopedLimitPrefersLiveSiblingOverExpired() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var expiredWeekly = LimitWindowState(windowMinutes: 10_080, confidence: .high, observedAt: now)
        expiredWeekly.usedPercent = 99
        expiredWeekly.resetAt = now.addingTimeInterval(-60)
        let gemini = ProviderLimitState(
            providerId: "antigravity-gemini",
            fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
            weekly: expiredWeekly,
            lastEventAt: now,
            lastSourceDescription: ""
        )
        var liveWeekly = LimitWindowState(windowMinutes: 10_080, confidence: .high, observedAt: now)
        liveWeekly.usedPercent = 33
        liveWeekly.resetAt = now.addingTimeInterval(3600)
        let argon = ProviderLimitState(
            providerId: "antigravity-argon",
            fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
            weekly: liveWeekly,
            lastEventAt: now,
            lastSourceDescription: ""
        )
        let dash = minimalDash(at: now, limits: [gemini, argon])
        let json = UsageCLIJSON.renderSchema1(
            dashboard: dash,
            enabledProviders: ["antigravity"],
            pricesAsOf: "2026-01-01",
            now: now
        )
        XCTAssertTrue(json.contains("\"used_percent\":33"))
        XCTAssertFalse(json.contains("\"used_percent\":99"))
    }

    func testScopedLimitResolvesForEnabledRootId() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var weekly = LimitWindowState(windowMinutes: 10_080, confidence: .high, observedAt: now)
        weekly.usedPercent = 33
        let limits = ProviderLimitState(
            providerId: "antigravity-gemini",
            fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
            weekly: weekly,
            lastEventAt: now,
            lastSourceDescription: ""
        )
        let dash = minimalDash(at: now, limits: [limits])
        let json = UsageCLIJSON.renderSchema1(
            dashboard: dash,
            enabledProviders: ["antigravity"],
            pricesAsOf: "2026-01-01",
            now: now
        )
        XCTAssertTrue(json.contains("\"id\":\"antigravity\""))
        XCTAssertTrue(json.contains("\"used_percent\":33"))
    }

    func testSkipsFiveHourMeterForGrokWeeklyOnly() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var five = LimitWindowState(windowMinutes: 300, confidence: .estimated, observedAt: now)
        five.usedPercent = 77
        let weekly = LimitWindowState(windowMinutes: 10_080, confidence: .unknown, observedAt: now)
        let limits = ProviderLimitState(
            providerId: "grok-code",
            fiveHour: five,
            weekly: weekly,
            lastEventAt: now,
            lastSourceDescription: ""
        )
        let dash = minimalDash(at: now, limits: [limits])
        let json = UsageCLIJSON.renderSchema1(
            dashboard: dash,
            enabledProviders: ["grok-code"],
            pricesAsOf: "2026-01-01",
            now: now
        )
        XCTAssertFalse(json.contains("77"))
        XCTAssertTrue(json.contains("\"kind\":\"unavailable\""))
    }

    func testPriorUtcDayZerosTokenTotals() {
        let now = Date(timeIntervalSince1970: 1_735_344_000) // 2024-12-28T00:00:00Z
        let stale = now.addingTimeInterval(-86400)
        let dash = DashboardState(
            generatedAt: stale,
            snapshots: [],
            limitStates: [],
            todayTotals: TokenBreakdown(input: 9999, output: 1),
            todayCost: .zero,
            todayByProvider: [
                ProviderDaySummary(
                    providerId: "codex",
                    displayName: "Codex",
                    tokens: TokenBreakdown(input: 9999, output: 1),
                    cost: .zero
                ),
            ],
            burnRateTokensPerHour: 0,
            burnCostPerHour: 0,
            hourly: [],
            topProjects: [],
            models: [],
            dataQuality: [],
            lastRefreshAt: stale,
            todayUTC: TodayUTCTotals(totals: TokenBreakdown(input: 9999, output: 1),
                                     cost: .zero,
                                     tokensByProvider: ["codex": TokenBreakdown(input: 9999, output: 1)])
        )
        let json = UsageCLIJSON.renderSchema1(
            dashboard: dash,
            enabledProviders: ["codex"],
            pricesAsOf: "2026-01-01",
            now: now
        )
        XCTAssertTrue(json.contains("\"date_utc\":\"2024-12-28\""))
        XCTAssertTrue(json.contains("\"input\":0"))
        XCTAssertFalse(json.contains("9999"))
    }

    func testUnknownConfidenceEncodesNullPercent() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var weekly = LimitWindowState(windowMinutes: 10_080, confidence: .unknown, observedAt: now)
        weekly.usedPercent = 50
        let limits = ProviderLimitState(
            providerId: "codex",
            fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
            weekly: weekly,
            lastEventAt: now,
            lastSourceDescription: ""
        )
        let dash = minimalDash(at: now, limits: [limits])
        let json = UsageCLIJSON.renderSchema1(
            dashboard: dash,
            enabledProviders: ["codex"],
            pricesAsOf: "2026-01-01",
            now: now
        )
        assertUsedPercentNull(json, provider: "codex")   // an unknown-confidence reading must not leak its value
        XCTAssertNotNil(limitsById(json)["codex"]?.index(forKey: "window"), "window key must be present")
        XCTAssertTrue(window(json, provider: "codex") is NSNull, "no shown value → window null")
        XCTAssertTrue(json.contains("\"kind\":\"unavailable\""))
    }

    // MARK: - Parity with the menu "usage now" strip (shared L0Limits rules)

    private func usedPercent(_ json: String, provider: String) -> Any? {
        limitsById(json)[provider]?["used_percent"]
    }

    private func window(_ json: String, provider: String) -> Any? {
        limitsById(json)[provider]?["window"]
    }

    /// The strip hides a 5h value the source says it never provides; the CLI must too.
    func testCLIHidesFiveHourTheSourceDoesNotProvide() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var five = LimitWindowState(windowMinutes: 300, confidence: .high, observedAt: now)
        five.usedPercent = 40
        five.resetAt = now.addingTimeInterval(3600)
        let state = ProviderLimitState(providerId: "codex", fiveHour: five,
                                       weekly: LimitWindowState(windowMinutes: 10_080, confidence: .unknown),
                                       lastEventAt: now, lastSourceDescription: "")
        var dash = minimalDash(at: now, limits: [state])
        dash.reportedLimits = [ProviderReportedLimits(providerId: "codex", fiveHour: .notProvidedBySource,
                                                      weekly: .notProvidedBySource, cue: .none,
                                                      statuslinePresent: nil, fiveHourEstimateActive: false,
                                                      weeklyEstimateActive: false)]
        let json = UsageCLIJSON.renderSchema1(dashboard: dash, enabledProviders: ["codex"],
                                              pricesAsOf: "2026-01-01", now: now)
        assertUsedPercentNull(json, provider: "codex")
    }

    /// The strip reads Claude's model-scoped weekly windows (e.g. Fable); the CLI must too.
    func testCLIReadsClaudeModelScopedWeekly() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var state = ProviderLimitState(providerId: "claude-code",
                                       fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
                                       weekly: LimitWindowState(windowMinutes: 10_080, confidence: .unknown),
                                       lastEventAt: now, lastSourceDescription: "")
        state.modelScopedWeekly = [ModelScopedLimitWindow(displayName: "Fable", usedPercent: 41, resetsAt: nil,
                                                          observedAt: now.addingTimeInterval(-60))]
        let json = UsageCLIJSON.renderSchema1(dashboard: minimalDash(at: now, limits: [state]),
                                              enabledProviders: ["claude-code"], pricesAsOf: "2026-01-01", now: now)
        XCTAssertEqual(usedPercent(json, provider: "claude-code") as? Int, 41)
    }

    /// With a live root weekly lower than a model-scoped one, the CLI reports the higher, like the strip's max.
    func testCLIPrefersHigherScopedOverLiveRoot() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var weekly = LimitWindowState(windowMinutes: 10_080, confidence: .high, observedAt: now)
        weekly.usedPercent = 30
        weekly.resetAt = now.addingTimeInterval(86_400)
        var state = ProviderLimitState(providerId: "claude-code",
                                       fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
                                       weekly: weekly, lastEventAt: now, lastSourceDescription: "")
        state.modelScopedWeekly = [ModelScopedLimitWindow(displayName: "Fable", usedPercent: 41, resetsAt: nil,
                                                          observedAt: now.addingTimeInterval(-60))]
        let json = UsageCLIJSON.renderSchema1(dashboard: minimalDash(at: now, limits: [state]),
                                              enabledProviders: ["claude-code"], pricesAsOf: "2026-01-01", now: now)
        XCTAssertEqual(usedPercent(json, provider: "claude-code") as? Int, 41)
    }

    /// The strip reads the on-disk `agy /usage` buckets; the CLI must too (weekly preferred when live).
    func testCLIReadsAntigravityQuotaBuckets() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let state = ProviderLimitState(providerId: "antigravity",
                                       fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
                                       weekly: LimitWindowState(windowMinutes: 10_080, confidence: .unknown),
                                       lastEventAt: now, lastSourceDescription: "")
        var dash = minimalDash(at: now, limits: [state])
        dash.antigravityQuota = AntigravityQuotaSnapshot(fetchedAt: now.addingTimeInterval(-60), groups: [
            AntigravityQuotaGroup(name: "Gemini Models", buckets: [
                AntigravityQuotaBucket(id: "five", label: "Five Hour", windowMinutes: 300,
                                       usedPercent: 10, remainingPercent: 90, resetsAt: now.addingTimeInterval(3600)),
                AntigravityQuotaBucket(id: "week", label: "Weekly", windowMinutes: 10_080,
                                       usedPercent: 20, remainingPercent: 80, resetsAt: now.addingTimeInterval(86_400))])])
        let json = UsageCLIJSON.renderSchema1(dashboard: dash, enabledProviders: ["antigravity"],
                                              pricesAsOf: "2026-01-01", now: now)
        XCTAssertEqual(usedPercent(json, provider: "antigravity") as? Int, 20)
    }

    /// `window` names the window `used_percent` came from: weekly here.
    func testWindowLabelWeekly() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var weekly = LimitWindowState(windowMinutes: 10_080, confidence: .high, observedAt: now)
        weekly.usedPercent = 18
        weekly.resetAt = now.addingTimeInterval(86_400)
        var five = LimitWindowState(windowMinutes: 300, confidence: .high, observedAt: now)
        five.usedPercent = 60
        five.resetAt = now.addingTimeInterval(3600)
        let state = ProviderLimitState(providerId: "codex", fiveHour: five, weekly: weekly,
                                       lastEventAt: now, lastSourceDescription: "")
        let json = UsageCLIJSON.renderSchema1(dashboard: minimalDash(at: now, limits: [state]),
                                              enabledProviders: ["codex"], pricesAsOf: "2026-01-01", now: now)
        XCTAssertEqual(usedPercent(json, provider: "codex") as? Int, 18)
        XCTAssertEqual(window(json, provider: "codex") as? String, "week")
    }

    /// Monthly-only rows (Cursor plan quota) label their period window "month".
    func testWindowLabelMonthForMonthlyOnlyProvider() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var period = LimitWindowState(windowMinutes: 43_200, confidence: .high, observedAt: now)
        period.usedPercent = 30
        period.resetAt = now.addingTimeInterval(86_400)
        let state = ProviderLimitState(providerId: CursorQuotaDisplay.autoId,
                                       fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
                                       weekly: period, lastEventAt: now, lastSourceDescription: "")
        let json = UsageCLIJSON.renderSchema1(dashboard: minimalDash(at: now, limits: [state]),
                                              enabledProviders: ["cursor-ide"], pricesAsOf: "2026-01-01", now: now)
        XCTAssertEqual(usedPercent(json, provider: "cursor-ide") as? Int, 30)
        XCTAssertEqual(window(json, provider: "cursor-ide") as? String, "month")
    }

    /// A stale reading keeps its value but says so: kind "stale", not "estimated".
    func testStaleReadingHasStaleKind() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var weekly = LimitWindowState(windowMinutes: 10_080, confidence: .stale, observedAt: now.addingTimeInterval(-36_000))
        weekly.usedPercent = 55
        weekly.resetAt = now.addingTimeInterval(86_400)
        let state = ProviderLimitState(providerId: "codex",
                                       fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
                                       weekly: weekly, lastEventAt: now, lastSourceDescription: "")
        let json = UsageCLIJSON.renderSchema1(dashboard: minimalDash(at: now, limits: [state]),
                                              enabledProviders: ["codex"], pricesAsOf: "2026-01-01", now: now)
        XCTAssertEqual(limitsById(json)["codex"]?["kind"] as? String, "stale")
        XCTAssertEqual(usedPercent(json, provider: "codex") as? Int, 55)
        XCTAssertEqual(window(json, provider: "codex") as? String, "week")
    }

    /// One kind rule for the strip summary and the CLI: weakest confidence wins.
    func testL0KindRule() {
        XCTAssertEqual(L0Limits.kind(for: []), "unavailable")
        XCTAssertEqual(L0Limits.kind(for: [.high]), "official")
        XCTAssertEqual(L0Limits.kind(for: [.high, .high]), "official")
        XCTAssertEqual(L0Limits.kind(for: [.high, .estimated]), "estimated")
        XCTAssertEqual(L0Limits.kind(for: [.estimated, .stale]), "stale")
        XCTAssertEqual(L0Limits.kind(for: [.high, .stale]), "stale")
        XCTAssertEqual(L0Limits.kind(for: [.unknown]), "unavailable")
        XCTAssertEqual(L0Limits.kind(for: [.stale]), "stale")
        XCTAssertEqual(L0Limits.kind(for: [.estimated]), "estimated")
        XCTAssertEqual(L0Limits.kind(for: [.unknown, .stale]), "stale")
        // Unknown readings are never shown (displayablePercent drops them), so they do not lower the label.
        XCTAssertEqual(L0Limits.kind(for: [.high, .unknown]), "official")
        var unknownWindow = LimitWindowState(windowMinutes: 10_080, confidence: .unknown)
        unknownWindow.usedPercent = 50
        XCTAssertNil(L0Limits.displayablePercent(unknownWindow, now: Date(timeIntervalSince1970: 0)))
    }

    /// Across a provider family the weekly/monthly window wins over another row's 5h, like each row's own
    /// "weekly first when live" rule: root weekly expired + root 5h 80, Fable weekly 41 → 41 "week".
    func testFamilyPrefersPeriodWindowOverAnotherRowsFiveHour() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var weekly = LimitWindowState(windowMinutes: 10_080, confidence: .high, observedAt: now)
        weekly.usedPercent = 90
        weekly.resetAt = now.addingTimeInterval(-10)              // expired
        var five = LimitWindowState(windowMinutes: 300, confidence: .high, observedAt: now)
        five.usedPercent = 80
        five.resetAt = now.addingTimeInterval(3600)
        var state = ProviderLimitState(providerId: "claude-code", fiveHour: five, weekly: weekly,
                                       lastEventAt: now, lastSourceDescription: "")
        state.modelScopedWeekly = [ModelScopedLimitWindow(displayName: "Fable", usedPercent: 41, resetsAt: nil,
                                                          observedAt: now.addingTimeInterval(-60))]
        let json = UsageCLIJSON.renderSchema1(dashboard: minimalDash(at: now, limits: [state]),
                                              enabledProviders: ["claude-code"], pricesAsOf: "2026-01-01", now: now)
        XCTAssertEqual(usedPercent(json, provider: "claude-code") as? Int, 41)
        XCTAssertEqual(window(json, provider: "claude-code") as? String, "week")
    }

    /// With no live weekly/monthly anywhere in the family, the highest 5h across its rows is used.
    func testFamilyFallsBackToHighestFiveHour() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let root = ProviderLimitState(providerId: "antigravity",
                                      fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
                                      weekly: LimitWindowState(windowMinutes: 10_080, confidence: .unknown),
                                      lastEventAt: now, lastSourceDescription: "")
        var dash = minimalDash(at: now, limits: [root])
        func fiveOnly(_ id: String, _ pct: Double) -> AntigravityQuotaBucket {
            AntigravityQuotaBucket(id: id, label: "Five Hour", windowMinutes: 300, usedPercent: pct,
                                   remainingPercent: 100 - pct, resetsAt: now.addingTimeInterval(3600))
        }
        dash.antigravityQuota = AntigravityQuotaSnapshot(fetchedAt: now.addingTimeInterval(-60), groups: [
            AntigravityQuotaGroup(name: "Gemini Models", buckets: [fiveOnly("g5", 20)]),
            AntigravityQuotaGroup(name: "Claude and GPT models", buckets: [fiveOnly("c5", 60)])])
        let json = UsageCLIJSON.renderSchema1(dashboard: dash, enabledProviders: ["antigravity"],
                                              pricesAsOf: "2026-01-01", now: now)
        XCTAssertEqual(usedPercent(json, provider: "antigravity") as? Int, 60)
        XCTAssertEqual(window(json, provider: "antigravity") as? String, "5h")
    }
}
