import Foundation
import SQLite3
@testable import UsageCore
@testable import PetCore

// Checked arithmetic。每個無效輸入都要同時滿足三件事:行程不終止、結果標為無效、沒有任何介面印出合法的 0。

private let T0 = Date(timeIntervalSince1970: 1_798_038_000)   // 2026-12-23T15:00:00Z
private let allTime = DateInterval(start: Date(timeIntervalSince1970: 0), end: T0)

private func event(_ id: String, _ tokens: TokenBreakdown, provider: String = "claude-code", model: String? = "unpriced-x",
                   project: String = "p", secondsAgo: Double = 600, cost: Double? = nil, speed: String? = nil) -> UsageEvent {
    UsageEvent(id: id, providerId: provider, projectId: "/s/" + project, projectName: project, modelId: model,
               timestamp: T0.addingTimeInterval(-secondsAgo), tokens: tokens, sourceKind: "k", providerCostUSD: cost, speed: speed)
}

private func ledger(_ events: [UsageEvent]) -> UsageLedger {
    let l = UsageLedger(fileURL: nil); l.append(events); return l
}

private func registry(_ input: Double, _ output: Double, cacheRead: Double? = nil, fast: FastRates? = nil) -> PricingRegistry {
    PricingRegistry(entries: [ModelPrice(providerId: "claude-code", modelId: "m", displayName: "m", inputPerMillion: input,
                                         outputPerMillion: output, cacheReadPerMillion: cacheRead, effectiveFrom: "x", source: "x", fast: fast)])
}

private final class ResultBox<T>: @unchecked Sendable { var value: T? }
private func sync<T>(_ body: @escaping () async -> T) -> T {
    let sem = DispatchSemaphore(value: 0), box = ResultBox<T>()
    Task { box.value = await body(); sem.signal() }
    sem.wait()
    return box.value!
}

private func coordinator(_ events: [UsageEvent], budget: Int? = nil) -> UsageCoordinator {
    let dir = makeTempDir()
    UsageLedger(fileURL: dir.appendingPathComponent("ledger.jsonl")).append(events)
    return UsageCoordinator(dataDir: dir, settings: CoreSettings(retentionDays: 36_500, claudeFiveHourTokenBudget: budget, claudeWeeklyTokenBudget: budget),
                            adapters: [ClaudeCodeAdapter(roots: [dir], statuslineFiles: [], planConfigFiles: [])], readOnly: true)
}

/// 每案在獨立子行程執行:未受檢的運算會以 trap 終止行程,在同一行程內無法觀察。exit 0 = 結果如預期。
enum CheckedArithmeticChild {
    private static let maxPlusOne = [event("a", TokenBreakdown(input: .max)), event("b", TokenBreakdown(input: 1))]
    private static let single = [event("a", TokenBreakdown(input: .max))]

    static let cases: [(String, () -> Bool)] = [
        ("ledger-sum", { !ledger(maxPlusOne).totals(in: allTime).total.isValid }),
        ("event-total", { !TokenBreakdown(input: .max, output: 1).total.isValid }),
        ("cache-write", { !TokenBreakdown(cacheWrite5m: .max, cacheWrite1h: 1).cacheWrite.isValid }),
        ("unknown-model-tokens", { !registry(1, 1).cost(of: maxPlusOne).unknownModelTokens.isValid }),
        ("project-and-model-rows", {
            let r = ledger(maxPlusOne).projectSummariesWithModels(in: allTime, pricing: registry(1, 1))
            return !r.projects[0].tokens.total.isValid && r.projects[0].shareOfPeriod == nil
        }),
        ("hour-and-day-buckets", {
            let l = ledger(maxPlusOne)
            return !l.hourlyBuckets(in: allTime)[0].tokens.isValid && !l.dailyBuckets(in: allTime)[0].tokens.isValid
        }),
        ("dashboard-and-report", {
            let c = coordinator(maxPlusOne)
            let d = sync { await c.dashboard(now: T0) }
            return !d.todayTotals.total.isValid && ReportGenerator.generateHTML(sync { await c.reportData(kind: .today, now: T0) }).contains("invalid")
        }),
        ("status-near-int-max", {   // 單筆 Int.max 是可表示的合法數字:速率顯示不得 trap,也不得變成無效
            let d = sync { await coordinator(single).dashboard(now: T0) }
            return StatusRenderer.statusText(dashboard: d, headline: "h", full: false, now: T0).contains("today: 9,223,372.04T tokens")
        }),
        ("codex-negative-then-max", { SourceFixtures.codex(["-1", "\(Int.max)"]).events.isEmpty }),
        ("codex-stored-extreme-without-baseline", {   // 沒有基準標記時,存下的(極端)數字不參與相減:差額就是目前值
            let stored = ["in": "\(Int.min)", "cached": "\(Int.min)", "out": "\(Int.min)"]
            return [stored, stored.merging(["baseline": "0"]) { $1 }].allSatisfy { context in
                SourceFixtures.codex(["7"], context: context).events.map { $0.tokens.total.value } == [7]
            }
        }),
        ("grok-negative-then-max", { SourceFixtures.grok(["-1", "\(Int.max)"]).events.isEmpty }),
        ("grok-1e19", { SourceFixtures.grok(["1e19", "-1e19"]).events.isEmpty }),
        ("claude-int-max", { SourceFixtures.claude(["\"input_tokens\":\(Int.max),\"output_tokens\":1"]).events.isEmpty }),
        ("claude-cache-creation", { SourceFixtures.claude(["\"cache_creation\":{\"ephemeral_5m_input_tokens\":\(Int.max),\"ephemeral_1h_input_tokens\":1}"]).events.isEmpty }),
        ("reset-countdown", { ResetLabel.countdown(to: Date(timeIntervalSince1970: 1e20), now: T0) == "—" }),
    ]

