import Foundation
@testable import UsageCore

// An idle refresh writes nothing; marks changed by another process are respected; expired usage is hidden at once.

/// shim 無全域 XCTFail;本檔自備(語義同 XCTest:記一次斷言、記一次失敗)。
private func XCTFail(_ message: String, file: StaticString = #file, line: UInt = #line) {
    TestRun.assertions += 1
    TestRun.fail(message, file: file, line: line)
}

private func ramTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("aipet-ramp0-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    // realpath 正規化(/var → /private/var):adapter 的 scan-state key 用列舉到的實體路徑,
    // 測試以 path 查字典必須同一表示。
    guard let rp = realpath(url.path, nil) else { return url }
    defer { free(rp) }
    return URL(fileURLWithPath: String(cString: rp), isDirectory: true)
}

private func ramEvent(_ id: String, _ providerId: String, at ts: Date, input: Int) -> UsageEvent {
    UsageEvent(id: id, providerId: providerId, timestamp: ts,
               tokens: TokenBreakdown(input: input), sourceKind: "test")
}

// MARK: - scan marks

final class ScanStateCacheTests: XCTestCase {
    /// 最小可掃 codex rollout(格式照 CodexPrivacyTests 的既有 fixture;timestamp 用當下,
    /// 避免 retention 干擾)。回傳 (root, rolloutPath)。
    private func writeCodexFixture(input: Int) throws -> (root: URL, rollout: URL) {
        let root = ramTempDir()
        let dir = root.appendingPathComponent("2026/09/02")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let t0 = ISO8601.format(Date().addingTimeInterval(-3600))
        let t1 = ISO8601.format(Date().addingTimeInterval(-3500))
        let lines = [
            #"{"timestamp":"\#(t0)","type":"session_meta","payload":{"id":"ramp0-s1","cwd":"/tmp/ramp0/proj"}}"#,
            #"{"timestamp":"\#(t1)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":0,"output_tokens":10,"total_tokens":\#(input + 10)}},"rate_limits":{"primary":{"used_percent":10.0,"window_minutes":300,"resets_at":1768475700},"secondary":null,"plan_type":"plus"}}}"#,
        ]
        let url = dir.appendingPathComponent("rollout-2026-09-02T08-00-00-ramp0.jsonl")
        try lines.joined(separator: "\n").appending("\n").data(using: .utf8)!.write(to: url)
        return (root, url)
    }

    private func runRefresh(_ c: UsageCoordinator, only: Set<String>? = nil) -> RefreshOutcome {
        var out: RefreshOutcome!
        let sem = DispatchSemaphore(value: 0)
        Task { out = await c.refresh(only: only); sem.signal() }
        sem.wait()
        return out
    }

    func testIdleRefreshSkipsScanStateRewrite() throws {
        let dataDir = ramTempDir()
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let (root, rollout) = try writeCodexFixture(input: 100)
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(),
                                           adapters: [CodexAdapter(roots: [root])])

        let out1 = runRefresh(coordinator)
        XCTAssertFalse(out1.skipped)
        XCTAssertEqual(out1.insertedEvents, 1)
        let observer = openLedger(dataDir)   // its revision changes with every commit of the coordinator
        let written = observer.revision

        // 無任何來源變動的 idle tick:不得重寫。
        let out2 = runRefresh(coordinator)
        XCTAssertFalse(out2.skipped)
        XCTAssertEqual(out2.insertedEvents, 0)
        XCTAssertEqual(observer.revision, written, "an idle refresh must not write to the database")

        // 來源真的變了 → 照舊寫出(省略絕不犧牲 freshness)。
        // 注意:codex totals 是「累計值」,追加行必須高於首行(100),否則 delta 負 → clamp 0 → 無事件。
        let extra = ISO8601.format(Date().addingTimeInterval(-60))
        let line = #"{"timestamp":"\#(extra)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":160,"cached_input_tokens":0,"output_tokens":16,"total_tokens":176}},"rate_limits":{"primary":{"used_percent":11.0,"window_minutes":300,"resets_at":1768475700},"secondary":null,"plan_type":"plus"}}}"#
        let handle = try FileHandle(forWritingTo: rollout)
        try handle.seekToEnd()
        try handle.write(contentsOf: line.appending("\n").data(using: .utf8)!)
        try handle.close()

