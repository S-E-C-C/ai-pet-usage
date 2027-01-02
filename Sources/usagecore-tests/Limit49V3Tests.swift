import Foundation
@testable import UsageCore

// Limits across refreshes and restarts: no repeated transitions, no history replay over a committed value.

final class Limit49V3Tests: XCTestCase {

    private func rd(_ provider: String, _ percent: Double, at: String, resetsAt: String? = "2026-01-15T14:00:00Z") -> RateLimitReading {
        RateLimitReading(providerId: provider, observedAt: date(at),
                         primary: RateLimitWindowReading(usedPercent: percent, windowMinutes: 300,
                                                         resetsAt: resetsAt.map(date)),
                         secondary: nil)
    }

    private func isCrossing(_ t: LimitTransition) -> Bool {
        if case .crossedThreshold = t { return true } else { return false }
    }

    private func runRefresh(_ c: UsageCoordinator) -> RefreshOutcome {
        let sem = DispatchSemaphore(value: 0)
        var out: RefreshOutcome?
        Task { out = await c.refresh(); sem.signal() }
        sem.wait()
        return out!
    }

    private func readMarks(_ dir: URL, _ pid: String) throws -> ScanState { try openLedger(dir).scanState(providerId: pid) }

    private func ev(_ id: String, _ pid: String) -> UsageEvent {
        UsageEvent(id: id, providerId: pid, projectId: "/p", projectName: "p", modelId: "m",
                   timestamp: Date().addingTimeInterval(-3600), tokens: TokenBreakdown(input: 10), sourceKind: "mock")
    }

    /// 全量歷史批(rebuildable 全檔重掃的 readings 形態):10@t0 → 85@t1(跨 warn 80)。
    private func historyBatch(_ pid: String) -> [RateLimitReading] {
        [rd(pid, 10, at: "2026-01-15T10:00:00Z"), rd(pid, 85, at: "2026-01-15T10:10:00Z")]
    }

