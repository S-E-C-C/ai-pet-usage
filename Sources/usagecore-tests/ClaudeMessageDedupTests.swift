import Foundation
@testable import UsageCore

final class ClaudeMessageDedupTests: XCTestCase {
    private let start = Date().addingTimeInterval(-7200)

    private func line(_ message: String?, uuid: String, second: Int, output: Int = 5) -> String {
        let id = message.map { #""id":"\#($0)","# } ?? ""
        let ts = ISO8601DateFormatter().string(from: start.addingTimeInterval(Double(second)))
        return #"{"type":"assistant","uuid":"\#(uuid)","requestId":"r","timestamp":"\#(ts)","cwd":"/w/p","message":{\#(id)"model":"claude-opus-4-6","usage":{"input_tokens":10,"output_tokens":\#(output)}}}"# + "\n"
    }

    private func makeLogs() throws -> (root: URL, a: URL, b: URL) {
        let root = makeTempDir()
        let a = root.appendingPathComponent("a.jsonl"), b = root.appendingPathComponent("b.jsonl")
        // One message logged as three content blocks, then two messages without an id (told apart by uuid).
        try Data((line("m1", uuid: "1", second: 0) + line("m1", uuid: "2", second: 1) + line("m1", uuid: "3", second: 2)
            + line(nil, uuid: "4", second: 3) + line(nil, uuid: "5", second: 4)).utf8).write(to: a)
        try Data((line("m2", uuid: "6", second: 5) + line("m2", uuid: "7", second: 6)).utf8).write(to: b)
        return (root, a, b)
    }

    private func adapter(_ root: URL) -> ClaudeCodeAdapter {
        ClaudeCodeAdapter(roots: [root], statuslineFiles: [], planConfigFiles: [])
    }

    func testClaudeRepeatedLinesBecomeOneEvent() throws {
        let logs = try makeLogs()
        let (result, state) = try adapter(logs.root).refreshUsage(state: ScanState())
        XCTAssertEqual(result.events.map(\.id).sorted(), ["cc:4:r", "cc:5:r", "cc:m1:r", "cc:m2:r"])
        let first = result.events.first { $0.id == "cc:m1:r" }
        XCTAssertEqual(first?.timestamp.timeIntervalSince1970.rounded(.down), start.timeIntervalSince1970.rounded(.down),
                       "the first line wins, as it does in the ledger")
        // A later scan reads only what was added.
        let handle = try FileHandle(forWritingTo: logs.b)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line("m3", uuid: "8", second: 7) + line("m3", uuid: "9", second: 8)).utf8))
        try handle.close()
        XCTAssertEqual(try adapter(logs.root).refreshUsage(state: state).0.events.map(\.id), ["cc:m3:r"])
    }

    private func refresh(_ dir: URL, _ root: URL) -> RefreshOutcome? {
        var settings = CoreSettings()
        settings.enabledProviders = ["claude-code"]
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings, adapters: [adapter(root)])
        let sem = DispatchSemaphore(value: 0)
        var outcome: RefreshOutcome?
        Task { outcome = await coordinator.refresh(); sem.signal() }
        sem.wait()
        return outcome
    }

    func testHistoryIsKeptWhenALogIsGone() throws {
        let logs = try makeLogs(), dir = makeTempDir()
        let ledger = dir.appendingPathComponent("usage.sqlite")
        func rows() -> [UsageEvent] { UsageLedger(fileURL: ledger).allEvents.sorted { $0.id < $1.id } }
        _ = refresh(dir, logs.root)
        let before = rows()
        XCTAssertEqual(before.count, 4)

        try FileManager.default.removeItem(at: logs.b)
        XCTAssertEqual(refresh(dir, logs.root)?.skipped, false)
        XCTAssertEqual(rows(), before, "usage read earlier stays when its log is deleted")
    }

    func testMessageSplitAcrossTwoRefreshesCountsOnce() throws {
        let root = makeTempDir(), dir = makeTempDir()
        let log = root.appendingPathComponent("a.jsonl"), ledger = dir.appendingPathComponent("usage.sqlite")
        try Data(line("m1", uuid: "1", second: 0).utf8).write(to: log)
        _ = refresh(dir, root)
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line("m1", uuid: "2", second: 1, output: 9).utf8))
        try handle.close()
        _ = refresh(dir, root)
        XCTAssertEqual(UsageLedger(fileURL: ledger).allEvents.map(\.tokens.total), [15], "the first line wins")
    }
}