        let out3 = runRefresh(coordinator)
        XCTAssertEqual(out3.insertedEvents, 1)
        XCTAssertTrue(observer.revision != written, "new usage must be written")
    }

    private func addCodexReading(_ log: URL, input: Int, secondsAgo: Double, limits: String) throws {
        let time = ISO8601.format(Date().addingTimeInterval(-secondsAgo))
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((#"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":0,"output_tokens":10,"total_tokens":\#(input + 10)}},"rate_limits":{\#(limits)}}}"# + "\n").utf8))
    }

    private func fiveHour(_ percent: Int, resetsIn seconds: Int = 7200) -> String {
        #""primary":{"used_percent":\#(percent),"window_minutes":300,"resets_at":\#(Int(Date().timeIntervalSince1970) + seconds)},"secondary":null"#
    }

    /// Marks ahead of the limits would hide readings until the next use, so limits are stored first. Limits ahead of the
    /// marks are harmless: the same lines are read again and change nothing.
    func testLimitsAreStoredBeforeMarks() throws {
        for failing in ["limits", "marks"] {
            let dataDir = ramTempDir()
            defer { try? FileManager.default.removeItem(at: dataDir) }
            let (root, rollout) = try writeCodexFixture(input: 100)
            defer { try? FileManager.default.removeItem(at: root) }
            let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(enabledProviders: ["codex"]), adapters: [CodexAdapter(roots: [root])])
            func percent(_ outcome: RefreshOutcome) -> Double? { outcome.dashboard.limitStates.first?.fiveHour.usedPercent }
            try addCodexReading(rollout, input: 200, secondsAgo: 300, limits: fiveHour(20))
            XCTAssertEqual(percent(runRefresh(coordinator)), 20)
            let ledger = openLedger(dataDir), marks = try ledger.scanState(providerId: "codex"), limits = storedLimits(dataDir)

            try addCodexReading(rollout, input: 300, secondsAgo: 200, limits: fiveHour(100))
            let database = try rawDatabase(dataDir)
            if failing == "limits" { try failLimitWrites(dataDir) } else {
                try database.execute("CREATE TRIGGER broken BEFORE INSERT ON marks BEGIN SELECT RAISE(ABORT, 'injected'); END")
            }
            let failed = runRefresh(coordinator)
            XCTAssertEqual(failed.insertedEvents, 1, failing)
            XCTAssertEqual(try ledger.scanState(providerId: "codex"), marks, failing)
            XCTAssertEqual(percent(failed), failing == "limits" ? 20 : 100, failing)
            XCTAssertEqual(storedLimits(dataDir) == limits, failing == "limits", failing)
            XCTAssertEqual(failed.transitions.isEmpty, failing == "limits", "\(failing): announced only if stored")
            XCTAssertNotNil(failed.dashboard.snapshots.first { $0.providerId == "codex" }?.errorMessage, failing)

            if failing == "limits" { try allowLimitWrites(dataDir) } else { try database.execute("DROP TRIGGER broken") }
            let repaired = runRefresh(coordinator)
            XCTAssertEqual(percent(repaired), 100, failing)
            XCTAssertEqual(repaired.insertedEvents, 0, "\(failing): nothing is counted twice")
            XCTAssertEqual(repaired.transitions.isEmpty, failing == "marks", "\(failing): announced once")
            XCTAssertTrue(try ledger.scanState(providerId: "codex") != marks, failing)
            XCTAssertEqual(runRefresh(coordinator).transitions.count, 0, failing)
        }
    }

    /// When the logs are read from the start (first use, or the index was lost) the limits come from them and old news is
    /// not announced again, with or without stored limits. Only a stored window that has just ended is news, once.
    func testFirstReadOfTheLogsRestoresLimitsQuietly() throws {
        for (label, readings, left, expected) in [
            ("crossed thresholds", [(20, 300.0, 7200), (100, 200, 7200)], nil, 100.0),
            ("crossed thresholds, stored", [(20, 300, 7200), (100, 200, 7200)], (20, 300.0, 7200), 100),
            ("one decrease at the end", [(60, 300, 7200), (45, 200, 7200)], nil, 45),
            ("a reset just now", [(60, 300, -60)], nil, 0),
            ("a reset just now, stored", [(60, 300, -60)], (60, 300, -60), 0)] as [(String, [(Int, Double, Int)], (Int, Double, Int)?, Double)] {
            let dataDir = ramTempDir()
            defer { try? FileManager.default.removeItem(at: dataDir) }
            let (root, rollout) = try writeCodexFixture(input: 100)
            defer { try? FileManager.default.removeItem(at: root) }
            let limitsFile = dataDir.appendingPathComponent("limits-state.json")
            if let left {
                let window = LimitEngine.PersistedWindow(percent: Double(left.0), resetsAt: Date().addingTimeInterval(Double(left.2)),
                                                         observedAt: Date().addingTimeInterval(-left.1), windowMinutes: 300,
                                                         corrected: false, expiryHandled: false, history: [])
                try AtomicJSON.write(["codex": LimitEngine.PersistedProvider(primary: window)], to: limitsFile)
            }
            for (i, reading) in readings.enumerated() {
                try addCodexReading(rollout, input: 200 + i, secondsAgo: reading.1, limits: fiveHour(reading.0, resetsIn: reading.2))
            }
            for round in 1...2 {
                if round == 2 {
                    for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: dataDir.appendingPathComponent(UsageLedger.indexName + suffix)) }
                }
                let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(enabledProviders: ["codex"]), adapters: [CodexAdapter(roots: [root])])
                // Refreshing another provider first must not announce anything either.
                XCTAssertEqual(runRefresh(coordinator, only: ["claude-code"]).transitions.count,
                               label == "a reset just now, stored" && round == 1 ? 1 : 0, "\(label), round \(round)")
                for _ in 1...2 {
                    let outcome = runRefresh(coordinator)
                    XCTAssertEqual(outcome.dashboard.limitStates.first?.fiveHour.usedPercent, expected, "\(label), round \(round)")
                    XCTAssertEqual(outcome.transitions.count, 0, "\(label), round \(round)")
                }
            }
        }
    }

    /// The CLI refreshes while the app is open: its new usage must not appear next to the app's old limits.
    func testPagesShowUsageAndLimitsOfTheSameRefresh() throws {
        let dataDir = ramTempDir()
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let (root, rollout) = try writeCodexFixture(input: 100)
        defer { try? FileManager.default.removeItem(at: root) }
        func coordinator() -> UsageCoordinator {
            UsageCoordinator(dataDir: dataDir, settings: CoreSettings(enabledProviders: ["codex"]), adapters: [CodexAdapter(roots: [root])])
        }
        try addCodexReading(rollout, input: 200, secondsAgo: 300, limits: fiveHour(20))
        let app = coordinator()
        XCTAssertEqual(runRefresh(app).dashboard.limitStates.first?.fiveHour.usedPercent, 20)
        func pages() -> (dashboard: DashboardState, report: ReportData) {
            let done = DispatchSemaphore(value: 0)
            var result: (DashboardState, ReportData)?
            Task { result = (await app.dashboard(), await app.reportData(kind: .range(DateInterval(start: Date().addingTimeInterval(-86400), end: Date()), title: "day"))); done.signal() }
            done.wait()
            return result!
        }
        let before = pages()
        try addCodexReading(rollout, input: 900, secondsAgo: 200, limits: fiveHour(80))
        XCTAssertEqual(runRefresh(coordinator()).insertedEvents, 1)
        let after = pages()
        XCTAssertTrue(after.report.totals.total > before.report.totals.total, "the new usage is shown")
        XCTAssertEqual(after.dashboard.limitStates.first?.fiveHour.usedPercent, 80)
        XCTAssertEqual(after.report.limitStates.first?.fiveHour.usedPercent, 80)
    }

    func testCrossProcessScanStateChangeObservedAndPreserved() throws {
        let dataDir = ramTempDir()
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let (root, rollout) = try writeCodexFixture(input: 200)
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(),
                                           adapters: [CodexAdapter(roots: [root])])

        let out1 = runRefresh(coordinator)
        XCTAssertEqual(out1.insertedEvents, 1)
        let other = openLedger(dataDir)
        let persisted = try other.scanState(providerId: "codex")
        guard let markBefore = persisted.files[rollout.path] else {
            return XCTFail("codex mark 未寫入")
        }
        XCTAssertGreaterThan(markBefore.offset, 0)

        // 「行程 B」:重置 codex 的 mark(強迫 A 重掃)並加入一個 A 不認識的 provider 條目。
        try other.saveScanState(ScanState(files: [rollout.path: FileScanMark(offset: 0, size: 0)]), replacing: persisted, providerId: "codex")
        try other.saveScanState(ScanState(files: ["/fake/b-path": FileScanMark(offset: 123, size: 456)]), replacing: ScanState(), providerId: "zz-other")

        // A 的下一輪:必須看見 B 的 durable 變更,重掃該檔
        //(dedup:不得重複入帳),寫回時不得 clobber B 的外來條目。
        let out2 = runRefresh(coordinator)
        XCTAssertFalse(out2.skipped)
        XCTAssertEqual(out2.insertedEvents, 0, "重掃必須被去重吸收,絕不重複計費")
        guard let markAfter = try other.scanState(providerId: "codex").files[rollout.path] else {
            return XCTFail("codex mark 消失")
        }
        XCTAssertEqual(markAfter.offset, markBefore.offset,
                       "A 必須觀察到 B 的 offset 重置並重掃推進(stale 快取會停在 B 的 0/舊值)")
        XCTAssertEqual(try other.scanState(providerId: "zz-other").files["/fake/b-path"]?.offset, 123,
                       "B 的外來條目必須存活(整份磁碟採用 + 合併寫回,不得被 A 的舊視圖 clobber)")
    }
}