    static func run(_ name: String) -> Never { exit(cases.first { $0.0 == name }.map { $0.1() ? 0 : 3 } ?? 64) }
}

/// 合成的 provider 紀錄(數字以原始 JSON 文字寫入)。
enum SourceFixtures {
    private static func scan(_ adapter: ProviderAdapter, _ state: ScanState) -> (events: [UsageEvent], readings: [RateLimitReading], parseErrors: Int, state: ScanState) {
        let (r, s) = try! adapter.refreshUsage(state: state)
        return (r.events, r.rateLimits, r.parseErrors, s)
    }
    private static func write(_ lines: [String], _ path: String) -> URL {
        let root = makeTempDir(), url = root.appendingPathComponent(path)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return root
    }
    static func codexLine(_ total: String, limits: String = "null") -> String {
        "{\"type\":\"event_msg\",\"timestamp\":\"2026-12-23T14:50:00Z\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":\(total)}},\"rate_limits\":\(limits)}}"
    }
    static func codex(_ totals: [String], limits: String = "null", context: [String: String]? = nil) -> (events: [UsageEvent], readings: [RateLimitReading], parseErrors: Int, state: ScanState) {
        let root = write(totals.map { codexLine($0, limits: limits) }, "rollout-a.jsonl")
        var state = ScanState()
        if let context {
            let path = JSONLScanner.listFiles(root: root, pathExtension: "jsonl").files[0].url.path
            state.files[path] = FileScanMark(offset: 0, size: 0, context: context)
        }
        return scan(CodexAdapter(roots: [root]), state)
    }
    static func grok(_ totals: [String], timestamps: [String]? = nil, context: [String: String]? = nil) -> (events: [UsageEvent], readings: [RateLimitReading], parseErrors: Int, state: ScanState) {
        let lines = totals.enumerated().map { i, t in
            "{\"timestamp\":\(timestamps?[i] ?? "\(1_798_037_000 + i)"),\"params\":{\"_meta\":{\"totalTokens\":\(t),\"eventId\":\"e\(i)\"}}}"
        }
        let root = write(lines, "%2Fs/u/updates.jsonl")
        var state = ScanState()
        if let context {
            let path = JSONLScanner.listFiles(root: root, pathExtension: "jsonl").files[0].url.path
            state.files[path] = FileScanMark(offset: 0, size: 0, context: context)
        }
        return scan(GrokCodeAdapter(roots: [root], billingLogFiles: []), state)
    }
    static func claude(_ usages: [String]) -> (events: [UsageEvent], readings: [RateLimitReading], parseErrors: Int, state: ScanState) {
        let lines = usages.enumerated().map { i, u in
            "{\"type\":\"assistant\",\"timestamp\":\"2026-12-23T14:50:00Z\",\"message\":{\"id\":\"m\(i)\",\"model\":\"m\",\"usage\":{\(u),\"input_tokens_marker\":0}}}"
        }
        return scan(ClaudeCodeAdapter(roots: [write(lines, "s.jsonl")], statuslineFiles: [], planConfigFiles: []), ScanState())
    }
    static func statusline(_ fiveHour: String) -> URL {
        write(["{\"rate_limits\":{\"five_hour\":\(fiveHour),\"seven_day\":{\"used_percentage\":12}}}"], "sl.json").appendingPathComponent("sl.json")
    }
}

final class CheckedAmountsTests: XCTestCase {
    func testBoundaryCasesDoNotTerminateTheProcess() throws {
        for (name, _) in CheckedArithmeticChild.cases {
            let p = Process()
            p.executableURL = Bundle.main.executableURL
            var env = ProcessInfo.processInfo.environment
            env["AIPET_CHECKED_CHILD"] = name
            p.environment = env
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            XCTAssertTrue(p.terminationReason == .exit && p.terminationStatus == 0,
                          "\(name): \(p.terminationReason == .exit ? "exit" : "signal") \(p.terminationStatus)")
        }
        fflush(stdout)   // 後面的測試若因回歸而 trap,這裡的失敗紀錄仍要留在輸出中
    }

    func testCheckedIntAdditionBoundaries() {
        let m = CheckedInt(.max)
        XCTAssertEqual((CheckedInt(.max - 1) + 1).value, Int.max)
        XCTAssertEqual((m + 0).value, Int.max)
        for (a, b) in [(m, 1), (1, m), (m, m), (CheckedInt(-1), m), (m, CheckedInt(-1)), (CheckedInt(-5), 5), (.invalid, 0), (0, .invalid), (CheckedInt(.min), 7)] as [(CheckedInt, CheckedInt)] {
            XCTAssertNil((a + b).value, "\(a.raw) + \(b.raw)")
        }
        XCTAssertEqual((CheckedInt(1 << 53) + 1).value, 9_007_199_254_740_993, "2^53 以上仍是精確整數")
        var n: CheckedInt = 3; n += 4
        XCTAssertEqual(n, 7)
        XCTAssertNil(CheckedInt(-1).value)
        XCTAssertEqual([CheckedInt]().reduce(0, +), 0)
    }

