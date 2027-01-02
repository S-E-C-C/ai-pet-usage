import Foundation
@testable import UsageCore

/// Claude Code 與 Grok 的來源數值邊界:不合法的計數、時間、配額讀值不得終止行程、不得讀成 0 或部分用量,
/// 被拒紀錄在之後的刷新持續回報;合法輸入的結果不變。
final class ProviderInputValidationTests {

    // MARK: - 共用

    /// realpath 正規化(/var → /private/var):adapter 的掃描標記鍵用列舉到的實體路徑,測試要用同一表示查字典。
    private func realTempDir() -> URL {
        let url = makeTempDir()
        guard let rp = realpath(url.path, nil) else { return url }
        defer { free(rp) }
        return URL(fileURLWithPath: String(cString: rp), isDirectory: true)
    }

    private func write(_ url: URL, _ lines: [String]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func append(_ url: URL, _ lines: [String]) throws {
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try h.close()
    }

    // MARK: - Claude Code 用量行

    private func claudeLine(_ n: Int, _ usage: String, message: String? = nil, request: String? = nil) -> String {
        "{\"type\":\"assistant\",\"timestamp\":\"2026-12-24T10:00:\(String(format: "%02d", n)).000Z\",\"requestId\":\"\(request ?? "r\(n)")\","
            + "\"cwd\":\"/synthetic/cc\",\"message\":{\"id\":\"\(message ?? "m\(n)")\",\"model\":\"claude-opus-4-5\",\"usage\":{\(usage)}}}"
    }

    private func claudeFile() -> (root: URL, file: URL) {
        let root = realTempDir()
        return (root, root.appendingPathComponent("-synthetic/s.jsonl"))
    }

    private func claude(_ root: URL) -> ClaudeCodeAdapter {
        ClaudeCodeAdapter(roots: [root], statuslineFiles: [], planConfigFiles: [])
    }

    private func refresh(_ c: UsageCoordinator) -> RefreshOutcome {
        let sem = DispatchSemaphore(value: 0)
        var out: RefreshOutcome?
        Task { out = await c.refresh(); sem.signal() }
        sem.wait()
        return out!
    }

    private func isComplete(_ r: AdapterRefreshResult) -> Bool {
        if case .complete = r.completeness { return true }
        return false
    }

    /// 之前:`Int.max + 1` 在 `tokens.total` 溢位,行程終止。
    func testClaudeCountAboveTheBoundRejectsTheWholeLine() throws {
        let (root, file) = claudeFile()
        try write(file, [claudeLine(1, "\"input_tokens\":9223372036854775807,\"output_tokens\":1"),
                         claudeLine(2, "\"input_tokens\":9007199254740993,\"output_tokens\":0"),
                         claudeLine(3, "\"input_tokens\":9007199254740992,\"output_tokens\":0")])
        let (r, _) = try claude(root).refreshUsage(state: ScanState())
        XCTAssertEqual(r.events.map(\.id), ["cc:m3:r3"], "2^53 本身合法;超過即整行無效")
        XCTAssertEqual(r.events.first?.tokens.input, 9_007_199_254_740_992)
        XCTAssertEqual(r.parseErrors, 2)
        XCTAssertFalse(isComplete(r))
    }

    /// 之前:`-5` 與 `5` 在同一行相加成 0,顯示成合法的「0 tokens」。
    func testClaudeNegativeCountRejectsTheWholeLine() throws {
        let (root, file) = claudeFile()
        try write(file, [claudeLine(1, "\"input_tokens\":-5,\"output_tokens\":5"),
                         claudeLine(2, "\"input_tokens\":1,\"output_tokens\":2,\"cache_creation\":{\"ephemeral_5m_input_tokens\":-1}")])
        let (r, _) = try claude(root).refreshUsage(state: ScanState())
        XCTAssertTrue(r.events.isEmpty, "不產生零用量或部分用量")
        XCTAssertEqual(r.parseErrors, 2)
        XCTAssertFalse(isComplete(r))
    }

    func testClaudeRejectedLineDoesNotOccupyTheMessageId() throws {
        let (root, file) = claudeFile()
        try write(file, [claudeLine(1, "\"input_tokens\":-5,\"output_tokens\":5", message: "m1", request: "r1"),
                         claudeLine(2, "\"input_tokens\":10,\"output_tokens\":5", message: "m1", request: "r1")])
        let (r, _) = try claude(root).refreshUsage(state: ScanState())
        XCTAssertEqual(r.events.map(\.id), ["cc:m1:r1"])
        XCTAssertEqual(r.events.first?.tokens, TokenBreakdown(input: 10, output: 5))
        XCTAssertEqual(r.parseErrors, 1)
    }

    func testClaudeValidLinesAreUnchanged() throws {
        let (root, file) = claudeFile()
        try write(file, [claudeLine(1, "\"input_tokens\":100,\"output_tokens\":5"),
                         claudeLine(2, "\"input_tokens\":0,\"output_tokens\":0"),
                         claudeLine(3, "\"input_tokens\":7,\"output_tokens\":9,\"cache_read_input_tokens\":1000,\"cache_creation_input_tokens\":30"),
                         claudeLine(4, "\"input_tokens\":1,\"output_tokens\":1,\"cache_creation\":{\"ephemeral_5m_input_tokens\":3,\"ephemeral_1h_input_tokens\":4}"),
                         claudeLine(5, "\"input_tokens\":null,\"output_tokens\":6")])
        let (r, state) = try claude(root).refreshUsage(state: ScanState())
        XCTAssertEqual(r.events.map(\.tokens), [TokenBreakdown(input: 100, output: 5),
                                                TokenBreakdown(input: 7, output: 9, cacheRead: 1000, cacheWrite5m: 30),
                                                TokenBreakdown(input: 1, output: 1, cacheWrite5m: 3, cacheWrite1h: 4),
                                                TokenBreakdown(input: 0, output: 6)])
        XCTAssertEqual(r.parseErrors, 0)
        XCTAssertTrue(isComplete(r))
        XCTAssertEqual(state.files[file.path]?.offset, Int64(try Data(contentsOf: file).count))
        XCTAssertNil(state.files[file.path]?.context, "沒有被拒紀錄的檔案,掃描標記與先前相同")
    }

    /// 被拒紀錄留在檔案裡:之後沒有新內容的刷新也要回報,掃描維持不完整;新的合法行照常收。
    func testClaudeRejectedLinesStayReportedOnLaterRefreshes() throws {
        let (root, file) = claudeFile()
        try write(file, [claudeLine(1, "\"input_tokens\":-5,\"output_tokens\":5"), claudeLine(2, "\"input_tokens\":10,\"output_tokens\":1")])
        let a = claude(root)
        let (r1, s1) = try a.refreshUsage(state: ScanState())
        XCTAssertEqual(r1.events.count, 1)
        XCTAssertEqual(r1.parseErrors, 1)
        XCTAssertEqual(s1.files[file.path]?.context, ["rejected": "1"])

        let (r2, s2) = try a.refreshUsage(state: s1)
        XCTAssertTrue(r2.events.isEmpty)
        XCTAssertEqual(r2.parseErrors, 1, "沒有新內容時仍回報")
        XCTAssertFalse(isComplete(r2))
        XCTAssertEqual(s2, s1)

        try append(file, [claudeLine(3, "\"input_tokens\":20,\"output_tokens\":2")])
        let (r3, s3) = try a.refreshUsage(state: s2)
        XCTAssertEqual(r3.events.map(\.id), ["cc:m3:r3"])
        XCTAssertEqual(r3.parseErrors, 1)
        XCTAssertEqual(s3.files[file.path]?.context, ["rejected": "1"])

        try write(file, [claudeLine(4, "\"input_tokens\":1,\"output_tokens\":1")])   // 檔案被重寫得更短 → 從 0 重掃、重新計數
        let (r4, s4) = try a.refreshUsage(state: s3)
        XCTAssertEqual(r4.events.map(\.id), ["cc:m4:r4"])
        XCTAssertEqual(r4.parseErrors, 0)
        XCTAssertTrue(isComplete(r4))
        XCTAssertNotNil(s4.files[file.path])
        XCTAssertNil(s4.files[file.path]?.context)
    }

    func testStoredRejectedCountIsReadWithinItsBound() {
        XCTAssertEqual(SourceValue.storedRejected(["rejected": "3"]), 3)
        XCTAssertEqual(SourceValue.storedRejected(["rejected": "2147483647"]), 2_147_483_647)
        XCTAssertEqual(SourceValue.storedRejected(["rejected": "2147483648"]), 1, "超出上限 = 受損,至少 1 筆")
        XCTAssertEqual(SourceValue.storedRejected(["rejected": "9223372036854775807"]), 1)
        XCTAssertEqual(SourceValue.storedRejected(["rejected": "0"]), 1, "鍵只在大於 0 時寫入")
        XCTAssertEqual(SourceValue.storedRejected(["rejected": "-4"]), 1)
        XCTAssertEqual(SourceValue.storedRejected(["rejected": "abc"]), 1)
        XCTAssertEqual(SourceValue.storedRejected(["cwd": "/x"]), 0)
        XCTAssertEqual(SourceValue.storedRejected(nil), 0)
    }

    /// 受損的掃描狀態檔:存下的被拒數讀不懂或超大時,不得終止行程(多檔相加)、不得讀成 0。
    func testCorruptStoredRejectedCountsNeverTrapAndStayVisible() throws {
        let root = realTempDir()
        let files = (1...3).map { root.appendingPathComponent("-synthetic/s\($0).jsonl") }
        var marks: [String: FileScanMark] = [:]
        for (f, stored) in zip(files, ["9223372036854775807", "abc", "2"]) {
            try write(f, [claudeLine(1, "\"input_tokens\":1,\"output_tokens\":1")])
            let size = Int64(try Data(contentsOf: f).count)
            marks[f.path] = FileScanMark(offset: size, size: size, context: ["rejected": stored])
        }
        let (r, s) = try claude(root).refreshUsage(state: ScanState(files: marks))
        XCTAssertEqual(r.parseErrors, 1 + 1 + 2, "讀不懂或超大 = 至少 1 筆;合法值照用")
        XCTAssertFalse(isComplete(r))
        XCTAssertEqual(s, ScanState(files: marks), "沒有新內容:狀態不變")

        let (groot, gfile) = grokFile()
        try write(gfile, [grokRecord(1, total: "100")])
        let gsize = Int64(try Data(contentsOf: gfile).count)
        let gstate = ScanState(files: [gfile.path: FileScanMark(offset: 0, size: gsize,
                                                                context: ["total": "0", "baseline": "0", "rejected": "9223372036854775807"])])
        let (gr, gs) = try grok(groot).refreshUsage(state: gstate)
        XCTAssertEqual(inputs(gr), [100])
        XCTAssertEqual(gr.parseErrors, 1)
        XCTAssertEqual(gs.files[gfile.path]?.context?["rejected"], "1", "以可確定的下限寫回")
    }

    // MARK: - Claude statusline 配額讀值

    private func statusline(_ five: String) throws -> RateLimitReading? {
        let url = makeTempDir().appendingPathComponent("claude-statusline.json")
        try write(url, ["{\"rate_limits\":{\"five_hour\":\(five),\"seven_day\":{\"used_percentage\":12,\"resets_at\":1767000000}}}"])
        return ClaudeCodeAdapter.readStatuslineRateLimits(from: [url]).first
    }

    /// 之前:負值與 `false` 都顯示成 5h 0.0%。
    func testInvalidStatuslinePercentYieldsNoReadingInsteadOfZero() throws {
        for bad in ["-5", "false", "true", "\"50\"", "-0.5"] {
            let r = try statusline("{\"used_percentage\":\(bad),\"resets_at\":1767000000}")
            XCTAssertNil(r?.primary, "used_percentage \(bad) → 沒有 5h 讀值")
            XCTAssertEqual(r?.secondary?.usedPercent, 12, "另一個窗口不受影響")
        }
        XCTAssertEqual(try statusline("{\"used_percentage\":0,\"resets_at\":1767000000}")?.primary?.usedPercent, 0, "數值 0 合法")
        XCTAssertEqual(try statusline("{\"used_percentage\":1,\"resets_at\":1767000000}")?.primary?.usedPercent, 1, "數值 1 合法")
        XCTAssertEqual(try statusline("{\"used_percentage\":120.5,\"resets_at\":1767000000}")?.primary?.usedPercent, 120.5, "超過 100 照舊保留")
    }

    func testStatuslineAliasIsUsedOnlyWhenThePreferredKeyIsAbsent() throws {
        XCTAssertNil(try statusline("{\"used_percentage\":false,\"used_percent\":70}")?.primary, "有寫但不合法:不得改用別名")
        XCTAssertNil(try statusline("{\"used_percentage\":-1,\"used_percent\":70}")?.primary)
        XCTAssertEqual(try statusline("{\"used_percentage\":null,\"used_percent\":70}")?.primary?.usedPercent, 70)
        XCTAssertEqual(try statusline("{\"used_percent\":70}")?.primary?.usedPercent, 70)
        XCTAssertEqual(try statusline("{\"used_percentage\":30,\"used_percent\":70}")?.primary?.usedPercent, 30)
    }

    /// 之前:`1e20` 讓倒數換算終止行程;`-1e20` 存進限額狀態後讀不回來,之後的刷新一直被略過。
    func testOutOfRangeStatuslineResetIsUnknownAndThePercentIsKept() throws {
        for bad in ["1e20", "-1e20", "-1", "253402300800", "true", "\"soon\""] {
            let w = try statusline("{\"used_percentage\":36.5,\"resets_at\":\(bad)}")?.primary
            XCTAssertEqual(w?.usedPercent, 36.5, "resets_at \(bad):百分比照收")
            XCTAssertNil(w?.resetsAt, "resets_at \(bad) → 未知")
        }
        let ok = try statusline("{\"used_percentage\":36.5,\"resets_at\":1767000000}")?.primary
        XCTAssertEqual(ok?.resetsAt, Date(timeIntervalSince1970: 1_767_000_000))
    }

    /// 端到端:極端的重置時刻不會讓限額狀態檔變得讀不回來,修好之後的讀值照常收下。
    func testExtremeStatuslineResetDoesNotStickTheLimitsState() throws {
        let dir = makeTempDir()
        let sl = dir.appendingPathComponent("claude-statusline.json")
        let root = makeTempDir()
        func coordinator() -> UsageCoordinator {
            UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["claude-code"]),
                             adapters: [ClaudeCodeAdapter(roots: [root], statuslineFiles: [sl], planConfigFiles: [])])
        }
        let soon = Int(Date().timeIntervalSince1970) + 7200
        try write(sl, ["{\"rate_limits\":{\"five_hour\":{\"used_percentage\":36.5,\"resets_at\":-1e20},\"seven_day\":{\"used_percentage\":12,\"resets_at\":\(soon)}}}"])
        _ = refresh(coordinator())
        try write(sl, ["{\"rate_limits\":{\"five_hour\":{\"used_percentage\":41,\"resets_at\":\(soon)},\"seven_day\":{\"used_percentage\":12,\"resets_at\":\(soon)}}}"])
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: sl.path)
        let out = refresh(coordinator())
        XCTAssertFalse(out.skipped, "限額狀態檔仍可讀,刷新沒有被略過")
        XCTAssertEqual(out.dashboard.limitStates.first { $0.providerId == "claude-code" }?.fiveHour.usedPercent, 41)
    }

    // MARK: - Grok 累計計數器

    private func grokFile() -> (root: URL, file: URL) {
        let root = realTempDir()
        return (root, root.appendingPathComponent("%2Fsynthetic%2Fgk/11111111-1111-1111-1111-111111111111/updates.jsonl"))
    }

    private func grokRecord(_ n: Int, time: String? = "T", total: String?, agentMs: String? = nil) -> String {
        var meta: [String] = []
        if let total { meta.append("\"totalTokens\":\(total)") }
        meta.append("\"eventId\":\"e\(n)\"")
        if let agentMs { meta.append("\"agentTimestampMs\":\(agentMs)") }
        let t = time == "T" ? String(Int(Date().timeIntervalSince1970) - 600 + n) : time
        return "{" + (t.map { "\"timestamp\":\($0)," } ?? "") + "\"params\":{\"_meta\":{" + meta.joined(separator: ",") + "}}}"
    }

    private func grok(_ root: URL) -> GrokCodeAdapter { GrokCodeAdapter(roots: [root], billingLogFiles: []) }

    private func inputs(_ r: AdapterRefreshResult) -> [Int] { r.events.map(\.tokens.input) }

    /// 之前:`1e19` 經 Double 轉 Int 時終止行程。
    func testGrokCountOutsideTheIntegerRangeIsRejected() throws {
        let (root, file) = grokFile()
        try write(file, [grokRecord(1, total: "1e19"), grokRecord(2, total: "30")])
        let (r, _) = try grok(root).refreshUsage(state: ScanState())
        XCTAssertEqual(inputs(r), [30])
        XCTAssertEqual(r.parseErrors, 1)
        XCTAssertFalse(isComplete(r))
    }

    /// 之前:`-5` 被當成新基準,下一筆 130 算成 135(多算)。
    func testGrokInvalidCountDoesNotMoveTheBaseline() throws {
        let (root, file) = grokFile()
        try write(file, [grokRecord(1, total: "100"), grokRecord(2, total: "-5"), grokRecord(3, total: "100.5"),
                         grokRecord(4, total: "\"abc\""), grokRecord(5, total: "9007199254740993"), grokRecord(6, total: "130")])
        let (r, _) = try grok(root).refreshUsage(state: ScanState())
        XCTAssertEqual(inputs(r), [100, 30], "成長由下一筆合法紀錄承接,不多不少")
        XCTAssertEqual(r.parseErrors, 4)
    }

    func testGrokValidRecordsAreUnchanged() throws {
        let (root, file) = grokFile()
        try write(file, [grokRecord(1, total: "100"), grokRecord(2, total: "250.0"), grokRecord(3, total: "2.5e2"),
                         grokRecord(4, total: "60"), grokRecord(5, total: "1e3"), grokRecord(6, total: nil)])
        let (r, state) = try grok(root).refreshUsage(state: ScanState())
        XCTAssertEqual(inputs(r), [100, 150, 940], "整數值的浮點寫法照舊;倒退重設基準、不產生事件")
        XCTAssertEqual(r.parseErrors, 0)
        XCTAssertTrue(isComplete(r))
        XCTAssertEqual(state.files[file.path]?.context?["total"], "1000")
        XCTAssertNil(state.files[file.path]?.context?["rejected"])
    }

    /// 之前:`1e300` 秒的時間戳存進帳本後,之後的刷新一直被略過,後來的合法紀錄也沒被計入。
    func testGrokOutOfRangeTimestampIsRejectedAndTheNextValidRecordCarriesTheGrowth() throws {
        let (root, file) = grokFile()
        try write(file, [grokRecord(1, time: "1e300", total: "1000")])
        let a = grok(root)
        let (r1, s1) = try a.refreshUsage(state: ScanState())
        XCTAssertTrue(r1.events.isEmpty)
        XCTAssertEqual(r1.parseErrors, 1)
        let (again, sAgain) = try a.refreshUsage(state: s1)
        XCTAssertTrue(again.events.isEmpty)
        XCTAssertEqual(again.parseErrors, 1, "沒有新內容時仍回報")
        XCTAssertFalse(isComplete(again))
        XCTAssertEqual(sAgain, s1)
        try append(file, [grokRecord(2, total: "1500")])
        let (r2, _) = try a.refreshUsage(state: s1)
        XCTAssertEqual(inputs(r2), [1500], "基準沒有被無效紀錄推進")
        XCTAssertEqual(r2.parseErrors, 1, "被拒紀錄持續回報")
    }

    func testGrokTimestampSourcesAreJudgedInOrder() throws {
        let (root, file) = grokFile()
        let ms = String(Int(Date().timeIntervalSince1970 - 300) * 1000)
        try write(file, [grokRecord(1, time: "\"bad\"", total: "10"),                  // 有寫但型別錯、無後援 → 無效
                         grokRecord(2, time: "-1e20", total: "20", agentMs: "1e300"),  // 兩個都超出範圍 → 無效
                         grokRecord(3, time: "1e300", total: "30", agentMs: ms),       // 第一個不合法 → 用合法的後援
                         grokRecord(4, time: nil, total: "40"),                        // 兩個都沒寫 → 照舊略過
                         grokRecord(5, time: ms, total: "55")])                        // 毫秒寫法(> 1e12)照舊
        let (r, _) = try grok(root).refreshUsage(state: ScanState())
        XCTAssertEqual(inputs(r), [30, 25])
        XCTAssertEqual(r.events.first?.timestamp, Date(timeIntervalSince1970: Double(ms)! / 1000))
        XCTAssertEqual(r.parseErrors, 2)
    }

    /// 已存的基準不合法(舊版存下的負值、壞字串):計一次無效、以目前值重新定基準、不產生事件。
    func testGrokInvalidStoredBaselineRebaselinesWithoutAnEvent() throws {
        for stored in ["-5", "abc", "", "99999999999999999999"] {
            let (root, file) = grokFile()
            try write(file, [grokRecord(1, total: "500"), grokRecord(2, total: "520"), grokRecord(3, total: "530")])
            let size = Int64(try Data(contentsOf: file).count)
            let firstLine = Int64(grokRecord(1, total: "500").utf8.count + 1)
            let state = ScanState(files: [file.path: FileScanMark(offset: firstLine, size: size,
                                                                   context: ["total": stored, "baseline": "1"])])
            let (r, s) = try grok(root).refreshUsage(state: state)
            XCTAssertEqual(inputs(r), [10], "stored \(stored):520 重新定基準、不產生事件;之後的成長照常")
            XCTAssertEqual(r.parseErrors, 1)
            XCTAssertEqual(s.files[file.path]?.context?["total"], "530")
            XCTAssertEqual(s.files[file.path]?.context?["rejected"], "1")
        }
    }

    // MARK: - 重置倒數的換算

    func testResetConversionsOutsideTheDateDomainAreUnknown() {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        for far in [1e20, -1e20, 253_402_300_800, 1e300] {
            XCTAssertEqual(ResetLabel.countdown(to: Date(timeIntervalSince1970: far), now: now), "—", "\(far)")
        }
        XCTAssertEqual(ResetLabel.countdown(to: now.addingTimeInterval(-3600), now: now), "now", "一般的過去重置照舊")
        XCTAssertEqual(ResetLabel.countdown(to: now.addingTimeInterval(3 * 3600 + 120), now: now), "3h 2m")
        XCTAssertEqual(ResetLabel.countdown(to: now.addingTimeInterval(80 * 3600), now: now), "3d 8h")
    }

    /// 之前:`Int(...)` 對範圍外的重置時刻終止行程(診斷報告的「幾分鐘後重置」)。
    func testDiagnosticResetMinutesOutsideTheDateDomainAreUnknown() {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        func resetIn(_ at: Date) -> Int?? {
            var dash = DashboardState.empty
            dash.snapshots = [UsageSnapshot(providerId: "claude-code", displayName: "Claude Code", status: .healthy,
                                            sourceDescription: "x")]
            dash.limitStates = [ProviderLimitState(
                providerId: "claude-code",
                fiveHour: LimitWindowState(usedPercent: 36.5, resetAt: at, windowMinutes: 300, confidence: .high),
                weekly: LimitWindowState(usedPercent: 12, resetAt: now.addingTimeInterval(7200), windowMinutes: 10080,
                                         confidence: .high))]
            let r = DiagnosticReport.collect(dashboard: dash, sourceStates: [], settings: CoreSettings(),
                                             app: DiagnosticAppInfo(version: "0.0.0", channel: .release, os: "x"), now: now)
            XCTAssertEqual(r.providers.first?.weekly?.resetInMinutes, 120, "另一個窗口照常")
            XCTAssertEqual(r.providers.first?.fiveHour?.usedPercent, 36.5, "百分比照收")
            return r.providers.first.map { $0.fiveHour?.resetInMinutes }
        }
        for far in [1e20, -1e20, 253_402_300_800, 1e300] {
            XCTAssertEqual(resetIn(Date(timeIntervalSince1970: far)), .some(nil), "\(far) → 未知")
        }
        XCTAssertEqual(resetIn(now.addingTimeInterval(-600)), .some(0), "一般的過去重置照舊是 0")
        XCTAssertEqual(resetIn(now.addingTimeInterval(3 * 3600)), .some(180))
    }
}
