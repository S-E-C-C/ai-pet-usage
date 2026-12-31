import Foundation
@testable import UsageCore

// #44: an unreadable or damaged state file is never treated as empty and never overwritten.

final class DataIntegrityReadTests: XCTestCase {
    private func event(_ id: String, _ ts: String) -> UsageEvent {
        UsageEvent(id: id, providerId: "codex", timestamp: ISO8601.parse(ts) ?? Date(timeIntervalSince1970: 0),
                   tokens: TokenBreakdown(input: 100), sourceKind: "test")
    }

    // acceptance #1:帳本存在但讀不到(權限)→ poisoned,不得當空。
    func testUnreadableLedgerIsPoisonedNotEmpty() throws {
        let dir = makeTempDir()
        let file = dir.appendingPathComponent("ledger.jsonl")
        try ledgerLines([event("e1", "2026-01-15T10:00:00Z")]).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        guard (try? Data(contentsOf: file)) == nil else { throw XCTSkip("環境允許擁有者讀取 mode 0 檔案(如 root)→ 無法模擬不可讀帳本") }
        let ledger = openLedger(dir)
        XCTAssertNotNil(ledger.loadError, "unreadable ledger → refused, not silently empty")
        XCTAssertTrue(ledger.allEvents.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        ledger.recover()
        XCTAssertNil(ledger.loadError)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["e1"], "imported once it can be read")
    }

    // acceptance #2:整份 malformed 帳本 → poisoned;load 為唯讀,檔案逐位元組保留待救回。
    func testMalformedLedgerPoisonedAndPreserved() throws {
        let dir = makeTempDir()
        let file = dir.appendingPathComponent("ledger.jsonl")
        let garbage = Data("not json at all\nnor this line either\n".utf8)
        try garbage.write(to: file)
        let ledger = openLedger(dir)
        XCTAssertNotNil(ledger.loadError, "all-garbage ledger → poisoned (malformed)")
        XCTAssertEqual(try Data(contentsOf: file), garbage, "poisoned ledger preserved byte-for-byte")
    }

    // 反向 sanity:含斷尾片段但仍有有效事件 → 不 poison(維持既有斷尾→續寫復原)。
    func testValidLedgerWithTornTailNotPoisoned() throws {
        let dir = makeTempDir()
        let file = dir.appendingPathComponent("ledger.jsonl")
        var seed = Data()
        seed.append(try AtomicJSON.encoder().encode(event("ok", "2026-01-15T10:00:00Z")))
        seed.append(0x0A)
        seed.append(Data(#"{"id":"torn"#.utf8))
        try seed.write(to: file)
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["ok"])
    }

    // acceptance #3:scan-state 讀取三態——missing → nil;malformed → throw(不得靜默當空)。
    func testScanStateReadOrThrowTriState() throws {
        let url = makeTempDir().appendingPathComponent("scan-state.json")
        XCTAssertNil(try AtomicJSON.readOrThrow([String: ScanState].self, from: url))   // missing → nil
        try Data("{ not valid json".utf8).write(to: url)
        var threw = false
        do { _ = try AtomicJSON.readOrThrow([String: ScanState].self, from: url) } catch { threw = true }
        XCTAssertTrue(threw, "malformed scan-state → throw (不得靜默當空)")
    }

    // acceptance #3: stored limits that cannot be read are not overwritten, and the refresh stops.
    func testUnreadableStoredLimitsAreNotOverwritten() throws {
        let dir = makeTempDir()
        let file = limitsFile(dir)
        try Data("{ not valid json".utf8).write(to: file)
        let limits = LimitEngine(dataDir: dir)
        XCTAssertNotNil(limits.loadError)
        let window = RateLimitWindowReading(usedPercent: 40, windowMinutes: 300, resetsAt: nil)
        guard case .failed = limits.ingest(readings: [RateLimitReading(providerId: "codex", observedAt: Date(), primary: window, secondary: nil)],
                                           settings: CoreSettings()) else { XCTAssertTrue(false, "must fail"); return }
        XCTAssertEqual(try Data(contentsOf: file), Data("{ not valid json".utf8))
        try FileManager.default.removeItem(at: file)
        limits.reload()
        XCTAssertNil(limits.loadError)
    }

    // acceptance #4:append 落盤失敗 → 記憶體完全回復(無 split-brain),writeError 設立,檔案未變。
    func testAppendWriteFailureChangesNothing() throws {
        let dir = makeTempDir()
        let ledger = openLedger(dir)
        ledger.add([event("e1", "2026-01-15T10:00:00Z")])
        let database = try rawDatabase(dir)
        try database.failEventInserts()
        let revision = ledger.revision
        XCTAssertThrows { try ledger.append([event("e2", "2026-01-15T11:00:00Z")]) }
        XCTAssertEqual(ledger.allEvents.map(\.id), ["e1"])
        XCTAssertEqual(ledger.revision, revision)
        try database.allowEventInserts()
        XCTAssertEqual(try ledger.append([event("e2", "2026-01-15T11:00:00Z")]), 1)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["e1", "e2"])
    }

