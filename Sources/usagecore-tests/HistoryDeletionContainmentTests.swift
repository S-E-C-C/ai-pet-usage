import Foundation
@testable import UsageCore

// 本版暫停自動歷史刪除(retention compaction 與 Full Reindex 的切片取代)。以下測試以 production 政策驗證:
// 歷史不被刪除、無法安全執行的操作如實拒絕、其餘功能(append / 讀取 / 續跑)照常。
// 對照組以 `.allowed`(既有刪除機制)重現原本會發生的刪除。所有資料皆為合成資料。

final class HistoryDeletionContainmentTests: XCTestCase {
    private let day: TimeInterval = 86_400

    private func ledgerURL(_ dir: URL) -> URL { dir.appendingPathComponent("ledger.jsonl") }

    private func ev(_ id: String, daysAgo: Double, provider: String = "codex", now: Date = Date()) -> UsageEvent {
        UsageEvent(id: id, providerId: provider, timestamp: now.addingTimeInterval(-daysAgo * day),
                   tokens: TokenBreakdown(input: 1), sourceKind: "mock")
    }

    private func idleAdapter(_ pid: String = "codex") -> MockAdapter {
        MockAdapter(pid) { state in (AdapterRefreshResult(events: [], completeness: .complete), state) }
    }

    private func refresh(_ c: UsageCoordinator, full: Bool = false) -> RefreshOutcome {
        let sem = DispatchSemaphore(value: 0)
        var out: RefreshOutcome?
        Task { out = await c.refresh(fullReindex: full); sem.signal() }
        sem.wait()
        return out!
    }

    /// App 與報告可見的列數(每列 1 token):以 400 天請求,由 coordinator 依 retention 設定夾限。
    private func visibleRows(_ c: UsageCoordinator) -> Int {
        let sem = DispatchSemaphore(value: 0)
        var n = -1
        Task {
            n = await c.reportData(kind: .range(.trailing(days: 400), title: "t")).totals.total
            sem.signal()
        }
        sem.wait()
        return n
    }

    private func storedRows(_ dir: URL) -> Int { UsageLedger(fileURL: ledgerURL(dir)).events.count }