    func testCheckedIntSumIsOrderIndependent() {
        for (parts, expected) in [([Int.max - 2, 1, 1], Int.max as Int?), ([Int.max - 1, 1, 1], nil), ([-1, 1, Int.max], nil), ([0, 0, 0], 0)] {
            for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
                XCTAssertEqual(order.map { CheckedInt(parts[$0]) }.reduce(0, +).value, expected, "\(parts) \(order)")
            }
        }
    }

    /// 「有沒有用量」的判斷不得把無效當成零;排序是全序(無效最大)。
    func testInvalidIsNeverZeroInComparisons() {
        for bad in [CheckedInt.invalid, CheckedInt(-1), CheckedInt(.max) + 1] {
            XCTAssertTrue(bad > 0 && bad != 0 && !(bad <= 0) && bad > CheckedInt(.max))
            XCTAssertEqual("\(bad)", "invalid")
        }
        for bad in [CheckedDouble.invalid, CheckedDouble(-1), CheckedDouble(.infinity), CheckedDouble(-.infinity), CheckedDouble(.nan)] {
            XCTAssertTrue(bad > 0 && bad != 0 && !(bad < 0.005) && bad == .invalid && bad.hashValue == CheckedDouble.invalid.hashValue)
            XCTAssertEqual("\(bad)", "invalid")
        }
        XCTAssertEqual([CheckedInt.invalid, 5, 0].sorted(), [0, 5, .invalid])
        XCTAssertEqual("\(CheckedInt(42))", "42")
    }

    func testCheckedDoubleBoundaries() {
        let big = CheckedDouble(.greatestFiniteMagnitude)
        XCTAssertNil((big + big).value, "溢位成 inf 是無效,不是金額")
        XCTAssertEqual((big + 0).value, .greatestFiniteMagnitude)
        for bad in [Double.nan, .infinity, -.infinity, -1, -5e-324] {
            XCTAssertNil(CheckedDouble(bad).value, "\(bad)")
            XCTAssertNil((CheckedDouble(bad) + 1).value); XCTAssertNil((1 + CheckedDouble(bad)).value)
        }
        XCTAssertEqual(CheckedDouble(-0.0).value?.bitPattern, (-0.0).bitPattern, "−0.0 是零,位元不變")
        XCTAssertTrue(CheckedDouble(-0.0) == 0)
        XCTAssertEqual((CheckedDouble(5e-324) + CheckedDouble(5e-324)).value, 1e-323, "次正規數照常相加")
        XCTAssertNil((CheckedDouble(1) + CheckedDouble(-1)).value, "單筆有效加單筆無效 = 無效")
    }

    /// 有效輸入:受檢加法與原本的 Int / Double 逐位元相同。
    func testValidArithmeticIsBitIdenticalToPlainTypes() {
        var seed: UInt64 = 0x5DEECE66D
        func next() -> UInt64 { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return seed }
        var plain = 0, checked: CheckedInt = 0, plainUSD = 0.0, checkedUSD: CheckedDouble = 0
        for _ in 0..<20_000 {
            let n = Int(next() >> (next() % 40 + 16)), usd = Double(next() >> 11) * pow(10, Double(next() % 30) - 25)
            plain += n; checked += CheckedInt(n); plainUSD += usd; checkedUSD += CheckedDouble(usd)
            guard checked.value == plain, checkedUSD.value?.bitPattern == plainUSD.bitPattern else {
                return XCTAssertTrue(false, "diverged at \(n) / \(usd)")
            }
        }
        XCTAssertEqual(checked.value, plain)
        XCTAssertEqual(checkedUSD.value?.bitPattern, plainUSD.bitPattern)
    }

    /// 持久化格式不變:JSON 與先前的 Int / Double 相同;舊列的負值原樣來回;非有限金額拒絕編碼。
    func testCodingKeepsPersistedBytes() throws {
        let row = #"{"id":"a","providerId":"p","sourceKind":"k","timestamp":"2026-12-23T14:50:00Z","tokens":{"cacheRead":0,"cacheWrite1h":0,"cacheWrite5m":0,"cacheWriteUnknown":7,"input":-5,"output":9223372036854775807}}"#
        let e = try AtomicJSON.decoder().decode(UsageEvent.self, from: Data(row.utf8))
        XCTAssertEqual(String(decoding: try AtomicJSON.encoder().encode(e), as: UTF8.self), row)
        XCTAssertFalse(e.tokens.input.isValid); XCTAssertEqual(e.tokens.output.value, Int.max)
        let cost = CostResult(knownUSD: 1.5, unknownModelTokens: 2, isEstimated: true, providerReportedUSD: 0.25)
        XCTAssertEqual(String(decoding: try AtomicJSON.encoder().encode(cost), as: UTF8.self),
                       #"{"isEstimated":true,"knownUSD":1.5,"providerReportedUSD":0.25,"unknownModelTokens":2}"#)
        XCTAssertNil(try? AtomicJSON.encoder().encode(CostResult(knownUSD: .invalid)), "無效金額不得寫成數字")
        for bad in ["\"5\"", "5.5", "1e19", "null", "true"] {
            XCTAssertNil(try? JSONDecoder().decode([CheckedInt].self, from: Data("[\(bad)]".utf8)), bad)
        }
    }

    /// 帳本常駐十萬筆以上事件:受檢型別不得加大每事件的大小。
    func testCheckedTypesKeepTheMemoryLayout() {
        XCTAssertEqual(MemoryLayout<CheckedInt>.stride, MemoryLayout<Int>.stride)
        XCTAssertEqual(MemoryLayout<CheckedDouble>.stride, MemoryLayout<Double>.stride)
        XCTAssertEqual(MemoryLayout<TokenBreakdown>.stride, 6 * MemoryLayout<Int>.stride)
    }
}

final class CheckedAggregationTests: XCTestCase {
    private let bad: [(String, [UsageEvent])] = [
        ("max+1", [event("a", TokenBreakdown(input: .max)), event("b", TokenBreakdown(input: 1))]),
        ("total overflow", [event("a", TokenBreakdown(input: .max, output: 1))]),
        ("negative then max", [event("a", TokenBreakdown(input: -1)), event("b", TokenBreakdown(input: .max))]),
        ("negative cancels", [event("a", TokenBreakdown(input: -5)), event("b", TokenBreakdown(input: 5))]),
        ("negative cancels inside one event", [event("a", TokenBreakdown(input: -5, output: 5))]),
    ]

