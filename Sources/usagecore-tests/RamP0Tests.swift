import Foundation
import UsageCore

// RAM P0(2026-09-02)測試面。
// D:scan-state fingerprint 讀取快取 + 「canonical == durable 才寫」——
//    跨行程 oracle(A 快取後,B 改 durable 狀態,A 下一輪必須看見且不得 clobber)、
//    idle tick 不重寫(inode/mtime 不動)、malformed 仍照 #44 契約 A 中止。
// B:retention 可觀測性 characterization(production 凍結;只把現況語義釘成可執行事實):
//    cutoff 已過、物理壓縮未跑 → 過期事件對無下限聚合仍可見;
//    合成 post-cutoff 常態 → compactWouldAct 逐分鐘恆真、raw-preserving 每次 .applied(無節流)。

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

// MARK: - D:scan-state 快取與寫出省略

final class ScanStateCacheTests: XCTestCase {
    private func statIdentity(_ url: URL) -> (ino: UInt64, mtimeNs: Int64, size: Int64)? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return (UInt64(st.st_ino),
                Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
                Int64(st.st_size))
    }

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

    private func runRefresh(_ c: UsageCoordinator) -> RefreshOutcome {
        var out: RefreshOutcome!
        let sem = DispatchSemaphore(value: 0)
        Task { out = await c.refresh(); sem.signal() }
        sem.wait()
        return out
    }

    func testIdleRefreshSkipsScanStateRewrite() throws {
        let dataDir = ramTempDir()
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let (root, rollout) = try writeCodexFixture(input: 100)
        defer { try? FileManager.default.removeItem(at: root) }
        let scanURL = dataDir.appendingPathComponent("scan-state.json")
        let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(),
                                           adapters: [CodexAdapter(roots: [root])])

        let out1 = runRefresh(coordinator)
        XCTAssertFalse(out1.skipped)
        XCTAssertEqual(out1.insertedEvents, 1)
        guard let id1 = statIdentity(scanURL) else { return XCTFail("scan-state 未建立") }

        // 無任何來源變動的 idle tick:不得重寫(inode+mtime+size 全不動)。
        let out2 = runRefresh(coordinator)
        XCTAssertFalse(out2.skipped)
        XCTAssertEqual(out2.insertedEvents, 0)
        guard let id2 = statIdentity(scanURL) else { return XCTFail("scan-state 消失") }
        XCTAssertEqual(id1.ino, id2.ino, "idle tick 不得原子替換 scan-state(inode 應不變)")
        XCTAssertEqual(id1.mtimeNs, id2.mtimeNs, "idle tick 不得重寫 scan-state(mtime 應不變)")
        XCTAssertEqual(id1.size, id2.size)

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
        guard let id3 = statIdentity(scanURL) else { return XCTFail("scan-state 消失") }
        XCTAssertTrue(id2.mtimeNs != id3.mtimeNs, "有變動的 tick 必須寫出")
    }

    func testCrossProcessScanStateChangeObservedAndPreserved() throws {
        let dataDir = ramTempDir()
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let (root, rollout) = try writeCodexFixture(input: 200)
        defer { try? FileManager.default.removeItem(at: root) }
        let scanURL = dataDir.appendingPathComponent("scan-state.json")
        let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(),
                                           adapters: [CodexAdapter(roots: [root])])

        let out1 = runRefresh(coordinator)
        XCTAssertEqual(out1.insertedEvents, 1)
        guard var persisted = try AtomicJSON.readOrThrow([String: ScanState].self, from: scanURL) else {
            return XCTFail("scan-state 未建立")
        }
        guard let markBefore = persisted["codex"]?.files[rollout.path] else {
            return XCTFail("codex mark 未寫入")
        }
        XCTAssertGreaterThan(markBefore.offset, 0)

        // 武裝 oracle(mutation-proof 教訓):寫出會使讀取快取失效,B 動手前必須先跑一個
        // idle tick(skip-write 路徑)讓快取「活著」——否則忽略 fingerprint 的壞實作也讀不到
        // stale 快取,本測試對它空洞。
        let idle = runRefresh(coordinator)
        XCTAssertEqual(idle.insertedEvents, 0)

        // 「行程 B」:重置 codex 的 mark(強迫 A 重掃)並加入一個 A 不認識的 provider 條目。
        persisted["codex"]?.files[rollout.path] = FileScanMark(offset: 0, size: 0)
        persisted["zz-other"] = ScanState(files: ["/fake/b-path": FileScanMark(offset: 123, size: 456)])
        try AtomicJSON.write(persisted, to: scanURL)

        // A 的下一輪:必須看見 B 的 durable 變更(fingerprint 失效 → 重讀),重掃該檔
        //(dedup:不得重複入帳),寫回時不得 clobber B 的外來條目。
        let out2 = runRefresh(coordinator)
        XCTAssertFalse(out2.skipped)
        XCTAssertEqual(out2.insertedEvents, 0, "重掃必須被去重吸收,絕不重複計費")
        guard let after = try AtomicJSON.readOrThrow([String: ScanState].self, from: scanURL) else {
            return XCTFail("scan-state 消失")
        }
        guard let markAfter = after["codex"]?.files[rollout.path] else {
            return XCTFail("codex mark 消失")
        }
        XCTAssertEqual(markAfter.offset, markBefore.offset,
                       "A 必須觀察到 B 的 offset 重置並重掃推進(stale 快取會停在 B 的 0/舊值)")
        XCTAssertEqual(after["zz-other"]?.files["/fake/b-path"]?.offset, 123,
                       "B 的外來條目必須存活(整份磁碟採用 + 合併寫回,不得被 A 的舊視圖 clobber)")
    }

    func testMalformedScanStateStillAbortsRefresh() throws {
        let dataDir = ramTempDir()
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let (root, _) = try writeCodexFixture(input: 300)
        defer { try? FileManager.default.removeItem(at: root) }
        let scanURL = dataDir.appendingPathComponent("scan-state.json")
        let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(),
                                           adapters: [CodexAdapter(roots: [root])])
        _ = runRefresh(coordinator)
        _ = runRefresh(coordinator)   // idle tick:武裝讀取快取(同 oracle 測試;否則壞快取讀不到 stale)

        let goodBytes = try Data(contentsOf: scanURL)
        try Data("{{not-json".utf8).write(to: scanURL)   // 存在但解不開(#44 契約 A:必須中止,絕不覆寫)
        let out = runRefresh(coordinator)
        XCTAssertTrue(out.skipped, "malformed scan-state 必須中止本輪寫入(tri-state 經快取路徑原樣保留)")
        XCTAssertEqual(try Data(contentsOf: scanURL), Data("{{not-json".utf8), "中止時不得動 scan-state 檔")

        try goodBytes.write(to: scanURL)   // 復原後照常運作
        let recovered = runRefresh(coordinator)
        XCTAssertFalse(recovered.skipped)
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
        let ledger = UsageLedger(fileURL: dir.appendingPathComponent("ledger.jsonl"))
        let old = ramEvent("old", "claude-code", at: now.addingTimeInterval(-100 * 86400), input: 100)
        let edge = ramEvent("edge", "claude-code", at: now.addingTimeInterval(-92 * 86400 + 3600), input: 20)
        let fresh = ramEvent("new", "claude-code", at: now.addingTimeInterval(-3600), input: 3)
        XCTAssertEqual(ledger.append([old, edge, fresh]), 3)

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
        XCTAssertTrue(ledger.compactWouldAct(retentionDays: 92, now: now))
        let raw = try Data(contentsOf: dir.appendingPathComponent("ledger.jsonl"))
        if case .applied = ledger.compactRawPreserving(retentionDays: 92, now: now, raw: raw) {} else {
            return XCTFail("compact 應 applied")
        }
        XCTAssertEqual(ledger.totals(in: allTime).total, 23)
        XCTAssertEqual(ledger.dailyBuckets(in: allTime).count, 2)
    }

    func testPostCutoffExpiryKeepsHeavyCompactionEligibleEveryMinute() throws {
        // v3.3 顯式翻轉(09-10 炸彈拆除的直接 pin;design §4 amendment 註記):原
        // characterization 釘「每分鐘 compactWouldAct 恆真 + coordinator 1:1 掛每 refresh
        // = 無節流的全檔重寫 storm」。B 落地後 production 排程改走批次 scheduler
        //(shouldPhysicallyCompact:N_batch=64 ∨ overdueAge≥1h)—— 同一 fixture 下每分鐘
        // 過期一筆**不再**每 refresh heavy;overdue 滿 1h 才一次 heavy 清全部。
        // 原 storm 行為證據保存於 reviews/ram-p0-2026-09-02/。
        let dir = ramTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledgerURL = dir.appendingPathComponent("ledger.jsonl")
        let now0 = ISO8601.parse("2026-09-10T00:00:00Z")!
        let cutoff0 = now0.addingTimeInterval(-92 * 86400)
        let ledger = UsageLedger(fileURL: ledgerURL)
        var seed: [UsageEvent] = []
        for j in 0..<5 {   // 第 j 筆在 t_j = now0 + j 分鐘時剛好過期
            seed.append(ramEvent("e\(j)", "claude-code",
                                 at: cutoff0.addingTimeInterval(Double(j) * 60 - 1), input: 1))
        }
        seed.append(ramEvent("keep", "claude-code", at: now0.addingTimeInterval(-3600), input: 7))
        XCTAssertEqual(ledger.append(seed), 6)

        for j in 0..<5 {
            let t = now0.addingTimeInterval(Double(j) * 60)
            XCTAssertTrue(ledger.compactWouldAct(retentionDays: 92, now: t),
                          "急判定(對照,production 已不用):第 \(j) 分鐘仍有過期在場")
            XCTAssertFalse(ledger.shouldPhysicallyCompact(retentionDays: 92, now: t),
                           "批次 scheduler:\(j + 1) 筆 < N_batch 且 overdue < 1h → 本 refresh 不 heavy")
        }
        XCTAssertEqual(ledger.events.count, 6, "節流窗內零重寫(storm 拆除)")
        // 最老過期行 overdue 滿 1h → 一次 heavy 清掉全部已過期
        let t1h = now0.addingTimeInterval(3601)
        XCTAssertTrue(ledger.shouldPhysicallyCompact(retentionDays: 92, now: t1h),
                      "oldest-expired overdueAge ≥ 1h → overdue 觸發")
        let raw = try Data(contentsOf: ledgerURL)
        if case .applied = ledger.compactRawPreserving(retentionDays: 92, now: t1h, raw: raw) {} else {
            return XCTFail("overdue 批次應 applied")
        }
        XCTAssertEqual(ledger.events.count, 1, "一次 heavy 清全部過期(非逐分鐘五次)")
        XCTAssertFalse(ledger.shouldPhysicallyCompact(retentionDays: 92, now: t1h),
                       "same-snapshot:成功後兩 trigger 皆 false")
    }
}
