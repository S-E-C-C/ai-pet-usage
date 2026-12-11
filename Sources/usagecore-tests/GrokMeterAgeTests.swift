import Foundation
@testable import UsageCore

final class GrokMeterAgeTests: XCTestCase {
    private let now = date("2026-12-07T12:00:00Z")

    private func info(short: String? = nil, channel: String? = nil, tag: String? = nil) -> AppVersionInfo {
        var d: [String: Any] = [:]
        if let short { d[AppVersionInfo.shortVersionKey] = short }
        if let channel { d[AppVersionInfo.buildChannelKey] = channel }
        if let tag { d[AppVersionInfo.releaseTagKey] = tag }
        return AppVersionInfo(infoDictionary: d)
    }

    private func writeLog(_ lines: [String]) -> URL {
        let url = makeTempDir().appendingPathComponent("unified.jsonl")
        try! lines.joined(separator: "\n").data(using: .utf8)!.write(to: url)
        return url
    }

    private func billing(_ percent: String? = nil, ts: String? = nil, tier: String? = nil) -> String {
        var fields = [String]()
        if let ts { fields.append(#""ts": "\#(ts)""#) }
        var config = [String]()
        if let percent { config.append(#""creditUsagePercent": \#(percent)"#) }
        if let tier { fields.append(#""ctx": {"subscriptionTier": "\#(tier)"}"#) }
        if !config.isEmpty { fields.append(#""ctx": {"config": {\#(config.joined(separator: ","))}}"#) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    func testA1ReleaseIdentityKeepsDisplayVersion() {
        let v = info(short: "0.1.0", channel: "release", tag: "v0.1.0-beta.1")
        XCTAssertEqual(GrokKillIdentity.current(info: v, executableModified: date("2026-12-07T00:00:00Z")), "0.1.0-beta.1")
    }

    func testA2SourceIdentityUsesMtimeAndFallbacks() {
        let source = info(short: "0.0.0", channel: "source")
        XCTAssertEqual(GrokKillIdentity.current(info: source, executableModified: Date(timeIntervalSince1970: 1_765_000_000)), "0.0.0+1765000000")
        XCTAssertEqual(GrokKillIdentity.current(info: source, executableModified: nil), "0.0.0")
        XCTAssertEqual(GrokKillIdentity.current(info: info(), executableModified: Date(timeIntervalSince1970: 1_765_000_000)), "dev+1765000000")
    }

    func testB1AdapterUsesNewestWeeklySourceTime() {
        let t1 = "2026-12-05T23:33:45.650Z"
        let t2 = "2026-12-06T23:33:45.650Z"
        let log = writeLog([billing("20", ts: t1), billing("2", ts: t2), billing(tier: "super")])
        let result = try! GrokCodeAdapter(roots: [], billingLogFiles: [log]).refreshUsage(state: ScanState()).0
        XCTAssertEqual(result.rateLimits.count, 1)
        XCTAssertEqual(result.rateLimits[0].secondary!.usedPercent, 2, accuracy: 0.001)
        XCTAssertEqual(result.rateLimits[0].secondary!.sourceObservedAt, date(t2))
        XCTAssertTrue(abs(Date().timeIntervalSince(result.rateLimits[0].observedAt)) < 5)
        XCTAssertEqual(result.rateLimits[0].planType, "super")
        let missing = try! GrokCodeAdapter(roots: [], billingLogFiles: [writeLog([billing("22")])]).refreshUsage(state: ScanState()).0
        XCTAssertNil(missing.rateLimits[0].secondary!.sourceObservedAt)
        let future = try! GrokCodeAdapter(roots: [], billingLogFiles: [writeLog([billing("23", ts: "2099-01-01T00:00:00Z")])]).refreshUsage(state: ScanState()).0
        XCTAssertTrue(abs(Date().timeIntervalSince(future.rateLimits[0].secondary!.sourceObservedAt!)) < 5)
    }

    func testB2EngineDisplaysGrokSourceAge() {
        let e = LimitEngine(stateURL: nil), source = now.addingTimeInterval(-36 * 3600)
        _ = e.ingestTransitions(readings: [RateLimitReading(providerId: "grok-code", observedAt: now.addingTimeInterval(-60), primary: nil,
            secondary: RateLimitWindowReading(usedPercent: 2, windowMinutes: 10080, resetsAt: now.addingTimeInterval(3600), sourceObservedAt: source))], settings: CoreSettings(), now: now)
        let state = e.limitState(providerId: "grok-code", ledger: UsageLedger(fileURL: nil), settings: CoreSettings(), now: now)
        XCTAssertEqual(state.weekly.observedAt, source)
        XCTAssertEqual(state.weekly.confidence, .stale)
        XCTAssertEqual(StatuslineAge.weeklyAsOfLabel(for: state, now: now), "as of 1d ago")
    }

    func testB3GrokDecreaseNeedsTwoNewerRefreshTimes() {
        let reset = date("2027-01-01T00:00:00Z")
        func reading(_ percent: Double, _ observed: Date, _ source: Date) -> RateLimitReading {
            RateLimitReading(providerId: "grok-code", observedAt: observed, primary: nil,
                             secondary: RateLimitWindowReading(usedPercent: percent, windowMinutes: 10080, resetsAt: reset, sourceObservedAt: source))
        }
        let r1 = date("2026-12-07T11:00:00Z"), r2 = date("2026-12-07T11:01:00Z"), r3 = date("2026-12-07T11:02:00Z")
        let s = date("2026-12-07T10:00:00Z"), s2 = date("2026-12-07T10:30:00Z")
        let stateURL = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: stateURL)
        _ = e.ingestTransitions(readings: [reading(60, r1, s)], settings: CoreSettings(), now: now)
        _ = e.ingestTransitions(readings: [reading(40, r2, s2)], settings: CoreSettings(), now: now)
        var persisted = try! AtomicJSON.decoder().decode([String: LimitEngine.PersistedProvider].self, from: Data(contentsOf: stateURL))["grok-code"]!.secondary!
        XCTAssertEqual(persisted.percent, 60, accuracy: 0.001)
        XCTAssertEqual(persisted.observedAt, r1)
        XCTAssertEqual(persisted.sourceObservedAt, s)
        _ = e.ingestTransitions(readings: [reading(40, r3, s2)], settings: CoreSettings(), now: now)
        persisted = try! AtomicJSON.decoder().decode([String: LimitEngine.PersistedProvider].self, from: Data(contentsOf: stateURL))["grok-code"]!.secondary!
        XCTAssertEqual(persisted.percent, 40, accuracy: 0.001)
        XCTAssertEqual(persisted.observedAt, r3)
        XCTAssertEqual(persisted.sourceObservedAt, s2)
    }

    func testA5GrokWindowStaleAndAsOfLabel() {
        let e = LimitEngine(stateURL: nil), observed = now.addingTimeInterval(-36 * 3600)
        _ = e.ingestTransitions(readings: [RateLimitReading(providerId: "grok-code", observedAt: now.addingTimeInterval(-60), primary: nil,
            secondary: RateLimitWindowReading(usedPercent: 2, windowMinutes: 10080, resetsAt: now.addingTimeInterval(3600), sourceObservedAt: observed))], settings: CoreSettings(), now: now)
        let state = e.limitState(providerId: "grok-code", ledger: UsageLedger(fileURL: nil), settings: CoreSettings(), now: now)
        XCTAssertEqual(state.weekly.confidence, .stale)
        XCTAssertEqual(StatuslineAge.weeklyAsOfLabel(for: state, now: now), "as of 1d ago")
        XCTAssertNil(StatuslineAge.weeklyAsOfLabel(for: state, now: observed.addingTimeInterval(10 * 60)))
    }

    func testA6OfficialQuotaCarriesFetchedAt() {
        let fetched = now.addingTimeInterval(-2 * 3600)
        let q = GrokQuotaSnapshot(usedPercent: 4, periodStart: nil, periodEnd: now.addingTimeInterval(3600), planName: nil, fetchedAt: fetched)
        let state = ProviderLimitState(providerId: "grok-code", fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown), weekly: LimitWindowState(windowMinutes: 10080, confidence: .unknown))
        let normalized = GrokChromeDisplay.normalizeLimitState(state, officialQuota: q, now: now)
        XCTAssertEqual(normalized.weekly.observedAt, fetched)
        XCTAssertEqual(StatuslineAge.weeklyAsOfLabel(for: normalized, now: now), "as of 2h ago")
    }

    func testA7EmptyLogHasNoWeeklyReading() {
        let result = try! GrokCodeAdapter(roots: [], billingLogFiles: [writeLog([])]).refreshUsage(state: ScanState()).0
        XCTAssertTrue(result.rateLimits.isEmpty)
    }

    /// A newer refresh that carries a newer billing line moves the shown time forward (rise and equal value).
    func testB7NewerLineMovesSourceForward() {
        let reset = date("2027-01-01T00:00:00Z")
        let r1 = date("2026-12-07T10:00:00Z"), r2 = date("2026-12-07T11:00:00Z"), r3 = date("2026-12-07T11:30:00Z")
        let s1 = date("2026-12-05T23:33:45Z"), s2 = date("2026-12-07T10:50:00Z"), s3 = date("2026-12-07T11:20:00Z")
        func reading(_ percent: Double, _ observed: Date, _ source: Date) -> RateLimitReading {
            RateLimitReading(providerId: "grok-code", observedAt: observed, primary: nil,
                             secondary: RateLimitWindowReading(usedPercent: percent, windowMinutes: 10080, resetsAt: reset, sourceObservedAt: source))
        }
        let e = LimitEngine(stateURL: nil)
        _ = e.ingestTransitions(readings: [reading(2, r1, s1)], settings: CoreSettings(), now: now)
        _ = e.ingestTransitions(readings: [reading(28, r2, s2)], settings: CoreSettings(), now: now)
        var state = e.limitState(providerId: "grok-code", ledger: UsageLedger(fileURL: nil), settings: CoreSettings(), now: now)
        XCTAssertEqual(state.weekly.usedPercent!, 28, accuracy: 0.001)
        XCTAssertEqual(state.weekly.observedAt, s2)
        _ = e.ingestTransitions(readings: [reading(28, r3, s3)], settings: CoreSettings(), now: now)
        state = e.limitState(providerId: "grok-code", ledger: UsageLedger(fileURL: nil), settings: CoreSettings(), now: now)
        XCTAssertEqual(state.weekly.observedAt, s3)
    }

    /// A non-string `ts` (number / object) must not discard the billing line's credits or tier.
    func testB8NonStringTimestampKeepsBillingData() {
        for ts in ["123", "{\"a\": 1}"] {
            let line = #"{"ts": \#(ts), "ctx": {"subscriptionTier": "super", "config": {"creditUsagePercent": 28}}}"#
            let result = try! GrokCodeAdapter(roots: [], billingLogFiles: [writeLog([line])]).refreshUsage(state: ScanState()).0
            XCTAssertEqual(result.rateLimits.count, 1, "ts \(ts)")
            XCTAssertEqual(result.rateLimits.first?.secondary?.usedPercent ?? -1, 28, accuracy: 0.001)
            XCTAssertEqual(result.rateLimits.first?.planType, "super")
            XCTAssertNil(result.rateLimits.first?.secondary?.sourceObservedAt)
        }
    }

    func testB4OlderReplayIsFullyInert() {
        let reset = date("2027-01-01T00:00:00Z"), t100 = date("2026-12-07T11:00:00Z"), t10 = date("2026-12-07T10:00:00Z")
        let stateURL = makeTempDir().appendingPathComponent("limits.json")
        func reading(_ percent: Double, _ observed: Date, _ source: Date) -> RateLimitReading {
            RateLimitReading(providerId: "sol", observedAt: observed, primary: nil,
                             secondary: RateLimitWindowReading(usedPercent: percent, windowMinutes: 10080, resetsAt: reset, sourceObservedAt: source))
        }
        let e = LimitEngine(stateURL: stateURL)
        _ = e.ingestTransitions(readings: [reading(50, t100, date("2026-12-07T09:00:00Z"))], settings: CoreSettings(), now: now)
        _ = e.ingestTransitions(readings: [reading(50, t10, date("2026-12-07T08:00:00Z"))], settings: CoreSettings(), now: now)
        var persisted = try! AtomicJSON.decoder().decode([String: LimitEngine.PersistedProvider].self, from: Data(contentsOf: stateURL))["sol"]!.secondary!
        XCTAssertEqual(persisted.percent, 50, accuracy: 0.001)
        XCTAssertEqual(persisted.observedAt, t100)
        XCTAssertEqual(persisted.sourceObservedAt, date("2026-12-07T09:00:00Z"))
        _ = e.ingestTransitions(readings: [reading(80, date("2026-12-07T10:00:00Z"), date("2026-12-07T07:00:00Z"))], settings: CoreSettings(), now: now)
        persisted = try! AtomicJSON.decoder().decode([String: LimitEngine.PersistedProvider].self, from: Data(contentsOf: stateURL))["sol"]!.secondary!
        XCTAssertEqual(persisted.percent, 50, accuracy: 0.001)
    }

    func testB5OldStateWithoutSourceUsesObservedTime() {
        let stateURL = makeTempDir().appendingPathComponent("limits.json")
        let e = LimitEngine(stateURL: stateURL)
        _ = e.ingestTransitions(readings: [RateLimitReading(providerId: "grok-code", observedAt: now.addingTimeInterval(-3600), primary: nil,
            secondary: RateLimitWindowReading(usedPercent: 2, windowMinutes: 10080, resetsAt: now.addingTimeInterval(3600)))], settings: CoreSettings(), now: now)
        var object = try! JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
        var provider = object["grok-code"] as! [String: Any]
        var weekly = provider["secondary"] as! [String: Any]
        weekly.removeValue(forKey: "sourceObservedAt")
        provider["secondary"] = weekly
        object["grok-code"] = provider
        try! JSONSerialization.data(withJSONObject: object).write(to: stateURL)
        let migrated = LimitEngine(stateURL: stateURL)
        let state = migrated.limitState(providerId: "grok-code", ledger: UsageLedger(fileURL: nil), settings: CoreSettings(), now: now)
        XCTAssertEqual(state.weekly.observedAt, now.addingTimeInterval(-3600))
    }

    func testB6MissingSourceFallsBackToObservedTime() {
        let observed = now.addingTimeInterval(-3600), e = LimitEngine(stateURL: nil)
        _ = e.ingestTransitions(readings: [RateLimitReading(providerId: "grok-code", observedAt: observed, primary: nil,
            secondary: RateLimitWindowReading(usedPercent: 2, windowMinutes: 10080, resetsAt: now.addingTimeInterval(3600)))], settings: CoreSettings(), now: now)
        let state = e.limitState(providerId: "grok-code", ledger: UsageLedger(fileURL: nil), settings: CoreSettings(), now: now)
        XCTAssertEqual(state.weekly.observedAt, observed)
        XCTAssertEqual(state.weekly.confidence, .high)
    }

    func testA9TimestampParserAcceptsFractionFreeOffsetsAndRejectsGarbage() {
        let good = writeLog([billing("20", ts: "2026-12-05T23:33:45Z"), billing("21", ts: "2026-12-05T23:33:45+08:00")])
        let bad = writeLog([billing("22", ts: "garbage")])
        let zOnly = writeLog([billing("19", ts: "2026-12-05T23:33:45Z")])
        XCTAssertEqual(GrokCodeAdapter.readWeeklyCreditsUsage(from: [zOnly])!.sourceObservedAt, date("2026-12-05T23:33:45Z"))
        XCTAssertEqual(GrokCodeAdapter.readWeeklyCreditsUsage(from: [good])!.sourceObservedAt, date("2026-12-05T15:33:45Z"))
        XCTAssertNil(GrokCodeAdapter.readWeeklyCreditsUsage(from: [bad])!.sourceObservedAt)
    }

    func testA10DateZeroFallsBackWithoutSuffixAndSymlinkReadUsesTarget() {
        let source = info(short: "0.0.0", channel: "source")
        XCTAssertEqual(GrokKillIdentity.current(info: source, executableModified: Date(timeIntervalSince1970: 0)), "0.0.0")
        let target = makeTempDir().appendingPathComponent("target"), link = makeTempDir().appendingPathComponent("link")
        try! Data("x".utf8).write(to: target)
        try! FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_765_000_000)], ofItemAtPath: target.path)
        let values = try! link.resolvingSymlinksInPath().resourceValues(forKeys: [.contentModificationDateKey])
        XCTAssertEqual(GrokKillIdentity.current(info: source, executableModified: values.contentModificationDate), "0.0.0+1765000000")
    }
}
