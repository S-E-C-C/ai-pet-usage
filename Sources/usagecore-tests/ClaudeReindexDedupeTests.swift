import Foundation
@testable import UsageCore

// 同一則 Claude 訊息在 log 裡可能佔好幾行(每個 content block 一行,id 與用量相同)。不論佔幾行都只算一筆,內容取第一行。
// 改寫自 main 的 #172。這個分支沒有 Full Reindex,所以只留下 adapter 與增量刷新的測試;第一行勝出、log 消失後保留歷史、
// 跨兩次刷新的重複行,已由 `ClaudeMessageDedupTests` 涵蓋。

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

    private func refresh(_ dir: URL, _ roots: [URL]) -> RefreshOutcome {
        var settings = CoreSettings()
        settings.enabledProviders = ["claude-code"]
        return refreshAndWait(UsageCoordinator(dataDir: dir, settings: settings, adapters: [adapter(roots)]))
    }

    // MARK: - adapter

    func testDistinctRequestsOfOneMessageStayDistinct() throws {
        let root = makeTempDir()
        try write(line("m1", uuid: "1", second: 0, request: "r1") + line("m1", uuid: "2", second: 1, request: "r2"),
                  root.appendingPathComponent("a.jsonl"))
        XCTAssertEqual(try adapter([root]).refreshUsage(state: ScanState()).0.events.map(\.id), ["cc:m1:r1", "cc:m1:r2"],
                       "the identity is message id + request id; only an exact repeat is dropped")
    }

    func testRootListedTwiceCountsOnce() throws {
        let root = makeTempDir(), dir = makeTempDir()
        try write(line("m1", uuid: "1", second: 0) + line("m2", uuid: "2", second: 1), root.appendingPathComponent("a.jsonl"))
        XCTAssertEqual(try adapter([root, root]).refreshUsage(state: ScanState()).0.events.map(\.id).sorted(),
                       ["cc:m1:r", "cc:m2:r"])
        XCTAssertEqual(refresh(dir, [root, root]).insertedEvents, 2)
        XCTAssertEqual(openLedger(dir).allEvents.count, 2)
    }

    func testEmptyFilesAndBrokenLines() throws {
        let root = makeTempDir(), dir = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
        try write("", root.appendingPathComponent("empty.jsonl"))
        try write("\n\n" + line("m1", uuid: "1", second: 0) + line("m1", uuid: "2", second: 1), log)
        let (clean, _) = try adapter([root]).refreshUsage(state: ScanState())
        XCTAssertEqual(clean.events.map(\.id), ["cc:m1:r"])
        XCTAssertEqual(clean.parseErrors, 0, "empty files and blank lines are not errors")
        XCTAssertEqual(refresh(dir, [root]).insertedEvents, 1)
        // 壞行:記為一個解析錯誤,去重不得把它掩蓋掉。
        try write(line("m1", uuid: "1", second: 0) + #"{"type":"assistant","input_tokens":"# + "\n" + line("m1", uuid: "2", second: 1), log)
        let (broken, _) = try adapter([root]).refreshUsage(state: ScanState())
        XCTAssertEqual(broken.events.map(\.id), ["cc:m1:r"])
        XCTAssertEqual(broken.parseErrors, 1)
    }

    // MARK: - 增量刷新

    /// 重複行橫跨保留期界線:第一行已過期,同一則訊息的後面一行還在期限內。去重先於保留期篩選,
    /// 所以過期的訊息不會借後面的重複行「復活」成一筆新的用量。
    func testRepeatedLineDoesNotReviveAnExpiredMessage() throws {
        let root = makeTempDir(), dir = makeTempDir()
        let cutoff = -92 * 86400.0 + 7200   // 相對於 `start`(= 現在 − 2 小時)的保留期界線
        try write(line("old", uuid: "1", second: cutoff - 3600) + line("old", uuid: "2", second: cutoff + 3600)
            + line("m1", uuid: "3", second: 0), root.appendingPathComponent("a.jsonl"))
        _ = refresh(dir, [root])
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["cc:m1:r"])
    }

    func testIncrementalLedgerContentIsUnaffected() throws {
        let root = makeTempDir(), dir = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
        let first = line("m1", uuid: "1", second: 0) + line("m2", uuid: "2", second: 1)
        try write(first, log)
        XCTAssertEqual(refresh(dir, [root]).insertedEvents, 2)
        let before = try Data(contentsOf: ledgerFile(dir))
        // 已入帳訊息的重複行不改變帳本;新訊息的重複行只入帳一次,取第一行。
        try write(first + line("m2", uuid: "3", second: 2, output: 777), log)
        XCTAssertEqual(refresh(dir, [root]).insertedEvents, 0)
        XCTAssertEqual(try Data(contentsOf: ledgerFile(dir)), before)
        try write(first + line("m2", uuid: "3", second: 2, output: 777)
            + line("m3", uuid: "4", second: 3, output: 7) + line("m3", uuid: "5", second: 4, output: 8), log)
        XCTAssertEqual(refresh(dir, [root]).insertedEvents, 1)
        let after = try Data(contentsOf: ledgerFile(dir))
        XCTAssertEqual(after.prefix(before.count), before, "existing rows keep their bytes")
        XCTAssertEqual(openLedger(dir).allEvents.map(\.tokens.output), [5, 5, 7])
    }
}