    private func writeSettings(_ dir: URL, rawCore: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: ["core": rawCore])
            .write(to: dir.appendingPathComponent("settings.json"))
    }

    private func writeSettings(_ dir: URL, _ core: CoreSettings) throws {
        struct File: Codable { var core: CoreSettings }
        try AtomicJSON.encoder().encode(File(core: core)).write(to: dir.appendingPathComponent("settings.json"))
    }

    /// 80 列:10 列在最近 92 天內,70 列在 100–307 天前(全部在 365 天內)。
    private func seedEightyRows(_ dir: URL) {
        var rows: [UsageEvent] = []
        for i in 0..<10 { rows.append(ev("recent-\(i)", daysAgo: Double(i) + 1)) }
        for i in 0..<70 { rows.append(ev("older-\(i)", daysAgo: 100 + Double(i) * 3)) }
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).append(rows), 80)
    }

    // MARK: - retention 設定變短不得刪除歷史(80 → 10 見證)

    /// 使用者明確設定 365 天;settings.json 的 core 之後少了一個必要欄位 ⇒ 整份退回預設(92 天)。
    /// 舊行為下一次持鎖刷新就把 80 列刪到 10 列;本版只縮小顯示範圍,80 列都留在磁碟上。App 以預設值
    /// 改寫設定、重啟後亦然;使用者把 365 設回來,80 列全部再次可見。
    func testRegeneratedShorterRetentionKeepsAllRowsOnDisk() throws {
        let dir = makeTempDir()
        seedEightyRows(dir)
        try writeSettings(dir, rawCore: ["enabledProviders": ["codex"], "warnThresholdPercent": 80,
                                         "dangerThresholdPercent": 95, "retentionDays": 365])
        let regenerated = CoreSettings.loadShared(dataDir: dir)
        XCTAssertEqual(regenerated.retentionDays, 92, "前置:缺必要欄位 ⇒ 預設值(明確的 365 遺失)")

        let c1 = UsageCoordinator(dataDir: dir, settings: regenerated, adapters: [idleAdapter()])
        _ = refresh(c1)
        XCTAssertEqual(storedRows(dir), 80, "持鎖刷新後 80 列仍在磁碟上")
        XCTAssertEqual(visibleRows(c1), 10, "retention 只限制顯示範圍")

        // App 以重生的預設值改寫 settings.json(92 被持久化)→ 重啟 → 再刷新。
        try writeSettings(dir, CoreSettings())
        let c2 = UsageCoordinator(dataDir: dir, settings: CoreSettings.loadShared(dataDir: dir), adapters: [idleAdapter()])
        _ = refresh(c2)
        XCTAssertEqual(storedRows(dir), 80, "重啟後刷新仍不刪除")

        var restored = CoreSettings()
        restored.retentionDays = 365
        try writeSettings(dir, restored)
        let c3 = UsageCoordinator(dataDir: dir, settings: CoreSettings.loadShared(dataDir: dir), adapters: [idleAdapter()])
        XCTAssertEqual(visibleRows(c3), 80, "設回 365 ⇒ 80 列全部可見(沒有任何一列被刪)")

        // 對照:舊刪除機制在同樣的重生預設值下,一次刷新即 80 → 10。
        let legacy = makeTempDir()
        seedEightyRows(legacy)
        _ = refresh(UsageCoordinator(dataDir: legacy, settings: CoreSettings(), adapters: [idleAdapter()],
                                     historyDeletion: .allowed))
        XCTAssertEqual(storedRows(legacy), 10, "對照:舊行為刪到只剩 10 列")
    }

    /// 持鎖刷新不再壓縮逾期列;新事件照常 append、讀取照常(顯示限於 retention 視窗)。
    func testRefreshKeepsExpiredRowsAndKeepsAppending() throws {
        let dir = makeTempDir()
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).append([ev("old", daysAgo: 200), ev("recent", daysAgo: 1)]), 2)
        var n = 0
        let adapter = MockAdapter("codex") { state in
            n += 1
            return (AdapterRefreshResult(events: [self.ev("new-\(n)", daysAgo: 0.01)], completeness: .complete), state)
        }
        let c = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["codex"]), adapters: [adapter])
        XCTAssertEqual(refresh(c).insertedEvents, 1)
        XCTAssertEqual(refresh(c).insertedEvents, 1)
        XCTAssertEqual(Set(UsageLedger(fileURL: ledgerURL(dir)).events.map(\.id)), ["old", "recent", "new-1", "new-2"],
                       "逾期列保留;新事件照常落盤")
        XCTAssertEqual(visibleRows(c), 3, "顯示限於 retention 視窗")
    }

    // MARK: - 請求的 Full Reindex:如實拒絕,什麼都不改

    func testRequestedFullReindexIsRefusedAndChangesNothing() throws {
        let dir = makeTempDir()
        let resetsAt = Date().addingTimeInterval(3 * 3600)
        var scans = 0
        let adapter = MockAdapter("codex") { _ in
            scans += 1
            let reading = RateLimitReading(providerId: "codex", observedAt: Date(),
                                           primary: RateLimitWindowReading(usedPercent: 40, windowMinutes: 300,
                                                                           resetsAt: resetsAt),
                                           secondary: nil)
            return (AdapterRefreshResult(events: [self.ev("e\(scans)", daysAgo: 0.5)], rateLimits: [reading],
                                         completeness: .complete),
                    ScanState(files: ["f": FileScanMark(offset: Int64(scans), size: 1)]))
        }
        var settings = CoreSettings()
        settings.enabledProviders = ["codex", "claude-code"]
        let c = UsageCoordinator(dataDir: dir, settings: settings, adapters: [adapter])
        _ = refresh(c)
        let files = ["ledger.jsonl", "scan-state.json", "limits-state.json"]
        let before = try files.map { try Data(contentsOf: dir.appendingPathComponent($0)) }
        let scansBefore = scans

        XCTAssertFalse(UsageCoordinator.fullReindexAvailable)
        let out = refresh(c, full: true)
        XCTAssertTrue(out.fullReindexUnavailable, "專屬訊號,與「鎖被佔用」的 skipped 區分")
        XCTAssertTrue(out.skipped)
        XCTAssertEqual(out.insertedEvents, 0)
        XCTAssertEqual(out.providerOutcomes, ["codex": .notAttempted, "claude-code": .notAttempted],
                       "每個啟用的 provider 都如實標為未執行")
        XCTAssertTrue(out.dashboard.dataQuality.contains(UsageCoordinator.fullReindexUnavailableMessage))
        XCTAssertEqual(scans, scansBefore, "不得掃描來源")
        XCTAssertEqual(try files.map { try Data(contentsOf: dir.appendingPathComponent($0)) }, before, "狀態檔逐位元組不變")

        let next = refresh(c)
        XCTAssertFalse(next.fullReindexUnavailable)
        XCTAssertEqual(next.insertedEvents, 1, "之後的一般刷新照常")
    }

    // MARK: - 較早版本中斷的 Full Reindex(durable intent)在本版續跑

    private func readScan(_ dir: URL) -> [String: ScanState] {
        (try? AtomicJSON.readOrThrow([String: ScanState].self, from: dir.appendingPathComponent("scan-state.json"))) ?? [:]
    }

    /// 以舊刪除機制(`.allowed`)重現較早版本:一般刷新後,Full Reindex 於 limits 落盤時失敗 ⇒ durable intent。
    /// 回傳的 adapter 工廠共用一個回合計數:第 1 輪讀數 60%,之後 45%;第 3 輪起多一筆新事件 `cur-3`;
    /// `incompleteFrom` 起回報不完整掃描。事件時間戳固定於 `t0`:帳本以秒精度存時間,每輪重算 `Date()`
    /// 會在跨秒時讓同 id 的列內容不同(舊機制的 monotonic gate 因而擋下 reindex,前置條件不穩定)。
    private func seedInterruptedReindex(_ dir: URL, incompleteFrom: Int = .max) -> () -> MockAdapter {
        var round = 0
        let t0 = Date()
        let resetsAt = Date().addingTimeInterval(3 * 3600)
        let make = { () -> MockAdapter in
            MockAdapter("codex") { _ in
                round += 1
                var events = [self.ev("cur-1", daysAgo: 1, now: t0), self.ev("cur-2", daysAgo: 2, now: t0)]
                if round >= 3 { events.append(self.ev("cur-3", daysAgo: 0.5, now: t0)) }
                let reading = RateLimitReading(providerId: "codex",
                                               observedAt: Date().addingTimeInterval(round == 1 ? -3600 : -1800),
                                               primary: RateLimitWindowReading(usedPercent: round == 1 ? 60 : 45,
                                                                               windowMinutes: 300, resetsAt: resetsAt),
                                               secondary: nil)
                return (AdapterRefreshResult(events: events, rateLimits: [reading],
                                             completeness: round >= incompleteFrom ? .incomplete("mock partial") : .complete),
                        ScanState(files: ["r\(round)": FileScanMark(offset: Int64(round), size: 1)]))
            }
        }
        let rec = DurabilityOpsRecorder()
        let earlier = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["codex"]),
                                       adapters: [make()], limitsDurabilityOps: rec.ops, historyDeletion: .allowed)
        _ = refresh(earlier)
        rec.failSyncFile = true
        _ = refresh(earlier, full: true)
        XCTAssertEqual(readScan(dir)["codex"]?.pendingFullReconcile, true, "前置:durable intent")
        return make
    }

    private func production(_ dir: URL, _ adapter: MockAdapter, limits: DurabilityOps = DurabilityOpsRecorder().ops,
                            ledger: DurabilityOps? = nil) -> UsageCoordinator {
        UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["codex"]), adapters: [adapter],
                         limitsDurabilityOps: limits, ledgerDurabilityOps: ledger)
    }

    /// 完整重掃 ⇒ 以 id 去重併入帳本、full limits fold、清除 intent;既有列(含 retention 視窗外、不在重掃
    /// 結果中的)一律保留。落盤失敗或 limits 未落盤的回合保留 intent,下一輪再續跑,不重複入帳。
    func testInterruptedReindexCompletesWithoutDeletingHistory() throws {
        let dir = makeTempDir()
        let make = seedInterruptedReindex(dir)
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).append([ev("kept-old", daysAgo: 200)]), 1)

        let ledgerFail = DurabilityOpsRecorder()
        ledgerFail.failSyncFile = true
        // 第 3 輪:cur-3 的 durable ack 失敗(位元組可能已寫出 = outcome unknown,下輪對帳吸收)。
        let r0 = refresh(production(dir, make(), ledger: ledgerFail.ops))
        XCTAssertEqual(readScan(dir)["codex"]?.pendingFullReconcile, true, "帳本未確認落盤 ⇒ intent 保留")
        XCTAssertTrue(r0.dashboard.dataQuality.contains { $0.hasPrefix("codex: refresh error") }, "失敗如實揭示")

        let limitsFail = DurabilityOpsRecorder()
        limitsFail.failSyncFile = true
        let r1 = refresh(production(dir, make(), limits: limitsFail.ops))    // 第 4 輪:cur-3 落盤、limits 失敗
        XCTAssertEqual(readScan(dir)["codex"]?.pendingFullReconcile, true, "limits 未落盤 ⇒ intent 保留")
        XCTAssertTrue(r1.dashboard.dataQuality.contains { $0.contains("will resume next refresh") })

        let r2 = refresh(production(dir, make()))                           // 第 5 輪:完成
        XCTAssertNil(readScan(dir)["codex"]?.pendingFullReconcile, "完成 ⇒ intent 清除")
        XCTAssertTrue(r2.providerOutcomes.isEmpty, "續跑輪不填 outcome(與既有續跑契約一致)")
        XCTAssertTrue(r2.dashboard.dataQuality.contains { $0.contains("resumed") && $0.contains("without deleting history") },
                      "完成必須揭示(得到 \(r2.dashboard.dataQuality))")
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).events.map(\.id).sorted(),
                       ["cur-1", "cur-2", "cur-3", "kept-old"], "既有列全部保留、重掃列不重複")
        let limitsText = String(decoding: (try? Data(contentsOf: dir.appendingPathComponent("limits-state.json"))) ?? Data(),
                                as: UTF8.self)
        XCTAssertTrue(limitsText.contains("\"corrected\":true") && !limitsText.contains("pendingDecrease"),
                      "full fold 語義保留(得到 \(limitsText.prefix(300)))")
    }

    /// 續跑時重掃不完整:什麼都不提交(帳本不動、intent 保留),沿用既有的 incomplete 揭示。
    func testInterruptedReindexWithIncompleteRescanKeepsIntentAndHistory() throws {
        let dir = makeTempDir()
        let make = seedInterruptedReindex(dir, incompleteFrom: 3)
        let before = try Data(contentsOf: ledgerURL(dir))
        let out = refresh(production(dir, make()))
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), before, "帳本逐位元組不變")
        XCTAssertEqual(readScan(dir)["codex"]?.pendingFullReconcile, true, "intent 保留")
        XCTAssertTrue(out.providerOutcomes.isEmpty)
        XCTAssertTrue(out.dashboard.dataQuality.contains { $0.contains("reindex incomplete") })
    }

    // MARK: - 續跑無法證明安全 ⇒ 延後(不寫任何狀態、不宣告完成)

    private let stateFiles = ["ledger.jsonl", "scan-state.json", "limits-state.json"]
    private func stateBytes(_ dir: URL) throws -> [Data] {
        try stateFiles.map { try Data(contentsOf: dir.appendingPathComponent($0)) }
    }

    /// 帳本中 `id` 那一列損壞成讀不出的列(只剩 id 與 provider)。回傳原本那一行與損壞後的那一行。
    private func breakRow(_ dir: URL, id: String) throws -> (original: String, broken: String) {
        let url = ledgerURL(dir)
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        let original = lines.first { $0.contains("\"\(id)\"") } ?? ""
        XCTAssertFalse(original.isEmpty, "前置:帳本有 \(id)")
        let broken = "{\"id\":\"\(id)\",\"providerId\":\"codex\"}"
        try (lines.map { $0 == original ? broken : $0 }.joined(separator: "\n") + "\n")
            .write(to: url, atomically: true, encoding: .utf8)
        return (original, broken)
    }

    /// 重掃事件的 id 被讀不出的列佔住:續跑延後 —— 反覆的一般 refresh 都不寫任何狀態、intent 保留、如實回報
    /// 被擋下;不相關的 provider 照常收集;那一列修好之後,同一個續跑安全完成。
    func testResumeIsDeferredWhileARescannedIdIsHeldByAnUnreadableRow() throws {
        let dir = makeTempDir()
        let make = seedInterruptedReindex(dir)
        let row = try breakRow(dir, id: "cur-1")
        let before = try stateBytes(dir)
        for _ in 0..<3 {
            let out = refresh(production(dir, make()))
            XCTAssertEqual(try stateBytes(dir), before, "帳本 / scan-state / limits 逐位元組不變")
            XCTAssertEqual(readScan(dir)["codex"]?.pendingFullReconcile, true, "intent 保留")
            XCTAssertEqual(out.insertedEvents, 0)
            XCTAssertTrue(out.providerOutcomes.isEmpty)
            XCTAssertTrue(out.dashboard.dataQuality.contains { $0.hasPrefix("codex: reindex blocked — history mismatch") },
                          "如實回報被擋下(得到 \(out.dashboard.dataQuality))")
            XCTAssertFalse(out.dashboard.dataQuality.contains { $0.contains("completed") }, "不得宣告完成")
        }

        var n = 0
        let other = MockAdapter("claude-code") { state in
            n += 1
            return (AdapterRefreshResult(events: [self.ev("cc-\(n)", daysAgo: 0.01, provider: "claude-code")],
                                         completeness: .complete), state)
        }
        let codexScan = readScan(dir)["codex"]
        let mixed = refresh(UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["codex", "claude-code"]),
                                             adapters: [make(), other], limitsDurabilityOps: DurabilityOpsRecorder().ops))
        XCTAssertEqual(mixed.insertedEvents, 1, "不相關的 provider 照常寫入")
        XCTAssertTrue(try Data(contentsOf: ledgerURL(dir)).starts(with: before[0]), "既有帳本位元組不動(只在尾端追加)")
        XCTAssertEqual(readScan(dir)["codex"], codexScan, "codex 的 scan state 不動")
        XCTAssertEqual(readScan(dir)["codex"]?.pendingFullReconcile, true)

        let text = try String(contentsOf: ledgerURL(dir), encoding: .utf8)
        try text.replacingOccurrences(of: row.broken, with: row.original).write(to: ledgerURL(dir), atomically: true, encoding: .utf8)
        let done = refresh(production(dir, make()))
        XCTAssertNil(readScan(dir)["codex"]?.pendingFullReconcile, "那一列修好後續跑完成")
        XCTAssertTrue(done.dashboard.dataQuality.contains { $0.contains("without deleting history") })
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).events.filter { $0.providerId == "codex" }.map(\.id).sorted(),
                       ["cur-1", "cur-2", "cur-3"], "重掃事件全部入帳、不重複")
    }

    /// gate 只比較本 provider retention 視窗內的列。同 id 被視窗外的列佔住時 gate 會通過,但 append 的去重會把
    /// 視窗內的有效重掃事件吞掉 ⇒ 仍須延後,不得宣告完成(本版不刪那一列,所以無法安全合併)。
    func testResumeIsDeferredWhenARescannedIdIsHeldByARowTheGateDidNotVerify() throws {
        let dir = makeTempDir()
        let make = seedInterruptedReindex(dir)
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).append([ev("cur-3", daysAgo: 200)]), 1)   // 重掃會在視窗內產生 cur-3
        let before = try stateBytes(dir)
        let out = refresh(production(dir, make()))
        XCTAssertEqual(try stateBytes(dir), before, "帳本 / scan-state / limits 逐位元組不變")
        XCTAssertEqual(readScan(dir)["codex"]?.pendingFullReconcile, true, "intent 保留")
        XCTAssertTrue(out.dashboard.dataQuality.contains(
            "codex: reindex blocked — history mismatch (retained 0, missing 0, changed 1, duplicate 0, canonicalization 0)"),
                      "得到 \(out.dashboard.dataQuality)")
        XCTAssertFalse(out.dashboard.dataQuality.contains { $0.contains("completed") }, "不得宣告完成")
    }

    // MARK: - 新訊息的可分享樣板

    func testNewDataQualityNotesMapToFixedShareSafeText() {
        let conflict = "\(UsageCoordinator.pendingConflictReason) — cumulative accounting is paused for this provider; history preserved"
        let cases: [(String, String)] = [
            (UsageCoordinator.fullReindexUnavailableMessage,
             "Full reindex is unavailable in this build (history deletion is suspended); no data was changed"),
            ("codex: \(UsageCoordinator.resumedWithoutDeletionNote)",
             "codex: interrupted full reindex completed without deleting history"),
            ("opencode: \(conflict)",
             "opencode: pending reconciliation cannot settle (unreadable ledger row) — accounting paused; history preserved"),
        ]
        for (raw, safe) in cases {
            XCTAssertEqual(PrivacyRedaction.safeDataQuality(raw), safe)
        }
    }

    // MARK: - CLI(子行程;合成環境,看不到真實使用者資料)

    private struct CLIResult { let status: Int32; let stdout: String; let stderr: String }

    private func runAipet(_ args: [String], dataDir: URL, home: URL) throws -> CLIResult {
        let bin = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug/aipet")
        guard FileManager.default.fileExists(atPath: bin.path) else { throw XCTSkip(".build/debug/aipet not built") }
        let p = Process()
        p.executableURL = bin
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["AIPET_DATA_DIR"] = dataDir.path
        env["HOME"] = home.path
        for key in ["CODEX_HOME", "CLAUDE_CONFIG_DIR", "GROK_HOME", "XDG_DATA_HOME", "XDG_CONFIG_HOME"] {
            env[key] = home.appendingPathComponent(key.lowercased()).path
        }
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return CLIResult(status: p.terminationStatus, stdout: String(decoding: o, as: UTF8.self),
                         stderr: String(decoding: e, as: UTF8.self))
    }

    /// `aipet reindex`:在建立資料目錄、取鎖或讀取任何狀態之前即拒絕,exit 4,訊息與 App 同一句。
    /// 本版 production 一律暫停歷史刪除;App 的 Full Reindex 控制項跟隨同一個旗標。
    /// App target 不在測試執行檔內,後半段只鎖接線形狀(原始碼守則,弱證據)。
    func testProductionBuildReportsFullReindexUnavailable() throws {
        XCTAssertEqual(HistoryDeletionPolicy.production, .suspended)
        XCTAssertFalse(UsageCoordinator.fullReindexAvailable)
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIPetUsage")
        let files = (FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 5, "app sources found")
        let code = try files.map { file in
            try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .filter { !$0.drop(while: { $0 == " " }).hasPrefix("//") }.joined(separator: "\n")
        }.joined(separator: "\n")
        func count(_ needle: String) -> Int { code.components(separatedBy: needle).count - 1 }
        XCTAssertEqual(count("refresh(fullReindex: true)"), 1, "one App entry point requests a Full Reindex")
        XCTAssertEqual(count(".disabled(model.reindexing || !UsageCoordinator.fullReindexAvailable)"), 1,
                       "the Full Reindex button is disabled while unavailable")
        XCTAssertEqual(count("Text(UsageCoordinator.fullReindexUnavailableReason"), 1, "the caption explains why")
    }

    func testCLIReindexIsRefusedBeforeTouchingTheDataFolder() throws {
        let home = makeTempDir()
        let absent = home.appendingPathComponent("absent-data")
        let r = try runAipet(["reindex"], dataDir: absent, home: home)
        XCTAssertEqual(r.status, 4)
        XCTAssertTrue(r.stderr.contains(UsageCoordinator.fullReindexUnavailableMessage), "得到 \(r.stderr)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path), "不得建立資料目錄")

        let dir = makeTempDir()
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).append([ev("a", daysAgo: 200), ev("b", daysAgo: 1)]), 2)
        let before = try Data(contentsOf: ledgerURL(dir))
        let listing = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        let r2 = try runAipet(["reindex"], dataDir: dir, home: home)
        XCTAssertEqual(r2.status, 4)
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), before, "帳本逐位元組不變")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), listing, "沒有新檔(含鎖檔)")
    }

    /// `report --out` / `diag --out` 指向資料目錄內(直接、經 symlink、`..`、大小寫變體)⇒ exit 1、什麼都不寫;
    /// 指向資料目錄外 ⇒ 照常匯出,且 `--days` 超過 retention 時的說明如實(較舊紀錄保留未刪)。
    func testCLIOutputInsideTheDataFolderIsRefused() throws {
        let home = makeTempDir()
        let dir = home.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).append([ev("a", daysAgo: 1)]), 1)
        let before = try Data(contentsOf: ledgerURL(dir))
        let link = home.appendingPathComponent("link-to-data")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        let inside = [ledgerURL(dir).path,
                      link.appendingPathComponent("ledger.jsonl").path,
                      dir.appendingPathComponent("missing-sub/../ledger.jsonl").path,
                      dir.appendingPathComponent("LEDGER.JSONL").path,
                      dir.path]
        for target in inside {
            for command in ["report", "diag"] {
                let r = try runAipet([command, "--out", target], dataDir: dir, home: home)
                XCTAssertEqual(r.status, 1, "\(command) --out \(target)")
                XCTAssertTrue(r.stdout.contains("refusing to write output inside"), "\(command): \(r.stdout)")
                XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), before, "\(command) --out \(target):帳本不變")
            }
        }

        let outside = home.appendingPathComponent("report.html")
        let ok = try runAipet(["report", "--days", "400", "--out", outside.path], dataDir: dir, home: home)
        XCTAssertEqual(ok.status, 0, "資料目錄外照常匯出(得到 \(ok.stdout) \(ok.stderr))")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertTrue(ok.stdout.contains("Older local records are kept, not deleted, in this build."), "得到 \(ok.stdout)")
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), before)
    }
}