    // acceptance #5:compact 落盤失敗 → 舊記憶體與舊檔案皆保留。
    func testFailedExpiryDeletionKeepsEverything() throws {
        let dir = makeTempDir()
        let ledger = openLedger(dir)
        ledger.add([event("old", "2020-01-01T00:00:00Z"), event("older", "2019-01-01T00:00:00Z"), event("recent", "2026-01-15T10:00:00Z")])
        // Rows are deleted one by one; the failure on the second must bring the first back.
        try rawDatabase(dir).execute("""
            CREATE TRIGGER failDelete BEFORE DELETE ON events WHEN OLD.id = 'old' BEGIN SELECT RAISE(ABORT, 'injected'); END
            """)
        XCTAssertThrows { try ledger.deleteExpired(retentionDays: 30, now: ISO8601.parse("2026-01-20T00:00:00Z")!) }
        XCTAssertEqual(ledger.allEvents.map(\.id), ["older", "old", "recent"])
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["older", "old", "recent"])
    }
}

// MARK: - mock adapter and refresh

private func diEvent(_ id: String, provider: String = "mock", at ts: Date = Date().addingTimeInterval(-3600),
                     sourcePath: String? = "/mock/source.jsonl") -> UsageEvent {
    UsageEvent(id: id, providerId: provider, timestamp: ts, tokens: TokenBreakdown(input: 100),
               sourceKind: "mock", sourcePath: sourcePath)
}

final class MockAdapter: ProviderAdapter {
    let providerId: String
    var reportedLimitCapability: ReportedLimitCapability { .notProvided }
    private let make: (ScanState) -> (AdapterRefreshResult, ScanState)
    var lastSeenState: ScanState?
    /// #83 clearing-2 W1 測試面:模擬暫時 unavailable(default nil = 既有恆 available 行為)。
    var availabilityOverride: ProviderAvailability?
    init(_ providerId: String, make: @escaping (ScanState) -> (AdapterRefreshResult, ScanState)) {
        self.providerId = providerId
        self.make = make
    }
    var displayName: String { providerId }
    var roots: [URL] { [] }
    var watchFiles: [URL] { [] }
    func detectAvailability() -> ProviderAvailability {
        return availabilityOverride ?? ProviderAvailability(available: true, detail: "mock")
    }
    func refreshUsage(state: ScanState) throws -> (AdapterRefreshResult, ScanState) {
        lastSeenState = state
        return make(state)
    }
    func explainDataSources() -> String { "mock" }
    func explainRequiredPermissions() -> String { "mock" }
}

private func settingsEnabling(_ pid: String) -> CoreSettings {
    var s = CoreSettings()
    s.enabledProviders = [pid]
    return s
}

final class DataIntegrityRefreshTests: XCTestCase {

    // An adapter that finds nothing (logs deleted) must not remove history.
    func testEmptyScanKeepsHistory() throws {
        let dir = makeTempDir()
        openLedger(dir).add([diEvent("old-1")])
        let mock = MockAdapter("mock") { _ in (AdapterRefreshResult(), ScanState()) }
        let coord = UsageCoordinator(dataDir: dir, settings: settingsEnabling("mock"), adapters: [mock])
        XCTAssertFalse(refreshAndWait(coord).skipped)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["old-1"])
    }

    // #6:持鎖後嚴格採用磁碟 scan-state;另一「行程」改寫後本行程採用之(陳舊記憶體進度不得復活)。
    func testStrictDiskAdoptionOfScanState() throws {
        let dir = makeTempDir()
        var advanced = ScanState()
        advanced.files["/x/log"] = FileScanMark(offset: 999, size: 999)
        let mock = MockAdapter("mock") { _ in (AdapterRefreshResult(events: [diEvent("e1")]), advanced) }
        let coord = UsageCoordinator(dataDir: dir, settings: settingsEnabling("mock"), adapters: [mock])
        _ = refreshAndWait(coord)
        XCTAssertEqual(try openLedger(dir).scanState(providerId: "mock"), advanced)
        try openLedger(dir).saveScanState(ScanState(), replacing: advanced, providerId: "mock")   // another process
        _ = refreshAndWait(coord)
        XCTAssertEqual(mock.lastSeenState?.files.isEmpty, true, "marks are read from the database at every refresh")
    }

    func testAppendAfterForeignWriteStoresAnIdOnce() throws {
        let dir = makeTempDir()
        let a = openLedger(dir)
        a.add([diEvent("a1")])
        openLedger(dir).add([diEvent("foreign-x")])
        XCTAssertEqual(try a.append([diEvent("foreign-x"), diEvent("a2")]), 1)
        XCTAssertEqual(Set(a.allEvents.map(\.id)), ["a1", "foreign-x", "a2"])
        XCTAssertEqual(a.allEvents.count, 3)
    }

    func testIdOfUnreadableLineCanBeStoredOnceWhenReadFromItsLog() throws {
        let dir = makeTempDir()
        let raw = #"{"id":"rr-x","providerId":"mock","timestamp":"not-an-iso-date","tokens":{"input":2,"output":0,"cacheRead":0,"cacheWrite5m":0,"cacheWrite1h":0},"sourceKind":"mock"}"#
        try (ledgerLines([diEvent("rr-a")]) + Data((raw + "\n").utf8)).write(to: dir.appendingPathComponent("ledger.jsonl"))
        let ledger = openLedger(dir)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["rr-a"], "the unreadable line is not counted")
        XCTAssertTrue(ledger.hasUnreadableLines(providerId: "mock"))
        XCTAssertEqual(try ledger.append([diEvent("rr-x")]), 0)
        XCTAssertEqual(try ledger.append([diEvent("rr-x")]), 0)
        XCTAssertEqual(ledger.totals(in: DateInterval(start: .distantPast, end: .distantFuture)).input, 100)
    }

    // Logs older than the retention period are read again after lost marks; their events must not stay.
    func testRefreshAppliesRetentionCutoff() throws {
        let dir = makeTempDir()
        openLedger(dir).add([diEvent("genuinely-stale", at: Date().addingTimeInterval(-200 * 86400))])
        let mark = ScanState(files: ["/x/log": FileScanMark(offset: 9, size: 9)])
        let mock = MockAdapter("mock") { state in
            state == mark ? (AdapterRefreshResult(), state)
                : (AdapterRefreshResult(events: [diEvent("fresh"), diEvent("expired", at: Date().addingTimeInterval(-200 * 86400))]), mark)
        }
        var s = settingsEnabling("mock"); s.retentionDays = 92
        let coord = UsageCoordinator(dataDir: dir, settings: s, adapters: [mock])
        XCTAssertEqual(refreshAndWait(coord).insertedEvents, 1)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["fresh"], "expired usage is not stored at all")
        XCTAssertEqual(refreshAndWait(coord).insertedEvents, 0)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["fresh"])
    }
}

