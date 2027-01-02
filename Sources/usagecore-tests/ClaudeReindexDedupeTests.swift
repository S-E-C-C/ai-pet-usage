import Foundation
@testable import UsageCore

// 同一則 Claude 訊息在 log 裡可能佔好幾行(每個 content block 一行,id 與用量相同)。不論佔幾行都只算一筆,
// 內容取第一行;重複行本身不得擋下 Full Reindex。gate 的資格條件不變:歷史缺失、改變,或候選自帶重複 id,照樣保留原帳本。
// `testClaudeRepeatedLinesBecomeOneEvent` 與 `testClaudeReindexRebuildsThenKeepsHistoryWhenALogIsGone`
// 改寫自 firaen22 在 PR #167(fb1efb3)的測試。

final class ClaudeReindexDedupeTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 7200).rounded(.down))

    // MARK: - helpers

    /// 一行 assistant 紀錄。`message` 為 nil → 沒有 message id(以 uuid 辨識)。
    private func line(_ message: String?, uuid: String, second: Double, input: Int = 10, output: Int = 5,
                      request: String = "r") -> String {
        let id = message.map { #""id":"\#($0)","# } ?? ""
        let ts = ISO8601.format(start.addingTimeInterval(second))
        return #"{"type":"assistant","uuid":"\#(uuid)","requestId":"\#(request)","timestamp":"\#(ts)","cwd":"/w/p","message":{\#(id)"model":"claude-opus-4-6","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"# + "\n"
    }

    private func write(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url) }

    private func adapter(_ roots: [URL]) -> ClaudeCodeAdapter {
        ClaudeCodeAdapter(roots: roots, statuslineFiles: [], planConfigFiles: [])
    }

    private func refresh(_ dir: URL, _ adapter: ProviderAdapter, full: Bool) -> RefreshOutcome {
        var settings = CoreSettings()
        settings.enabledProviders = [adapter.providerId]
        // Full Reindex 機制本身(本版 production 停用)以 `.allowed` 驗證;一般刷新維持 production 政策。
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings, adapters: [adapter],
                                           historyDeletion: full ? .allowed : .production)
        let done = DispatchSemaphore(value: 0)
        var outcome: RefreshOutcome?
        Task { outcome = await coordinator.refresh(fullReindex: full); done.signal() }
        done.wait()
        return outcome!
    }

    private func reindex(_ dir: URL, _ roots: [URL]) -> ProviderDataAction? {
        refresh(dir, adapter(roots), full: true).providerOutcomes["claude-code"]
    }

    private func ledgerURL(_ dir: URL) -> URL { dir.appendingPathComponent("ledger.jsonl") }

    /// 帳本的原始行(排序後),用來確認「內容逐位元組相同」而不受列順序影響。
    private func rows(_ dir: URL) throws -> [String] {
        try String(contentsOf: ledgerURL(dir), encoding: .utf8).split(separator: "\n").map(String.init).sorted()
    }

    // MARK: - adapter:一則訊息一筆,第一行勝出

    func testClaudeRepeatedLinesBecomeOneEvent() throws {
        let root = makeTempDir(), a = root.appendingPathComponent("a.jsonl"), b = root.appendingPathComponent("b.jsonl")
        // 一則訊息寫成三行,接著兩則沒有 id 的訊息(以 uuid 區分)。
        try write(line("m1", uuid: "1", second: 0) + line("m1", uuid: "2", second: 1) + line("m1", uuid: "3", second: 2)
            + line(nil, uuid: "4", second: 3) + line(nil, uuid: "5", second: 4), a)
        try write(line("m2", uuid: "6", second: 5) + line("m2", uuid: "7", second: 6), b)
        let (result, state) = try adapter([root]).refreshUsage(state: ScanState())
        XCTAssertEqual(result.events.map(\.id).sorted(), ["cc:4:r", "cc:5:r", "cc:m1:r", "cc:m2:r"])
        XCTAssertEqual(result.events.first { $0.id == "cc:m1:r" }?.timestamp, start, "the first line wins, as it does in the ledger")
        // 之後的掃描只讀新增的內容。
        let handle = try FileHandle(forWritingTo: b)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line("m3", uuid: "8", second: 7) + line("m3", uuid: "9", second: 8)).utf8))
        try handle.close()
        XCTAssertEqual(try adapter([root]).refreshUsage(state: state).0.events.map(\.id), ["cc:m3:r"])
    }

    func testDistinctRequestsOfOneMessageStayDistinct() throws {
        let root = makeTempDir()
        try write(line("m1", uuid: "1", second: 0, request: "r1") + line("m1", uuid: "2", second: 1, request: "r2"),
                  root.appendingPathComponent("a.jsonl"))
        XCTAssertEqual(try adapter([root]).refreshUsage(state: ScanState()).0.events.map(\.id), ["cc:m1:r1", "cc:m1:r2"],
                       "the identity is message id + request id; only an exact repeat is dropped")
    }

    // MARK: - Full Reindex:重複行不再擋下重建

    func testClaudeReindexRebuildsThenKeepsHistoryWhenALogIsGone() throws {
        let root = makeTempDir(), dir = makeTempDir()
        let a = root.appendingPathComponent("a.jsonl"), b = root.appendingPathComponent("b.jsonl")
        try write(line("m1", uuid: "1", second: 0) + line("m1", uuid: "2", second: 1) + line("m2", uuid: "3", second: 2), a)
        try write(line("m3", uuid: "4", second: 3) + line("m3", uuid: "5", second: 4), b)
        XCTAssertEqual(refresh(dir, adapter([root]), full: false).insertedEvents, 3)
        let before = try rows(dir)

        XCTAssertEqual(reindex(dir, [root]), .replaced)
        XCTAssertEqual(try rows(dir), before, "the rebuilt rows are the rows that were already there")

        // 來源真的消失:歷史照樣保留,帳本一個位元組都不動。
        try FileManager.default.removeItem(at: b)
        let bytes = try Data(contentsOf: ledgerURL(dir))
        XCTAssertEqual(reindex(dir, [root]),
                       .preservedHistoryMismatch(retained: 3, missing: 1, changed: 0, duplicates: 0, canonicalizationErrors: 0))
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), bytes, "a refused reindex leaves the ledger untouched")
    }

    func testRepeatedLinesWithDifferentUsageKeepTheFirst() throws {
        let root = makeTempDir(), dir = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
        // 帳本先只看到第一行,之後才出現用量不同的重複行:基準來自帳本自己的「先到先留」,不依賴 adapter 的去重。
        let first = line("m1", uuid: "1", second: 0, output: 5)
        try write(first, log)
        _ = refresh(dir, adapter([root]), full: false)
        try write(first + line("m1", uuid: "2", second: 1, output: 900) + line("m2", uuid: "3", second: 2), log)
        _ = refresh(dir, adapter([root]), full: false)
        let before = try rows(dir)
        XCTAssertEqual(before.count, 2)
        XCTAssertEqual(reindex(dir, [root]), .replaced)
        XCTAssertEqual(try rows(dir), before)
        let kept = UsageLedger(fileURL: ledgerURL(dir)).events.first { $0.id == "cc:m1:r" }
        XCTAssertEqual(kept?.tokens.output, 5, "first record, not the later and larger one")
    }

    func testRootListedTwiceDoesNotBlockReindex() throws {
        let root = makeTempDir(), dir = makeTempDir()
        try write(line("m1", uuid: "1", second: 0) + line("m2", uuid: "2", second: 1), root.appendingPathComponent("a.jsonl"))
        _ = refresh(dir, adapter([root, root]), full: false)
        let before = try rows(dir)
        XCTAssertEqual(before.count, 2)
        XCTAssertEqual(reindex(dir, [root, root]), .replaced)
        XCTAssertEqual(try rows(dir), before)
    }

    /// 重複行橫跨保留期界線:第一行已過期,同一則訊息的後面一行還在期限內。去重先於保留期篩選,
    /// 所以過期的訊息不會借後面的重複行「復活」成一筆新的用量。
    func testRepeatedLineDoesNotReviveAnExpiredMessage() throws {
        let root = makeTempDir(), dir = makeTempDir()
        let cutoff = -92 * 86400.0 + 7200   // 相對於 `start`(= 現在 − 2 小時)的保留期界線
        try write(line("old", uuid: "1", second: cutoff - 3600) + line("old", uuid: "2", second: cutoff + 3600)
            + line("m1", uuid: "3", second: 0), root.appendingPathComponent("a.jsonl"))
        _ = refresh(dir, adapter([root]), full: false)
        XCTAssertEqual(reindex(dir, [root]), .replaced)
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).events.map(\.id), ["cc:m1:r"])
    }

    // MARK: - 資格條件不變

    func testCopiedMessageInAnotherFileKeepsTheRecordedSource() throws {
        // 同一則訊息被複製到另一個檔案:來源路徑是事件身分的一部分。複本先被列到 → `changed`,保留原帳本;
        // 原檔先被列到 → 候選與帳本相同,可以重建。兩種情況帳本內容都不變。
        var seen: Set<Bool> = []
        for n in 0..<200 where seen.count < 2 {
            let root = makeTempDir(), dir = makeTempDir()
            let original = root.appendingPathComponent("original.jsonl"), copy = root.appendingPathComponent("copy-\(n).jsonl")
            try write(line("m1", uuid: "1", second: 0) + line("m2", uuid: "2", second: 1), original)
            _ = refresh(dir, adapter([root]), full: false)
            let bytes = try Data(contentsOf: ledgerURL(dir)), before = try rows(dir)
            try write(line("m1", uuid: "1", second: 0), copy)
            let copyFirst = JSONLScanner.listFiles(root: root, pathExtension: "jsonl").files.first?.url.lastPathComponent == copy.lastPathComponent
            guard seen.insert(copyFirst).inserted else { continue }
            if copyFirst {
                XCTAssertEqual(reindex(dir, [root]),
                               .preservedHistoryMismatch(retained: 2, missing: 0, changed: 1, duplicates: 0, canonicalizationErrors: 0))
                XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), bytes)
            } else {
                XCTAssertEqual(reindex(dir, [root]), .replaced)
                XCTAssertEqual(try rows(dir), before)
            }
        }
        XCTAssertEqual(seen, [true, false], "both listing orders were exercised")
    }

    func testChangedHistoryIsStillKept() throws {
        let root = makeTempDir(), dir = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
        try write(line("m1", uuid: "1", second: 0) + line("m1", uuid: "2", second: 1) + line("m2", uuid: "3", second: 2), log)
        _ = refresh(dir, adapter([root]), full: false)
        let bytes = try Data(contentsOf: ledgerURL(dir))
        try write(line("m1", uuid: "1", second: 0, output: 6) + line("m1", uuid: "2", second: 1) + line("m2", uuid: "3", second: 2), log)
        XCTAssertEqual(reindex(dir, [root]),
                       .preservedHistoryMismatch(retained: 2, missing: 0, changed: 1, duplicates: 0, canonicalizationErrors: 0))
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), bytes)
    }

    func testGateStillRefusesACandidateWithDuplicateIDs() throws {
        // 去重只在 Claude adapter。候選自帶重複 id 時 gate 照樣拒絕,即使兩筆都與帳本完全相同。
        let dir = makeTempDir()
        let event = UsageEvent(id: "x1", providerId: "mock", timestamp: start, tokens: TokenBreakdown(input: 100),
                               sourceKind: "mock", sourcePath: "/mock/a.jsonl")
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).append([event]), 1)
        let bytes = try Data(contentsOf: ledgerURL(dir))
        let mock = MockAdapter("mock") { (AdapterRefreshResult(events: [event, event], completeness: .complete), $0) }
        guard case .preservedHistoryMismatch(_, _, _, let duplicates, _)? = refresh(dir, mock, full: true).providerOutcomes["mock"] else {
            XCTAssertTrue(false, "a duplicate id in the candidate must keep the recorded history"); return
        }
        XCTAssertGreaterThan(duplicates, 0)
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), bytes)
    }

    // MARK: - 增量刷新與壞輸入

    func testIncrementalLedgerContentIsUnaffected() throws {
        let root = makeTempDir(), dir = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
        let first = line("m1", uuid: "1", second: 0) + line("m2", uuid: "2", second: 1)
        try write(first, log)
        XCTAssertEqual(refresh(dir, adapter([root]), full: false).insertedEvents, 2)
        let before = try Data(contentsOf: ledgerURL(dir))
        // 已入帳訊息的重複行不改變帳本;新訊息的重複行只入帳一次,取第一行。
        try write(first + line("m2", uuid: "3", second: 2, output: 777), log)
        XCTAssertEqual(refresh(dir, adapter([root]), full: false).insertedEvents, 0)
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), before)
        try write(first + line("m2", uuid: "3", second: 2, output: 777)
            + line("m3", uuid: "4", second: 3, output: 7) + line("m3", uuid: "5", second: 4, output: 8), log)
        XCTAssertEqual(refresh(dir, adapter([root]), full: false).insertedEvents, 1)
        let after = try Data(contentsOf: ledgerURL(dir))
        XCTAssertEqual(after.prefix(before.count), before, "existing rows keep their bytes")
        XCTAssertEqual(UsageLedger(fileURL: ledgerURL(dir)).events.map(\.tokens.output), [5, 5, 7])
    }

    func testEmptyFilesAndBrokenLines() throws {
        let root = makeTempDir(), dir = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
        try write("", root.appendingPathComponent("empty.jsonl"))
        try write("\n\n" + line("m1", uuid: "1", second: 0) + line("m1", uuid: "2", second: 1), log)
        _ = refresh(dir, adapter([root]), full: false)
        XCTAssertEqual(reindex(dir, [root]), .replaced, "empty files and blank lines are not errors")
        let bytes = try Data(contentsOf: ledgerURL(dir))
        // 壞行:掃描不完整,Full Reindex 照樣不取代(去重不得把它掩蓋成完整)。
        try write(line("m1", uuid: "1", second: 0) + #"{"type":"assistant","input_tokens":"# + "\n" + line("m1", uuid: "2", second: 1), log)
        let (result, _) = try adapter([root]).refreshUsage(state: ScanState())
        XCTAssertEqual(result.events.map(\.id), ["cc:m1:r"])
        XCTAssertEqual(result.parseErrors, 1)
        XCTAssertEqual(reindex(dir, [root]), .preservedIncomplete)
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), bytes)
    }
}