// MARK: - B:retention 可觀測性 characterization(production 凍結)

final class RetentionObservabilityCharacterizationTests: XCTestCase {
    // v3.3 顯式翻轉(design RAM_P0B_RETENTION §4 amendment 註記):原 characterization 釘
    // 「過期未壓縮事件對 product 可見 = 無 consumer 級 logical filter」——B 落地後 contract
    // 翻轉:retention 是 shared LOGICAL visibility contract(§1),product 視圖於壓縮前即
    // 收斂;ledger 原語(totals/dailyBuckets 對任意 interval)保持 full-physical(internal,
    // 非 product surface)。原行為證據保存於 reviews/ram-p0-2026-09-02/。
    func testExpiredEventsRemainObservableUntilPhysicalCompaction() throws {
        let dir = ramTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = ISO8601.parse("2026-09-02T00:00:00Z")!
        let ledger = UsageLedger(fileURL: ledgerFile(dir))
        let old = ramEvent("old", "claude-code", at: now.addingTimeInterval(-100 * 86400), input: 100)
        let edge = ramEvent("edge", "claude-code", at: now.addingTimeInterval(-92 * 86400 + 3600), input: 20)
        let fresh = ramEvent("new", "claude-code", at: now.addingTimeInterval(-3600), input: 3)
        XCTAssertEqual(ledger.add([old, edge, fresh]), 3)

        // full-physical 原語(internal):過期物理在場對任意 interval 查詢仍可見 —— 這是
        // §1b FULL PHYSICAL LEDGER 層的明文語義,非 product 洩漏。
        let allTime = DateInterval(start: Date(timeIntervalSince1970: 0), end: now)
        XCTAssertEqual(ledger.totals(in: allTime).total, 123, "full-physical 原語對過期在場事件可見")
        XCTAssertEqual(ledger.dailyBuckets(in: allTime).count, 3)
        // v3.3 翻轉核心:product 視圖(clamped)於**壓縮前**即收斂 —— logical invisibility
        // 先於 physical removal(merge bar 2:compaction timing 永不改變 product-observable)。
        let clamped = UsageLedger.clampToRetained(allTime, retentionDays: 92, now: now)
        XCTAssertEqual(ledger.totals(in: clamped).total, 23, "product 視圖壓縮前即不含過期(edge 92d−1h 屬 retained)")
        // edge(91d23h 前)落在 90d 顯示上限與 92d cutoff 之間的縫隙:Trends 最大 90d 天然
        // 構不到 cutoff 附近 —— 只有 fresh 可見。
        let ninety = DateInterval(start: now.addingTimeInterval(-90 * 86400), end: now)
        XCTAssertEqual(ledger.totals(in: ninety).total, 3, "≤90d 顯示範圍構不到 92d cutoff")

        // 物理壓縮(housekeeping)後 full-physical 原語亦收斂(product 視圖不變 —— 上已 23)。
        try ledger.deleteExpired(retentionDays: 92, now: now)
        XCTAssertEqual(ledger.totals(in: allTime).total, 23)
        XCTAssertEqual(ledger.dailyBuckets(in: allTime).count, 2)
    }
}