    func testLedgerAggregatesFlagInvalidUsage() {
        for (name, events) in bad {
            let l = ledger(events), p = registry(1, 1)
            XCTAssertFalse(l.totals(in: allTime).total.isValid, name)
            XCTAssertFalse(l.burnRatePerHour(now: T0).isValid, name)
            let hour = l.hourlyBuckets(in: allTime)[0], day = l.dailyBuckets(in: allTime, pricing: p)[0]
            XCTAssertFalse(hour.tokens.isValid || hour.byProvider["claude-code"]!.isValid, name)
            XCTAssertFalse(day.tokens.isValid || day.byProvider["claude-code"]!.isValid || day.cost.isValid, name)
            let (projects, models) = l.projectSummariesWithModels(in: allTime, pricing: p)
            XCTAssertFalse(projects[0].tokens.total.isValid || projects[0].cost.isValid || projects[0].shareOfPeriod != nil, name)
            XCTAssertFalse(models["/s/p"]![0].tokens.total.isValid, name)
            XCTAssertFalse(l.modelSummaries(in: allTime, pricing: p)[0].cost.unknownModelTokens.isValid, name)
            XCTAssertFalse(LimitEngine.fiveHourBlock(events: events, now: T0)!.tokens.isValid, name)
            let c = coordinator(events)
            XCTAssertFalse(sync { await c.projectPage(range: allTime) }.totals.total.isValid, name)
            XCTAssertFalse(sync { await c.modelPage(range: allTime, now: T0) }.totals.total.isValid, name)
            XCTAssertFalse(sync { await c.trendsData(days: 7, now: T0) }.thisWeekTokens.isValid, name)
        }
    }

    /// 正向對照:真正的零用量與零價格仍是合法的 0,不得被標成無效。
    func testEmptyAndZeroUsageStayValidZero() {
        XCTAssertEqual(ledger([]).totals(in: allTime).total.value, 0)
        XCTAssertEqual(ledger([]).burnRatePerHour(now: T0).value, 0)
        let free = ledger([event("a", TokenBreakdown(input: 1000), model: "m")]).modelSummaries(in: allTime, pricing: registry(0, -0.0))[0]
        XCTAssertEqual(free.cost.knownUSD.value, 0)
        XCTAssertEqual(ReportGenerator.costDisplay(free.cost).value, "$0.00")
        XCTAssertEqual(ReportGenerator.fmtTokens(CheckedInt(0)), "0")
        let d = sync { await coordinator([]).dashboard(now: T0) }
        XCTAssertTrue(StatusRenderer.statusText(dashboard: d, headline: "h", full: false, now: T0).contains("today: 0 tokens, ~$0.00"))
        XCTAssertFalse(d.dataQuality.contains { $0.hasPrefix("usage totals invalid") })
    }

    func testInvalidEventAffectsOnlyTotalsThatContainIt() {
        let events = [event("a", TokenBreakdown(input: 100), provider: "codex", project: "good"),
                      event("b", TokenBreakdown(input: -5), project: "bad"),
                      event("c", TokenBreakdown(input: 40), project: "bad", secondsAgo: 3 * 86_400)]
        let l = ledger(events)
        XCTAssertEqual(l.totals(in: allTime, providerId: "codex").total.value, 100)
        let projects = l.projectSummaries(in: allTime, pricing: registry(1, 1))
        XCTAssertEqual(projects.map(\.projectName), ["bad", "good"], "無效列排最前,不會沉到清單底部")
        XCTAssertEqual(projects[1].tokens.total.value, 100)
        XCTAssertEqual(l.dailyBuckets(in: allTime).map(\.tokens.isValid), [true, false], "只有含無效事件的那一天無效")
        XCTAssertEqual(ReportGenerator.rowShares(rows: projects.map { $0.tokens.total }, periodTotal: l.totals(in: allTime).total, scale: 100), [.invalid, .invalid])
        XCTAssertEqual(ReportGenerator.milleLabel(CheckedInt.invalid, nonZero: true), "—")
    }

    func testInvalidRatesAndAmountsMakeTheCostInvalid() {
        let e = event("a", TokenBreakdown(input: 1_000_000, output: 200_000, cacheRead: 10), model: "m")
        for (name, r) in [("negative", registry(-5, 25)), ("negative that would cancel to $0", registry(-5, 25, cacheRead: 0)), ("nan", registry(.nan, 1)),
                          ("inf", registry(1, .infinity)), ("negative cache rate", registry(1, 1, cacheRead: -1))] {
            XCTAssertFalse(r.cost(of: e).knownUSD.isValid, name)
            XCTAssertEqual(ReportGenerator.costDisplay(r.cost(of: e)).value, "invalid", name)
        }
        let unusedOutput = event("b", TokenBreakdown(input: 1), model: "m")
        XCTAssertFalse(registry(1, -1).cost(of: unusedOutput).knownUSD.isValid, "必備費率壞掉的價目列不可信")
        XCTAssertTrue(registry(1, 1, cacheRead: -1).cost(of: unusedOutput).knownUSD.isValid, "沒用到的 cache 費率不影響")
        let fast = event("c", TokenBreakdown(input: 1), model: "m", speed: "fast")
        XCTAssertFalse(registry(1, 1, fast: FastRates(inputPerMillion: -1, outputPerMillion: 1)).cost(of: fast).knownUSD.isValid)
        let huge = event("d", TokenBreakdown(input: 1_000_000_000), model: "m")
        XCTAssertFalse(registry(1e308, 1).cost(of: [huge, huge]).knownUSD.isValid, "溢位")
        XCTAssertEqual(registry(5, 25).cost(of: e).knownUSD.value?.bitPattern, (1.0 * 5 + 0.2 * 25).bitPattern)
        XCTAssertEqual(registry(5e-324, 0).cost(of: unusedOutput).knownUSD.value, 0, "次正規費率:合法,結果下溢為 0")
    }

