import Foundation
@testable import UsageCore

// 計數值不合法的 Claude 行(負值、超界)與「同一則訊息只算一筆」的交互:只有成功解析的行會佔用訊息 id。
//   合法 → 合法:第一行勝出。          不合法 → 合法:收下合法那一行。
//   合法 → 不合法:已收下的那筆不變。   不合法 → 不合法:沒有事件。
// 每一行不合法的紀錄都計入 parseErrors,這次掃描因此不完整;之後的合法行不會讓它變回完整。
// 去重照舊在保留期篩選之前。預期值逐案手寫,不由受測程式碼推導。

final class ClaudeInvalidLineDedupeTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 7200).rounded(.down))
    /// 相對於 `start`(= 現在 − 2 小時)的 92 天保留期界線(預設保留期)。
    private let cutoff = -92 * 86400.0 + 7200

    // MARK: - helpers

    /// 一行 assistant 紀錄。`input` 以原始 JSON 文字寫入:負值就是不合法的計數。
    private func line(_ message: String, uuid: String, second: Double, input: String = "10", output: Int = 5) -> String {
        let ts = ISO8601.format(start.addingTimeInterval(second))
        return #"{"type":"assistant","uuid":"\#(uuid)","requestId":"r","timestamp":"\#(ts)","cwd":"/w/p","message":{"id":"\#(message)","model":"claude-opus-4-6","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"# + "\n"
    }

    /// 同一則訊息、計數值不合法(input_tokens = −5)的一行。
    private func invalid(_ message: String, uuid: String, second: Double) -> String {
        line(message, uuid: uuid, second: second, input: "-5")
    }

    private func write(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url) }

    private func append(_ text: String, _ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func adapter(_ roots: [URL]) -> ClaudeCodeAdapter {
        ClaudeCodeAdapter(roots: roots, statuslineFiles: [], planConfigFiles: [])
    }

    private func scan(_ roots: [URL]) throws -> AdapterRefreshResult {
        try adapter(roots).refreshUsage(state: ScanState()).0
    }

    private func refresh(_ dir: URL, _ roots: [URL], full: Bool) -> RefreshOutcome {
        var settings = CoreSettings()
        settings.enabledProviders = ["claude-code"]
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings, adapters: [adapter(roots)])
        let done = DispatchSemaphore(value: 0)
        var outcome: RefreshOutcome?
        Task { outcome = await coordinator.refresh(fullReindex: full); done.signal() }
        done.wait()
        return outcome!
    }

    private func ledgerURL(_ dir: URL) -> URL { dir.appendingPathComponent("ledger.jsonl") }

    /// 保留期內(產品看得到)的 Claude 事件,依時間排序:"id=output"。
    private func visible(_ dir: URL) -> [String] {
        UsageLedger(fileURL: ledgerURL(dir))
            .events(in: UsageLedger.retainedInterval(retentionDays: 92), providerId: "claude-code")
            .map { "\($0.id)=\($0.tokens.output.value.map(String.init) ?? "invalid")" }
    }

    // MARK: - 同一個檔案裡的四種順序

    func testInvalidLineDoesNotReserveTheMessageID() throws {
        let root = makeTempDir()
        try write(invalid("m1", uuid: "1", second: 0) + line("m1", uuid: "2", second: 1, output: 7),
                  root.appendingPathComponent("a.jsonl"))
        let result = try scan([root])
        XCTAssertEqual(result.events.map(\.id), ["cc:m1:r"], "the valid line is the first successfully parsed one")
        XCTAssertEqual(result.events.first?.tokens.output.value, 7)
        XCTAssertEqual(result.events.first?.timestamp, start.addingTimeInterval(1))
        XCTAssertEqual(result.parseErrors, 1, "the invalid line is still counted")
        XCTAssertTrue(result.completeness != .complete, "an invalid line leaves the scan incomplete")
    }

    func testAcceptedEventSurvivesALaterInvalidRepeat() throws {
        let root = makeTempDir()
        try write(line("m1", uuid: "1", second: 0, output: 5) + invalid("m1", uuid: "2", second: 1) + line("m2", uuid: "3", second: 2),
                  root.appendingPathComponent("a.jsonl"))
        let result = try scan([root])
        XCTAssertEqual(result.events.map(\.id), ["cc:m1:r", "cc:m2:r"])
        XCTAssertEqual(result.events.first?.tokens.output.value, 5, "the accepted event keeps its content")
        XCTAssertEqual(result.events.first?.timestamp, start)
        XCTAssertEqual(result.parseErrors, 1)
        XCTAssertTrue(result.completeness != .complete)
    }

    func testInvalidRepeatsProduceNoEvent() throws {
        let root = makeTempDir()
        try write(invalid("m1", uuid: "1", second: 0) + invalid("m1", uuid: "2", second: 1) + line("m2", uuid: "3", second: 2),
                  root.appendingPathComponent("a.jsonl"))
        let result = try scan([root])
        XCTAssertEqual(result.events.map(\.id), ["cc:m2:r"])
        XCTAssertEqual(result.parseErrors, 2, "each invalid line is counted")
        XCTAssertTrue(result.completeness != .complete)
    }

    func testValidRepeatsKeepTheFirstAroundAnInvalidLine() throws {
        let root = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
        try write(line("m1", uuid: "1", second: 0, output: 5) + invalid("m1", uuid: "2", second: 1)
                  + line("m1", uuid: "3", second: 2, output: 9), log)
        let result = try scan([root])
        XCTAssertEqual(result.events.map(\.id), ["cc:m1:r"])
        XCTAssertEqual(result.events.first?.tokens.output.value, 5, "the first valid line wins; the later valid repeat is dropped")
        XCTAssertEqual(result.parseErrors, 1)
        // 全部合法時掃描完整:不完整只來自那一行不合法的紀錄。
        try write(line("m1", uuid: "1", second: 0, output: 5) + line("m1", uuid: "3", second: 2, output: 9), log)
        let clean = try scan([root])
        XCTAssertEqual(clean.events.map { $0.tokens.output.value }, [5])
        XCTAssertEqual(clean.parseErrors, 0)
        XCTAssertEqual(clean.completeness, .complete)
    }

    // MARK: - 跨 root、跨次刷新

    func testInvalidLineInAnEarlierRootLeavesTheIDFree() throws {
        // root 依清單順序掃描,跨 root 的先後是確定的。
        let a = makeTempDir(), b = makeTempDir(), c = makeTempDir()
        try write(invalid("m1", uuid: "1", second: 0), a.appendingPathComponent("a.jsonl"))
        try write(line("m1", uuid: "2", second: 1, output: 7), b.appendingPathComponent("b.jsonl"))
        let result = try scan([a, b])
        XCTAssertEqual(result.events.map(\.id), ["cc:m1:r"])
        XCTAssertEqual(result.events.first?.tokens.output.value, 7, "the valid line in the later root is recorded")
        XCTAssertEqual(result.parseErrors, 1)
        // 更前面的 root 有同一則訊息的合法行:它先被看到,後面 root 的合法複本被略過。
        try write(line("m1", uuid: "3", second: 0, output: 5), c.appendingPathComponent("c.jsonl"))
        let first = try scan([c, a, b])
        XCTAssertEqual(first.events.map(\.id), ["cc:m1:r"])
        XCTAssertEqual(first.events.first?.tokens.output.value, 5)
        XCTAssertEqual(first.parseErrors, 1)
    }

    func testRepeatInALaterRefreshKeepsTheRecordedEvent() throws {
        // 跨次刷新(增量讀取)時由帳本先到先留。不合法的行在哪一次刷新出現,都不佔 id,也不改已記錄的那筆。
        let root = makeTempDir(), dir = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
        try write(invalid("m1", uuid: "1", second: 0), log)
        XCTAssertEqual(refresh(dir, [root], full: false).insertedEvents, 0)
        try append(line("m1", uuid: "2", second: 1, output: 7), log)
        XCTAssertEqual(refresh(dir, [root], full: false).insertedEvents, 1, "the invalid line in the earlier refresh left the id free")
        try append(line("m1", uuid: "3", second: 2, output: 9) + invalid("m1", uuid: "4", second: 3), log)
        XCTAssertEqual(refresh(dir, [root], full: false).insertedEvents, 0)
        XCTAssertEqual(visible(dir), ["cc:m1:r=7"], "neither a later valid nor a later invalid repeat changes it")
        let bytes = try Data(contentsOf: ledgerURL(dir))
        try append(invalid("m1", uuid: "5", second: 4), log)
        XCTAssertEqual(refresh(dir, [root], full: false).insertedEvents, 0)
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), bytes, "a later invalid repeat leaves every byte of the ledger as it was")
    }

    // MARK: - Full Reindex 與保留期

    func testALaterValidLineDoesNotCompleteTheScan() throws {
        let root = makeTempDir(), dir = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
        try write(line("m0", uuid: "0", second: 0), log)
        XCTAssertEqual(refresh(dir, [root], full: false).insertedEvents, 1)
        let bytes = try Data(contentsOf: ledgerURL(dir))
        // 不合法的行之後出現同一則訊息的合法行:掃描仍不完整,Full Reindex 保留原帳本,一個位元組都不動。
        try write(line("m0", uuid: "0", second: 0) + invalid("m1", uuid: "1", second: 1) + line("m1", uuid: "2", second: 2), log)
        XCTAssertEqual(refresh(dir, [root], full: true).providerOutcomes["claude-code"], .preservedIncomplete)
        XCTAssertEqual(try Data(contentsOf: ledgerURL(dir)), bytes)
        // 同樣的內容少了那一行不合法的紀錄 → 可以重建,新訊息也進帳本。
        try write(line("m0", uuid: "0", second: 0) + line("m1", uuid: "2", second: 2), log)
        XCTAssertEqual(refresh(dir, [root], full: true).providerOutcomes["claude-code"], .replaced)
        XCTAssertEqual(visible(dir), ["cc:m0:r=5", "cc:m1:r=5"])
    }

    func testExpiredFirstLineStillHoldsTheID() throws {
        // 去重在保留期篩選之前:已過期的第一行仍佔著 id。之後(期限內)的不合法行與合法行都不會讓這則訊息復活。
        let root = makeTempDir(), dir = makeTempDir()
        try write(line("old", uuid: "1", second: cutoff - 3600, output: 5) + invalid("old", uuid: "2", second: cutoff + 1800)
                  + line("old", uuid: "3", second: cutoff + 3600, output: 9) + line("m1", uuid: "4", second: 0),
                  root.appendingPathComponent("a.jsonl"))
        let result = try scan([root])
        XCTAssertEqual(result.events.map(\.id), ["cc:old:r", "cc:m1:r"])
        XCTAssertEqual(result.events.first?.timestamp, start.addingTimeInterval(cutoff - 3600), "the expired first line holds the id")
        XCTAssertEqual(result.parseErrors, 1)
        _ = refresh(dir, [root], full: false)
        XCTAssertEqual(visible(dir), ["cc:m1:r=5"], "the expired message does not come back")
    }

    func testExpiredInvalidLineLeavesTheIDFree() throws {
        // 不合法的第一行不是事件,不佔 id:期限內的合法行是這則訊息第一筆成功解析的紀錄,照樣收下。
        let root = makeTempDir(), dir = makeTempDir()
        try write(invalid("old", uuid: "1", second: cutoff - 3600) + line("old", uuid: "2", second: cutoff + 3600, output: 9)
                  + line("m1", uuid: "3", second: 0), root.appendingPathComponent("a.jsonl"))
        let result = try scan([root])
        XCTAssertEqual(result.events.map(\.id), ["cc:old:r", "cc:m1:r"])
        XCTAssertEqual(result.events.first?.tokens.output.value, 9)
        XCTAssertEqual(result.parseErrors, 1)
        _ = refresh(dir, [root], full: false)
        XCTAssertEqual(visible(dir), ["cc:old:r=9", "cc:m1:r=5"])
    }
}
