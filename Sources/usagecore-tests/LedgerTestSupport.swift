import Foundation
@testable import UsageCore

extension UsageLedger {
    /// Every stored event, oldest first (`sourcePath` is not loaded).
    var allEvents: [UsageEvent] {
        var found: [UsageEvent] = []
        forEachEvent(in: DateInterval(start: .distantPast, end: .distantFuture)) { found.append($0) }
        return found
    }

    /// `append` for test setup: an error is a test failure (returns -1).
    @discardableResult
    func add(_ events: [UsageEvent], file: StaticString = #file, line: UInt = #line) -> Int {
        do { return try append(events) } catch {
            TestRun.fail("append failed: \(error)", file: file, line: line)
            return -1
        }
    }
}

/// The ledger of a data folder, opened as another process would.
func openLedger(_ dataDir: URL) -> UsageLedger { UsageLedger(fileURL: ledgerFile(dataDir)) }
func ledgerFile(_ dataDir: URL) -> URL { dataDir.appendingPathComponent("ledger.jsonl") }
func limitsFile(_ dataDir: URL) -> URL { dataDir.appendingPathComponent("limits-state.json") }

/// A second raw connection to a data folder's index, for what `UsageLedger` does not show and to cause failures.
func rawDatabase(_ dataDir: URL) throws -> SQLiteDB {
    try SQLiteDB(path: dataDir.appendingPathComponent(UsageLedger.indexName).path)
}

extension SQLiteDB {
    func value(_ sql: String) throws -> Int {
        var result = 0
        try each(sql) { result = $0.int(0); return false }
        return result
    }
    func texts(_ sql: String) throws -> [String?] {
        var result: [String?] = []
        try each(sql) { result.append($0.string(0)); return true }
        return result
    }
    /// From now on every insert into `events` that matches `condition` fails, on every connection.
    func failEventInserts(when condition: String = "1") throws {
        try execute("CREATE TRIGGER failInsert BEFORE INSERT ON events WHEN \(condition) BEGIN SELECT RAISE(ABORT, 'injected'); END")
    }
    func allowEventInserts() throws { try execute("DROP TRIGGER failInsert") }
}

/// Storing limits fails until `allowLimitWrites`: the temporary file cannot be created.
func failLimitWrites(_ dataDir: URL) throws {
    try FileManager.default.createDirectory(at: limitsFile(dataDir).appendingPathExtension("tmp"), withIntermediateDirectories: true)
}
func allowLimitWrites(_ dataDir: URL) throws {
    try FileManager.default.removeItem(at: limitsFile(dataDir).appendingPathExtension("tmp"))
}

extension LimitEngine {
    /// In memory.
    convenience init() { self.init(fileURL: nil) }
    /// As after a restart.
    convenience init(dataDir: URL) { self.init(fileURL: limitsFile(dataDir)) }
}

func storedLimits(_ dataDir: URL) -> [String: LimitEngine.PersistedProvider] {
    try! AtomicJSON.readOrThrow([String: LimitEngine.PersistedProvider].self, from: limitsFile(dataDir)) ?? [:]
}

/// The contents of a `ledger.jsonl` with these events.
func ledgerLines(_ events: [UsageEvent]) -> Data {
    var data = Data()
    for event in events {
        data.append(try! AtomicJSON.encoder().encode(event))
        data.append(0x0A)
    }
    return data
}

func refreshAndWait(_ coordinator: UsageCoordinator) -> RefreshOutcome {
    let done = DispatchSemaphore(value: 0)
    var outcome: RefreshOutcome?
    Task { outcome = await coordinator.refresh(); done.signal() }
    done.wait()
    return outcome!
}

/// A runnable check that `body` throws.
func XCTAssertThrows(_ message: String = "expected an error", file: StaticString = #file, line: UInt = #line,
                     _ body: () throws -> Void) {
    do { try body(); XCTAssertTrue(false, message, file: file, line: line) }
    catch { XCTAssertTrue(true, file: file, line: line) }
}