    /// 無效的 provider 回報成本:有 token 時沿用既有政策(走 registry,誠實標未定價);cost-only 事件不得變成 $0。
    func testInvalidReportedCostNeverReadsAsZero() {
        for bad in [-3.0, .nan, .infinity] {
            let costOnly = registry(1, 1).cost(of: event("a", TokenBreakdown(), provider: "opencode", model: nil, cost: bad))
            XCTAssertFalse(costOnly.isValid, "\(bad)")
            let withTokens = registry(1, 1).cost(of: event("b", TokenBreakdown(input: 10), provider: "opencode", cost: bad))
            XCTAssertEqual(withTokens.unknownModelTokens.value, 10, "\(bad)")
        }
        let zero = registry(1, 1).cost(of: event("c", TokenBreakdown(), provider: "opencode", model: nil, cost: 0))
        XCTAssertTrue(zero.isValid && zero.knownUSD == 0)
    }

    /// 某個快取類別沒有費率(或寫入的 TTL 未知)時,合法的數量照舊只讓金額成為估計;無效的數量則讓金額無效,
    /// 不得因為這一類沒被計價就消失在一個看似合法的金額裡。
    func testInvalidCountsWithoutARateMakeTheCostInvalid() {
        let r = registry(3, 15)   // 沒有任何快取費率
        let kinds: [(String, (Int) -> TokenBreakdown)] = [
            ("cacheRead", { TokenBreakdown(input: 1_000_000, cacheRead: $0) }),
            ("cacheWrite5m", { TokenBreakdown(input: 1_000_000, cacheWrite5m: $0) }),
            ("cacheWrite1h", { TokenBreakdown(input: 1_000_000, cacheWrite1h: $0) }),
            ("cacheWriteUnknown", { TokenBreakdown(input: 1_000_000, cacheWriteUnknown: $0) }),
        ]
        for (name, tokens) in kinds {
            let bad = r.cost(of: event("a", tokens(-5), model: "m"))
            XCTAssertFalse(bad.knownUSD.isValid, name)
            XCTAssertEqual(ReportGenerator.costDisplay(bad).value, "invalid", name)
            let ok = r.cost(of: event("b", tokens(5), model: "m"))
            XCTAssertEqual(ok.knownUSD.value, 3.0, name)   // 1,000,000 input × $3/M;5 個快取 token 沒有費率,不計
            XCTAssertTrue(ok.isEstimated, name)
        }
    }

    /// 報告的「用量無效」說明只看報告期間本身,不沿用 dashboard(今天)的說明。
    func testReportNoteFollowsTheReportPeriod() {
        let threeDaysAgo = 3 * 86_400.0
        let c = coordinator([event("bad", TokenBreakdown(input: -5)), event("good", TokenBreakdown(input: 100), secondsAgo: threeDaysAgo)])
        let goodDay = Calendar.current.dateInterval(of: .day, for: T0.addingTimeInterval(-threeDaysAgo))!
        let today = sync { await c.reportData(kind: .today, now: T0) }
        XCTAssertTrue(today.dataQuality.contains(UsageCoordinator.invalidTotalsNote), "\(today.dataQuality)")
        let valid = sync { await c.reportData(kind: .range(goodDay, title: "t"), now: T0) }
        XCTAssertFalse(valid.dataQuality.contains(UsageCoordinator.invalidTotalsNote), "\(valid.dataQuality)")
        XCTAssertEqual(valid.totals.total.value, 100)
        let both = sync { await c.reportData(kind: .range(DateInterval(start: goodDay.start, end: T0), title: "t"), now: T0) }
        XCTAssertTrue(both.dataQuality.contains(UsageCoordinator.invalidTotalsNote), "\(both.dataQuality)")
    }