final class DataIntegrityLedgerTests: XCTestCase {

    // #14:新品質通知在可分享 sink 被辨識為誠實、無原文、不說 success/completed。
    func testQualityNotesShareSafeAndHonest() throws {
        let stateRead = PrivacyRedaction.safeDataQuality("state read failed — refresh skipped; data preserved")
        XCTAssertFalse(stateRead.contains("/"), "無路徑")
        XCTAssertTrue(stateRead.lowercased().contains("preserved"))
        XCTAssertEqual(PrivacyRedaction.safeDataQuality("codex: limits could not be saved — the logs are read again at the next refresh"),
                       "codex: limits could not be saved — will retry next refresh")
    }

    // An old ledger without events next to marks that say "all read": the logs must be read again, or their usage is lost.
    func testEmptyOldLedgerMeansReadingTheLogsAgain() throws {
        for content in ["", "\n\n\n"] {
            let dir = makeTempDir(), root = makeTempDir()
            let file = dir.appendingPathComponent("ledger.jsonl")
            let stamp = ISO8601.format(Date().addingTimeInterval(-3600))
            try Data((#"{"type":"assistant","timestamp":"\#(stamp)","requestId":"r","message":{"id":"m","model":"claude-opus-4-6","#
                + #""usage":{"input_tokens":1,"output_tokens":5}}}"# + "\n").utf8).write(to: root.appendingPathComponent("a.jsonl"))
            let adapter = ClaudeCodeAdapter(roots: [root], statuslineFiles: [], planConfigFiles: [])
            let (_, marks) = try adapter.refreshUsage(state: ScanState())
            XCTAssertEqual(marks.files.count, 1)
            try AtomicJSON.write(["claude-code": marks], to: dir.appendingPathComponent("scan-state.json"))
            try Data(content.utf8).write(to: file)
            let coordinator = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["claude-code"]), adapters: [adapter])
            XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 1)
            XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 0)
            XCTAssertTrue(try Data(contentsOf: file).starts(with: Data(content.utf8)))
            XCTAssertEqual(openLedger(dir).allEvents.count, 1)
        }
    }

    // R2-MF4(鎖定 round-1 折衷 + ADR 記錄的格式級限制):有效行中夾一壞的「已收尾」行 → 仍健康(容忍),
    // 只有「非空且零有效事件」才 poison。此為既有斷尾-續寫復原的必然代價(中段偵測與斷尾容忍不可兼得)。
    // 任何改為「中段行也 poison」都會在此顯性失敗,逼出有意識的決定。
    func testValidRowsWithCorruptMiddleRowStayHealthy() throws {
        let dir = makeTempDir()
        let file = dir.appendingPathComponent("ledger.jsonl")
        let enc = AtomicJSON.encoder()
        var data = Data()
        data.append(try enc.encode(diEvent("v1"))); data.append(0x0A)
        data.append(Data("{corrupt middle line}".utf8)); data.append(0x0A)   // 已收尾的壞行
        data.append(try enc.encode(diEvent("v2"))); data.append(0x0A)
        try data.write(to: file)
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError, "有效行存在時容忍壞行(round-1 折衷;斷尾-續寫復原的代價)")
        XCTAssertEqual(Set(ledger.allEvents.map(\.id)), ["v1", "v2"], "保留可解出的有效事件")
    }
}