    /// Changed readings commit; a replay is unchanged and writes nothing.
    func testV3ChangedReadingsCommitAndReplayWritesNothing() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir), observer = openLedger(dir)
        guard case .committed = e.ingest(readings: [rd("codex", 40, at: "2026-01-15T09:00:00Z")],
                                         settings: CoreSettings(), now: date("2026-01-15T09:01:00Z")) else {
            XCTAssertTrue(false, "前置:首筆 changed 必 committed"); return
        }
        guard case .committed = e.ingest(readings: [rd("codex", 55, at: "2026-01-15T09:10:00Z")],
                                         settings: CoreSettings(), now: date("2026-01-15T09:11:00Z")) else {
            XCTAssertTrue(false, "前置:第二筆 changed 必 committed"); return
        }
        let revision = observer.revision
        switch e.ingest(readings: [rd("codex", 55, at: "2026-01-15T09:10:00Z")],
                        settings: CoreSettings(), now: date("2026-01-15T09:12:00Z")) {
        case .unchanged:
            XCTAssertEqual(observer.revision, revision, "nothing was written")
        case .committed(let t): XCTAssertTrue(false, "replay 應 unchanged(得到 committed \(t))")
        case .failed(let err): XCTAssertTrue(false, "\(err)")
        }
    }

    // MARK: coordinator

    /// Marks are stored once the limits are.
    func testV3MarksStoredAfterLimitsCommit() throws {
        let dir = makeTempDir()
        let adapter = MockAdapter("codex") { _ in
            (AdapterRefreshResult(events: [self.ev("v3ack", "codex")], rateLimits: self.historyBatch("codex")),
             ScanState(files: ["r1": FileScanMark(offset: 1, size: 1)]))
        }
        let c = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["codex"]),
                                 adapters: [adapter])
        _ = runRefresh(c)
        XCTAssertEqual(try readMarks(dir, "codex").files.isEmpty, false, "watermark adopt 照舊")
    }

    // MARK: restart rows(磁碟態構造 + 新 coordinator)

    /// 構造:兩輪 refresh(歷史 crossings 已發)後按需覆寫磁碟態。
    /// round 1 = 全量歷史 [10,85](crossing 80 已交付);round 2 = [88@t3] changed;
    /// round ≥3 = 全量回放 [10,85,88](restart 後的重掃形態)。
    private func makeReplayAdapter(_ pid: String) -> MockAdapter {
        var round = 0
        return MockAdapter(pid) { _ in
            round += 1
            let batch: [RateLimitReading]
            switch round {
            case 1: batch = self.historyBatch(pid)
            case 2: batch = [self.rd(pid, 88, at: "2026-01-15T10:30:00Z")]
            default: batch = self.historyBatch(pid) + [self.rd(pid, 88, at: "2026-01-15T10:30:00Z")]
            }
            return (AdapterRefreshResult(events: [self.ev("v3r\(round)", pid)], rateLimits: batch),
                    ScanState(files: ["r\(round)": FileScanMark(offset: Int64(round), size: 1)]))
        }
    }

    private func seedTwoRounds(_ dir: URL, _ pid: String, adapters: [MockAdapter]) {
        let c = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: [pid]),
                                 adapters: adapters)
        _ = runRefresh(c)
        _ = runRefresh(c)
    }

    /// Marks lost while limits exist: the logs are read again, but old readings neither raise the percentage again nor
    /// repeat a threshold notification (only a provider with neither is a first contact).
    func testV3Row7ScanStateLossOrdinaryNoHistoricalReplay() throws {
        let dir = makeTempDir()
        seedTwoRounds(dir, "codex", adapters: [makeReplayAdapter("codex")])
        try openLedger(dir).saveScanState(ScanState(), replacing: readMarks(dir, "codex"), providerId: "codex")
        let c2 = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["codex"]),
                                  adapters: [makeReplayAdapter("codex")])
        let out = runRefresh(c2)
        XCTAssertEqual(out.transitions.filter(isCrossing).count, 0,
                       "already announced (got \(out.transitions))")
        let lim = storedLimits(dir)["codex"]
        XCTAssertEqual(lim?.primary?.percent, 88, "I2 擋歷史:percent 不回捲")
        XCTAssertFalse(lim?.primary?.corrected == true, "不得進 full-exemption")
        XCTAssertEqual(try readMarks(dir, "codex").files.isEmpty, false, "marks rebuilt")
    }

    /// An adapter that never stores marks is not on first contact again at every refresh.
    func testV3EmptyMarksAreNotFirstContactAgain() throws {
        let dir = makeTempDir()
        var rounds = 0
        let adapter = MockAdapter("codex") { state in
            rounds += 1
            return (AdapterRefreshResult(events: [self.ev("v3empty\(rounds)", "codex")],
                                         rateLimits: [self.rd("codex", 60, at: "2026-01-15T10:00:00Z")]),
                    state)   // 天然空 watermark:adapter 從不建立 files
        }
        let c = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["codex"]),
                                 adapters: [adapter])
        let o1 = runRefresh(c)
        XCTAssertEqual(o1.insertedEvents, 1, "前置:首輪 append 成功")
        XCTAssertEqual(try readMarks(dir, "codex").files.isEmpty, true, "前置:wm 天然空")
        let o2 = runRefresh(c)
        XCTAssertEqual(o2.insertedEvents, 1, "第二輪仍是 ordinary append(id 去重後 1 筆新)")
    }

    // MARK: #83 preregistered acceptance — G1 / G2(r3 ACCEPT findings,A′ implementation 必含)

    /// G2:新鮮的 official 到期由 sweep 照發(唯一一次通知)。
    func testV3G2FreshOfficialExpiryFiresOnSweep() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        _ = e.ingestTransitions(readings: [rd("claude-code", 60, at: "2026-01-15T17:00:00Z",
                                              resetsAt: "2026-01-15T18:10:00Z")],
                                settings: CoreSettings(), now: date("2026-01-15T17:01:00Z"))
        // official(18:10)在 18:20 到期處理:recency 內 ⇒ 必須照發(唯一一次)。
        let tOff = e.sweepExpiredWindows(now: date("2026-01-15T18:20:30Z"))
        XCTAssertEqual(tOff.filter(isReset).count, 1, "G2:official 到期必須照發(得到 \(tOff))")
    }

    private func isReset(_ t: LimitTransition) -> Bool { if case .reset = t { return true } else { return false } }

    /// U3:fold 換窗(舊窗已過期、尚未 sweep)的合法 official reset 照發。
    func testV3U3FoldRolloverFiresOfficialReset() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        _ = e.ingestTransitions(readings: [rd("claude-code", 60, at: "2026-01-15T17:00:00Z",
                                              resetsAt: "2026-01-15T17:58:00Z")],
                                settings: CoreSettings(), now: date("2026-01-15T17:01:00Z"))
        // 官方新窗讀數(5%@18:06,於 18:06:30 進批;rolloverIsFresh 對 now−observedAt ≤ recency 成立)。
        let tFold = e.ingestTransitions(readings: [rd("claude-code", 5, at: "2026-01-15T18:06:00Z",
                                                      resetsAt: "2026-01-15T22:58:00Z")],
                                        settings: CoreSettings(), now: date("2026-01-15T18:06:30Z"))
        XCTAssertEqual(tFold.filter(isReset).count, 1, "U3:fold 換窗 official 照發(得到 \(tFold))")
    }

    /// U4(first authoritative construction → full fold):first contact 的 decrease-ending
    /// 歷史 [60@t1, 45@t2] 必須得到 45,不得停在 60 + pendingDecrease,也不標 corrected。
    func testV3U4FirstContactUsesFullFold() throws {
        let dir = makeTempDir()
        let adapter = MockAdapter("codex") { _ in
            (AdapterRefreshResult(events: [self.ev("v3u4", "codex")],
                                  rateLimits: [self.rd("codex", 60, at: "2026-01-15T10:00:00Z"),
                                               self.rd("codex", 45, at: "2026-01-15T10:30:00Z")]),
             ScanState(files: ["r1": FileScanMark(offset: 1, size: 1)]))
        }
        let c = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["codex"]),
                                 adapters: [adapter])
        _ = runRefresh(c)
        let lim = storedLimits(dir)["codex"]
        XCTAssertEqual(lim?.primary?.percent, 45,
                       "U4:first contact 用 full fold ⇒ decrease-ending 歷史直接收斂 45")
        XCTAssertEqual(lim?.primary?.pendingDecrease == nil, true, "U4:不得掛 pendingDecrease")
        XCTAssertEqual(lim?.primary?.corrected, false, "nobody has seen the earlier value: nothing was corrected")
    }

    /// CL2(W2):雙 nil-resetsAt 的官方 rollover 照發,不得誤吞。
    func testV3W2NilBoundaryRolloverFiresOfficialReset() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        _ = e.ingestTransitions(readings: [rd("claude-code", 60, at: "2026-01-14T17:00:00Z", resetsAt: nil)],
                                settings: CoreSettings(), now: date("2026-01-14T17:01:00Z"))
        let tRoll = e.ingestTransitions(readings: [rd("claude-code", 5, at: "2026-01-15T18:06:00Z", resetsAt: nil)],
                                        settings: CoreSettings(), now: date("2026-01-15T18:06:30Z"))
        XCTAssertEqual(tRoll.filter(isReset).count, 1, "W2:官方 nil rollover 照發(得到 \(tRoll))")
    }

}