    func testBundledPricesAreAllValid() {
        let prices = PricingRegistry.loadDefault(overridesURL: nil).entries + PricingRegistry.builtInDefaults
        XCTAssertGreaterThan(prices.count, 50)
        for p in prices {
            let rates = [p.inputPerMillion, p.outputPerMillion, p.cacheReadPerMillion, p.cacheWrite5mPerMillion, p.cacheWrite1hPerMillion,
                         p.fast?.inputPerMillion, p.fast?.outputPerMillion, p.fast?.cacheReadPerMillion, p.fast?.cacheWrite5mPerMillion, p.fast?.cacheWrite1hPerMillion]
            // 判準獨立於受檢型別:有限且非負;受檢型別的判定必須與之一致。
            XCTAssertTrue(rates.compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 }, p.id)
            XCTAssertTrue(rates.compactMap { $0 }.allSatisfy { CheckedDouble($0).isValid }, p.id)
        }
    }

    /// 所有文字介面:無效的今日用量必須印出無效字樣,不得印成「0 tokens」。這些 fixture 的模型沒有價目,
    /// 金額欄的 $0.00 是「已定價部分」,一律帶著未定價／部分標記(`+`、`(partial)`、`+invalid tokens unpriced`),
    /// 不會單獨呈現成合法的 $0.00;金額本身無效時印出無效字樣(最後一段)。
    func testEveryTextConsumerShowsInvalidInsteadOfZero() throws {
        for (name, events) in bad {
            let c = coordinator(events, budget: 1000)
            let d = sync { await c.dashboard(now: T0) }
            let status = StatusRenderer.statusText(dashboard: d, headline: "h", full: false, now: T0)
            XCTAssertTrue(status.contains("today: invalid tokens, ~$0.00 (+invalid tokens unpriced)"), "\(name): \(status)")
            XCTAssertTrue(status.contains("burn: invalid/h") && status.contains("Usage totals invalid"), name)
            XCTAssertTrue(status.contains("5h: invalid tokens"), name)
            let html = ReportGenerator.generateHTML(sync { await c.reportData(kind: .today, now: T0) })
            XCTAssertTrue(html.contains(#"<div class="k">Total tokens</div><div class="v">invalid</div>"#), name)
            XCTAssertTrue(html.contains(#"<div class="k">Estimated cost</div><div class="v">$0.00+ (partial)</div>"#), name)
            XCTAssertTrue(html.contains(#"<td class="barcell"></td><td class="val">invalid</td>"#), name)
            let diag = DiagnosticReport.collect(dashboard: d, sourceStates: [], settings: CoreSettings(),
                                                app: DiagnosticAppInfo(version: nil, channel: nil, os: "1"), now: T0)
            XCTAssertTrue(diag.quality.contains { $0.code == "usageTotalsInvalid" }, name)
            // 逐 fixture 手寫:無效的欄位是 nil(不是 0);合法的欄位照實(包括真正的 0)
            let expectedDiag: [String: [Int?]] = ["max+1": [nil, 0, 0], "total overflow": [Int.max, 1, 0], "negative then max": [nil, 0, 0],
                                                  "negative cancels": [nil, 0, 0], "negative cancels inside one event": [nil, 5, 0]]
            let p = diag.providers[0]
            XCTAssertEqual([p.input, p.output, p.cache], expectedDiag[name] ?? [-1], name)
            XCTAssertTrue(MoodEngine.evaluate(dashboard: d, pet: PetStateData(now: T0), warnThreshold: 80, now: T0).summary.contains("burn invalid/h"), name)
            XCTAssertEqual(ReportGenerator.costDisplay(d.todayCost).value, "Pricing unavailable", name)
        }
        // 金額本身無效
        let c = coordinator([event("a", TokenBreakdown(), provider: "opencode", model: nil, cost: -3)])
        let d = sync { await c.dashboard(now: T0) }
        XCTAssertTrue(StatusRenderer.statusText(dashboard: d, headline: "h", full: false, now: T0).contains("today: 0 tokens, ~invalid"))
        XCTAssertTrue(ReportGenerator.generateHTML(sync { await c.reportData(kind: .today, now: T0) })
            .contains(#"<div class="k">Estimated cost</div><div class="v">invalid</div>"#))
    }

    func testLimitsDoNotTurnInvalidUsageIntoAPercentOrProjection() throws {
        var s = CoreSettings(retentionDays: 36_500, claudeFiveHourTokenBudget: 1000, claudeWeeklyTokenBudget: 1000)
        for (name, events) in bad {
            let st = LimitEngine(stateURL: nil).limitState(providerId: "claude-code", ledger: ledger(events), settings: s, now: T0)
            XCTAssertTrue(st.fiveHour.usedPercent == nil && st.weekly.usedPercent == nil && st.projectedExhaustionAt == nil, name)
            XCTAssertEqual(st.fiveHour.usedTokens, .invalid, name)
            XCTAssertEqual(EstimateRowText.render(window: st.weekly, kind: .weekly, now: T0).main, "invalid tokens", name)
        }
        // 無效的區塊用量不落地成任何數字:先存一個合法值,再記一次無效 → 狀態檔照常寫出,用量欄位被移除(不是 0,也不是舊值)
        let url = makeTempDir().appendingPathComponent("limits-state.json")
        let engine = LimitEngine(stateURL: url)
        _ = engine.noteEstimatedBlock(providerId: "claude-code", blockEnd: T0, blockTokens: 500, now: T0)
        let before = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(before.contains("\"estimatedBlockTokens\":500"), before)
        _ = engine.noteEstimatedBlock(providerId: "claude-code", blockEnd: T0, blockTokens: .invalid, now: T0)
        let after = try Data(contentsOf: url)
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: after), "狀態檔必須仍可解碼")
        let text = String(decoding: after, as: UTF8.self)
        XCTAssertTrue(text.contains("estimatedBlockEnd") && !text.contains("estimatedBlockTokens"), text)
        // 極端但合法的預算:倒數不得 trap
        s.claudeFiveHourTokenBudget = .max
        let st = LimitEngine(stateURL: nil).limitState(providerId: "claude-code", ledger: ledger([event("a", TokenBreakdown(input: 1_100))]), settings: s, now: T0)
        XCTAssertEqual(ResetLabel.countdown(to: st.projectedExhaustionAt, now: T0), "—")
        s.claudeFiveHourTokenBudget = .min
        XCTAssertEqual(LimitEngine(stateURL: nil).limitState(providerId: "claude-code", ledger: ledger([event("a", TokenBreakdown(input: 1_100))]), settings: s, now: T0).projectedExhaustionAt, T0)
    }

    func testFeedingIgnoresInvalidUsage() {
        let f = FeedingEngine(stateURL: nil, now: T0)
        f.tick(now: T0, activeMinutesToday: 0, tokensToday: 5_000)
        f.tick(now: T0, activeMinutesToday: 0, tokensToday: .invalid)
        XCTAssertEqual(f.state.xpFromTokensToday, 5, accuracy: 1e-9)
        XCTAssertEqual(f.state.xp, 5, accuracy: 1e-9)
    }

    /// 受檢值的唯一出口是 `value`;任何原始碼都不得把無效補成 0。
    func testNoSourceDefaultsACheckedValueToZero() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var scanned = 0, hits: [String] = []
        for module in ["UsageCore", "PetCore", "AIPetUsage", "aipet"] {
            for (url, _) in JSONLScanner.listFiles(root: sources.appendingPathComponent(module), pathExtension: "swift").files {
                scanned += 1
                let text = try String(contentsOf: url, encoding: .utf8)
                for line in text.split(separator: "\n") where line.range(of: #"\.value\s*\?\?\s*-?0"#, options: .regularExpression) != nil {
                    hits.append("\(url.lastPathComponent): \(line)")
                }
            }
        }
        XCTAssertGreaterThan(scanned, 60)
        XCTAssertEqual(hits, [])
    }
}

final class SourceValueTests: XCTestCase {
    func testSourceRanges() {
        for ok in [nil, 0, 1, (1 << 53) - 1, 1 << 53] { XCTAssertTrue(SourceValue.isValidCount(ok)) }
        for bad in [-1, (1 << 53) + 1, Int.max, Int.min] { XCTAssertFalse(SourceValue.isValidCount(bad), "\(bad)") }
        for ok in [0.0, 253_402_300_799] { XCTAssertNotNil(SourceValue.date(Date(timeIntervalSince1970: ok))) }
        for bad in [-1, 253_402_300_800, 1e20, -1e20, .nan, .infinity] { XCTAssertNil(SourceValue.date(Date(timeIntervalSince1970: bad)), "\(bad)") }
    }

    func testClaudeInvalidCountsAreRejectedNotZeroed() {
        let good = "\"input_tokens\":10,\"output_tokens\":1"
        for bad in ["\"input_tokens\":-5,\"output_tokens\":5", "\"input_tokens\":-5,\"output_tokens\":3", "\"input_tokens\":1,\"cache_creation_input_tokens\":-7",
                    "\"input_tokens\":\((1 << 53) + 1)", "\"input_tokens\":1,\"cache_creation\":{\"ephemeral_1h_input_tokens\":-1}"] {
            let r = SourceFixtures.claude([good, bad, good])
            XCTAssertEqual(r.events.map { $0.tokens.total.value }, [11, 11], bad)
            XCTAssertEqual(r.parseErrors, 1, bad)
        }
        let zero = SourceFixtures.claude(["\"input_tokens\":0,\"output_tokens\":0", "\"input_tokens\":\(1 << 53)"])
        XCTAssertEqual(zero.events.map { $0.tokens.total.value }, [1 << 53], "零用量照舊略過、不算錯誤;2^53 仍合法")
        XCTAssertEqual(zero.parseErrors, 0)
    }

    func testCodexInvalidCumulativeLeavesTheBaselineUntouched() {
        for bad in ["-5", "\((1 << 53) + 1)", "\(Int.max)"] {
            let r = SourceFixtures.codex(["100", bad, "130"])
            XCTAssertEqual(r.events.map { $0.tokens.input.value }, [100, 30], bad)   // base:-5 之後以 135 入帳
            XCTAssertEqual(r.parseErrors, 1, bad)
        }
        XCTAssertEqual(SourceFixtures.codex(["-5", "10"]).events.map { $0.tokens.input.value }, [10])
        let decrease = SourceFixtures.codex(["100", "40", "90"])
        XCTAssertEqual(decrease.events.map { $0.tokens.input.value }, [100, 50], "合法倒退的既有語意不變")
        XCTAssertEqual(decrease.parseErrors, 0)
    }

    /// 舊版可能已把負的累計值存成基準:差額不可知 → 計一次無效並重新定基準,不得多算。
    func testInvalidStoredBaselineIsRebasedOnce() {
        for stored in ["-5", "garbage", "9223372036854775808"] {
            let c = SourceFixtures.codex(["100", "130"], context: ["in": stored, "cached": "0", "out": "0", "baseline": "1"])
            XCTAssertEqual(c.events.map { $0.tokens.input.value }, [30], stored); XCTAssertEqual(c.parseErrors, 1, stored)
            let g = SourceFixtures.grok(["100", "130"], context: ["total": stored, "baseline": "1"])
            XCTAssertEqual(g.events.map { $0.tokens.input.value }, [30], stored); XCTAssertEqual(g.parseErrors, 1, stored)
        }
        XCTAssertEqual(SourceFixtures.codex(["130"], context: ["in": "100", "cached": "0", "out": "0", "baseline": "1"]).events.map { $0.tokens.input.value }, [30])
    }

    func testGrokInvalidRecordsLeaveTheBaselineUntouched() {
        for bad in ["-5", "12.7", "1e19", "-1e19", "\"200\"", "\((1 << 53) + 1)"] {
            let r = SourceFixtures.grok(["100", bad, "130"])
            XCTAssertEqual(r.events.map { $0.tokens.input.value }, [100, 30], bad); XCTAssertEqual(r.parseErrors, 1, bad)
        }
        for badTime in ["1e300", "-1e20", "-1"] {
            let r = SourceFixtures.grok(["100", "1000", "1500"], timestamps: ["1798037000", badTime, "1798037100"])
            XCTAssertEqual(r.events.map { $0.tokens.input.value }, [100, 1400], badTime); XCTAssertEqual(r.parseErrors, 1, badTime)
        }
        let ok = SourceFixtures.grok(["100", "null", "160.0", "1e3"])
        XCTAssertEqual(ok.events.map { $0.tokens.input.value }, [100, 60, 840]); XCTAssertEqual(ok.parseErrors, 0)
    }

    private func openCode(_ path: URL, _ set: String) {
        var db: OpaquePointer?
        guard sqlite3_open(path.path, &db) == SQLITE_OK else { return XCTAssertTrue(false, "sqlite open") }
        defer { sqlite3_close_v2(db) }
        let sql = """
        CREATE TABLE IF NOT EXISTS session (id TEXT PRIMARY KEY, directory TEXT NOT NULL, model TEXT, cost REAL DEFAULT 0 NOT NULL,
          tokens_input INTEGER DEFAULT 0 NOT NULL, tokens_output INTEGER DEFAULT 0 NOT NULL, tokens_reasoning INTEGER DEFAULT 0 NOT NULL,
          tokens_cache_read INTEGER DEFAULT 0 NOT NULL, tokens_cache_write INTEGER DEFAULT 0 NOT NULL, time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL);
        INSERT OR IGNORE INTO session (id, directory, tokens_input, cost, time_created, time_updated) VALUES ('s', '/s', 100, 5.0, 1798030000000, 1798037000000);
        UPDATE session SET \(set);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, set)
    }

    func testOpenCodeRejectsCoercedCounters() {
        for bad in ["tokens_input = 'abc'", "tokens_input = x'00'", "tokens_input = 12.7", "tokens_input = -1", "tokens_input = 1e19", "time_updated = 'x'",
                    "tokens_output = 1000000000000000, tokens_reasoning = 1000000000000000", "time_updated = 1000000000000000"] {
            let url = makeTempDir().appendingPathComponent("opencode.db"); openCode(url, bad)
            XCTAssertNil(try? OpenCodeAdapter(dbURL: url).refreshUsage(state: ScanState()), bad)
        }
        for good in ["tokens_output = 7", "tokens_output = 7, time_updated = 1798037000000.5"] {   // 時間戳不是計數值:小數照舊截去
            let url = makeTempDir().appendingPathComponent("opencode.db"); openCode(url, good)
            XCTAssertEqual(try? OpenCodeAdapter(dbURL: url).refreshUsage(state: ScanState()).0.events.map { $0.tokens.total.value }, [107], good)
        }
    }

    /// 成本暫時無效(負值 / 文字)的列不納入本輪:既有 anchor 不動,恢復後不會把整段成本重算一次。
    func testOpenCodeInvalidCostKeepsTheAnchor() throws {
        for bad in ["-1", "'abc'", "9e999", "-9e999"] {
            let url = makeTempDir().appendingPathComponent("opencode.db"), adapter = OpenCodeAdapter(dbURL: url)
            openCode(url, "cost = 5.0")
            let first = try adapter.censusCumulative(anchors: [:], scanState: ScanState(), boundaryMs: nil, establishAll: false)
            var anchors = first.proposals.mapValues(\.target)
            openCode(url, "cost = \(bad)")
            let during = try adapter.censusCumulative(anchors: anchors, scanState: ScanState(), boundaryMs: 1, establishAll: false)
            XCTAssertTrue(during.proposals.isEmpty && during.excludedRows == 1 && during.parseErrors == 1, bad)
            for (k, p) in during.proposals { anchors[k] = p.target }
            openCode(url, "cost = 5.5, tokens_input = 130")
            let after = try adapter.censusCumulative(anchors: anchors, scanState: ScanState(), boundaryMs: 1, establishAll: false)
            XCTAssertEqual(after.events.map { $0.providerCostUSD }, [0.5], bad)
            XCTAssertEqual(after.events.map { $0.tokens.input.value }, [30], bad)
        }
    }

    func testInvalidLimitPercentIsNotZeroPercent() {
        for bad in ["-5", "-1e400", "false", "true"] {
            let r = ClaudeCodeAdapter.readStatuslineRateLimits(from: [SourceFixtures.statusline("{\"used_percentage\":\(bad)}")])
            XCTAssertTrue(r.allSatisfy { $0.primary == nil } && r.contains { $0.secondary?.usedPercent == 12 }, bad)
        }
        let zero = ClaudeCodeAdapter.readStatuslineRateLimits(from: [SourceFixtures.statusline("{\"used_percentage\":0}")])
        XCTAssertEqual(zero.first?.primary?.usedPercent, 0, "真正的 0% 仍是 0%")
        let limits = #"{"plan_type":"plus","primary":{"used_percent":-5,"window_minutes":300},"secondary":{"used_percent":3,"window_minutes":10080}}"#
        let codex = SourceFixtures.codex(["100"], limits: limits)
        XCTAssertTrue(codex.readings.isEmpty && codex.parseErrors == 1, "整筆略過,不得只留週窗而被解讀成 5h 已撤回")
        XCTAssertEqual(codex.events.count, 1, "同一行的合法用量照常入帳")
        for bad in [-5.0, -.infinity, .nan, .infinity] { XCTAssertNil(LimitWindowState(usedPercent: bad, windowMinutes: 300, confidence: .high).usedPercent, "\(bad)") }
        for (p, shown) in [(0.0, 0.0), (42.5, 42.5), (103, 100)] {
            XCTAssertEqual(LimitWindowState(usedPercent: p, windowMinutes: 300, confidence: .high).usedPercent, shown)
        }
    }

    /// 不可能的 reset 時刻:base 會在倒數時 trap(1e20),或寫出無法讀回的狀態檔而讓之後每次刷新都被略過(-1e20)。
    func testImpossibleResetTimeNeitherTrapsNorPoisonsLimitState() throws {
        for bad in ["1e20", "-1e20", "1e300", "253402300800"] {
            let url = makeTempDir().appendingPathComponent("limits-state.json"), engine = LimitEngine(stateURL: url)
            var readings = ClaudeCodeAdapter.readStatuslineRateLimits(from: [SourceFixtures.statusline("{\"used_percentage\":36.5,\"resets_at\":\(bad)}")])
            readings += SourceFixtures.codex(["1"], limits: "{\"primary\":{\"used_percent\":36.5,\"window_minutes\":300,\"resets_at\":\(bad)}}").readings
            XCTAssertEqual(readings.compactMap(\.primary).map(\.usedPercent), [36.5, 36.5], "百分比仍可用")
            XCTAssertTrue(readings.allSatisfy { $0.primary?.resetsAt == nil }, bad)
            guard case .committed = engine.ingest(readings: readings, settings: CoreSettings(), now: T0) else { return XCTAssertTrue(false, "commit \(bad)") }
            engine.reloadFromDisk()
            XCTAssertNil(engine.loadError, "\(bad): 狀態檔必須能讀回")
        }
        let inSeconds = SourceFixtures.codex(["1"], limits: #"{"primary":{"used_percent":1,"window_minutes":300,"resets_in_seconds":3600.5}}"#).readings[0]
        XCTAssertEqual(inSeconds.primary?.resetsAt, inSeconds.observedAt.addingTimeInterval(3600.5), "合法時刻逐位元不變")
    }
}
