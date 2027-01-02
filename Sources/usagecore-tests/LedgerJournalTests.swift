import Darwin
import Foundation
@testable import UsageCore

/// Attacks on `ledger.jsonl` and its index: failed writes, crashes, damage, and other writers.
final class LedgerJournalTests: XCTestCase {
    private func makeEvent(
        _ id: String,
        at timestamp: TimeInterval = 1_700_000_000,
        provider: String = "claude",
        input: Int = 10,
        output: Int = 5
    ) -> UsageEvent {
        UsageEvent(
            id: id,
            providerId: provider,
            modelId: "m1",
            timestamp: Date(timeIntervalSince1970: timestamp),
            tokens: TokenBreakdown(
                input: input,
                output: output,
                cacheRead: 0,
                cacheWrite5m: 0,
                cacheWrite1h: 0,
                cacheWriteUnknown: 0
            ),
            sourceKind: "log"
        )
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return components.date ?? Date(timeIntervalSince1970: 0)
    }

    private func fileMtime(_ url: URL) throws -> (Int, Int) {
        var st = stat()
        guard stat(url.path, &st) == 0 else { throw LedgerJournal.lastError() }
        return (st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec)
    }

    private func assertEventsEqual(
        _ actual: [UsageEvent],
        _ expected: [UsageEvent],
        file: StaticString = #file,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.count, expected.count, "event count mismatch", file: file, line: line)
        for (a, e) in zip(actual, expected) {
            XCTAssertEqual(a.id, e.id, file: file, line: line)
            XCTAssertEqual(a.providerId, e.providerId, file: file, line: line)
            XCTAssertEqual(a.accountId, e.accountId, file: file, line: line)
            XCTAssertEqual(a.projectId, e.projectId, file: file, line: line)
            XCTAssertEqual(a.projectName, e.projectName, file: file, line: line)
            XCTAssertEqual(a.modelId, e.modelId, file: file, line: line)
            XCTAssertEqual(a.timestamp.timeIntervalSince1970, e.timestamp.timeIntervalSince1970, file: file, line: line)
            XCTAssertEqual(a.tokens.input, e.tokens.input, file: file, line: line)
            XCTAssertEqual(a.tokens.output, e.tokens.output, file: file, line: line)
            XCTAssertEqual(a.tokens.cacheRead, e.tokens.cacheRead, file: file, line: line)
            XCTAssertEqual(a.tokens.cacheWrite5m, e.tokens.cacheWrite5m, file: file, line: line)
            XCTAssertEqual(a.tokens.cacheWrite1h, e.tokens.cacheWrite1h, file: file, line: line)
            XCTAssertEqual(a.tokens.cacheWriteUnknown, e.tokens.cacheWriteUnknown, file: file, line: line)
            XCTAssertEqual(a.sourceKind, e.sourceKind, file: file, line: line)
            XCTAssertEqual(a.providerCostUSD, e.providerCostUSD, file: file, line: line)
            XCTAssertEqual(a.speed, e.speed, file: file, line: line)
        }
    }

    // 1. append whose syncFile fails
    func testAppendSyncFileFailure() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        var failSync = false
        var ops = DurabilityOps.production
        ops.syncFile = { fd in
            if failSync {
                errno = EIO
                return -1
            }
            return DurabilityOps.production.syncFile(fd)
        }

        let ledger = UsageLedger(fileURL: file, durabilityOps: ops)
        let e1 = makeEvent("e1", at: 1_700_000_000)
        let e2 = makeEvent("e2", at: 1_700_000_010)
        XCTAssertEqual(try ledger.append([e1]), 1)

        let mark = ScanState(files: ["/tmp/a.log": FileScanMark(offset: 42, size: 100)])
        try ledger.saveScanState(mark, replacing: ScanState(), providerId: "claude")

        let bytesBefore = try Data(contentsOf: file)
        XCTAssertEqual(bytesBefore, ledgerLines([e1]))
        let mtimeBefore = try fileMtime(file)

        failSync = true
        XCTAssertThrows { _ = try ledger.append([e2]) }

        XCTAssertEqual(try Data(contentsOf: file), bytesBefore)
        let mtimeAfter = try fileMtime(file)
        XCTAssertEqual(mtimeAfter.0, mtimeBefore.0)
        XCTAssertEqual(mtimeAfter.1, mtimeBefore.1)
        assertEventsEqual(ledger.allEvents, [e1])
        assertEventsEqual(openLedger(dir).allEvents, [e1])

        ledger.recover()
        XCTAssertEqual(try ledger.scanState(providerId: "claude"), mark)

        failSync = false
        XCTAssertEqual(try ledger.append([e2]), 1)
        XCTAssertEqual(try Data(contentsOf: file), ledgerLines([e1, e2]))
        assertEventsEqual(openLedger(dir).allEvents, [e1, e2])
    }

    // 2. append whose syncDirectory fails when the ledger is first created
    func testAppendSyncDirectoryFailureOnCreate() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        var failDirSync = true
        var ops = DurabilityOps.production
        ops.syncDirectory = { path in
            if failDirSync {
                errno = EIO
                return -1
            }
            return DurabilityOps.production.syncDirectory(path)
        }

        let ledger = UsageLedger(fileURL: file, durabilityOps: ops)
        let e1 = makeEvent("e1", at: 1_700_000_000)
        let e2 = makeEvent("e2", at: 1_700_000_010)
        XCTAssertThrows { _ = try ledger.append([e1]) }

        XCTAssertTrue(try Data(contentsOf: file).isEmpty)
        assertEventsEqual(openLedger(dir).allEvents, [])

        failDirSync = false
        XCTAssertEqual(try ledger.append([e1, e2]), 2)
        XCTAssertEqual(try Data(contentsOf: file), ledgerLines([e1, e2]))
        assertEventsEqual(openLedger(dir).allEvents, [e1, e2])
    }

    // 3. crash between ledger write and index commit
    func testCrashBetweenLedgerWriteAndIndexCommit() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        let ledger = openLedger(dir)
        let e1 = makeEvent("e1", at: 1_700_000_000)
        let e2 = makeEvent("e2", at: 1_700_000_010)
        XCTAssertEqual(try ledger.append([e1]), 1)

        let mark = ScanState(files: ["/tmp/x.log": FileScanMark(offset: 10, size: 20)])
        try ledger.saveScanState(mark, replacing: ScanState(), providerId: "claude")
        XCTAssertEqual(try ledger.scanState(providerId: "claude"), mark)

        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: ledgerLines([e2]))
        try handle.close()

        ledger.recover()
        assertEventsEqual(ledger.allEvents, [e1, e2])
        XCTAssertEqual(try ledger.scanState(providerId: "claude"), ScanState())

        let expectedBytes = ledgerLines([e1, e2])
        XCTAssertEqual(try Data(contentsOf: file), expectedBytes)
        XCTAssertEqual(try ledger.append([e2]), 0)
        XCTAssertEqual(try Data(contentsOf: file), expectedBytes)
        assertEventsEqual(openLedger(dir).allEvents, [e1, e2])
    }

    // 4. last line cut off without newline, then append
    func testAppendAfterCutOffLastLine() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        let e1 = makeEvent("e1", at: 1_700_000_000)
        let e2 = makeEvent("e2", at: 1_700_000_010)
        let fragment = Data("{\"id\":\"cut\",\"providerId\":\"claude\"".utf8)

        try (ledgerLines([e1]) + fragment).write(to: file)

        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        assertEventsEqual(ledger.allEvents, [e1])

        XCTAssertEqual(try ledger.append([e2]), 1)

        let expectedBytes = ledgerLines([e1]) + fragment + Data([0x0A]) + ledgerLines([e2])
        XCTAssertEqual(try Data(contentsOf: file), expectedBytes)
        let lines = expectedBytes.split(separator: 0x0A, omittingEmptySubsequences: false)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(Data(lines[1]), fragment)
        XCTAssertEqual(Data(lines[2]) + Data([0x0A]), ledgerLines([e2]))
        assertEventsEqual(openLedger(dir).allEvents, [e1, e2])
    }

    // 5. index deleted, overwritten with garbage, truncated to half, user_version = 99
    func testCorruptOrMissingIndexRebuildsFromLedger() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        let indexURL = dir.appendingPathComponent(UsageLedger.indexName)
        let e1 = makeEvent("e1", at: 1_700_000_000)
        let e2 = makeEvent("e2", at: 1_700_000_010)
        let expectedBytes = ledgerLines([e1, e2])

        do {
            let initial = openLedger(dir)
            XCTAssertEqual(try initial.append([e1, e2]), 2)
        }
        XCTAssertEqual(try Data(contentsOf: file), expectedBytes)

        try FileManager.default.removeItem(at: indexURL)
        do {
            let reopened = openLedger(dir)
            XCTAssertNil(reopened.loadError)
            assertEventsEqual(reopened.allEvents, [e1, e2])
            XCTAssertEqual(try Data(contentsOf: file), expectedBytes)
        }

        try Data("not a valid sqlite database".utf8).write(to: indexURL)
        do {
            let reopened = openLedger(dir)
            XCTAssertNil(reopened.loadError)
            assertEventsEqual(reopened.allEvents, [e1, e2])
            XCTAssertEqual(try Data(contentsOf: file), expectedBytes)
        }

        let indexBytes = try Data(contentsOf: indexURL)
        XCTAssertGreaterThan(indexBytes.count, 100)
        try Data(indexBytes.prefix(indexBytes.count / 2)).write(to: indexURL)
        do {
            let reopened = openLedger(dir)
            XCTAssertNil(reopened.loadError)
            assertEventsEqual(reopened.allEvents, [e1, e2])
            XCTAssertEqual(try Data(contentsOf: file), expectedBytes)
        }

        do {
            let raw = try rawDatabase(dir)
            try raw.execute("PRAGMA user_version = 99")
        }
        do {
            let reopened = openLedger(dir)
            XCTAssertNil(reopened.loadError)
            assertEventsEqual(reopened.allEvents, [e1, e2])
            XCTAssertEqual(try Data(contentsOf: file), expectedBytes)
        }
    }

    // 6. ledger replaced by other contents of the same size
    func testLedgerReplacedWithSameSizeContents() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        let e1 = makeEvent("id-aaa", at: 1_700_000_000, input: 10, output: 5)
        let e2 = makeEvent("id-bbb", at: 1_700_000_000, input: 20, output: 8)
        let data1 = ledgerLines([e1])
        let data2 = ledgerLines([e2])
        XCTAssertEqual(data1.count, data2.count)

        do {
            let ledger = openLedger(dir)
            XCTAssertEqual(try ledger.append([e1]), 1)
        }
        XCTAssertEqual(try Data(contentsOf: file), data1)

        try DurabilityOps.production.replace(file, with: data2)
        XCTAssertEqual(try Data(contentsOf: file), data2)

        let fresh = openLedger(dir)
        XCTAssertNil(fresh.loadError)
        assertEventsEqual(fresh.allEvents, [e2])
    }

    // 7. ledger deleted while the index has events
    func testLedgerDeletedWhileIndexHasEvents() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        do {
            let ledger = openLedger(dir)
            XCTAssertEqual(try ledger.append([makeEvent("e1", at: 1_700_000_000)]), 1)
            let mark = ScanState(files: ["/tmp/a.log": FileScanMark(offset: 5, size: 5)])
            try ledger.saveScanState(mark, replacing: ScanState(), providerId: "claude")
        }

        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        let fresh = openLedger(dir)
        XCTAssertNil(fresh.loadError)
        assertEventsEqual(fresh.allEvents, [])
        XCTAssertEqual(try fresh.scanState(providerId: "claude"), ScanState())
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    // 8. deleteExpired: byte-preserving rewrite, marks kept, 24h throttle
    func testDeleteExpiredBytePreservingAndDailyThrottle() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)

        let line1 = #"{"id":"exp1","providerId":"claude","sourceKind":"log","timestamp":"2025-01-05T00:00:00Z","tokens":{"cacheRead":0,"cacheWrite1h":0,"cacheWrite5m":0,"cacheWriteUnknown":0,"input":10,"output":5}}"#
        let line2 = #"{"id":"exp2","providerId":"claude","sourceKind":"log","timestamp":"2025-01-10T06:00:00Z","tokens":{"cacheRead":0,"cacheWrite1h":0,"cacheWrite5m":0,"cacheWriteUnknown":0,"input":20,"output":6}}"#
        let line3 = #"{  "id" : "keep1", "extraKey" : "keep-me", "providerId" : "claude", "sourceKind" : "log", "timestamp" : "2025-01-15T12:00:00.500Z", "tokens" : {"input":30,"output":7,"cacheRead":0,"cacheWrite5m":0,"cacheWrite1h":0,"cacheWriteUnknown":0}  }"#
        let line4 = #"{ "id": "bad1", "providerId": "claude", "notAnEvent": 123 }"#

        try Data("\(line1)\n\(line2)\n\(line3)\n\(line4)\n".utf8).write(to: file)

        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        let mark = ScanState(files: ["/tmp/k.log": FileScanMark(offset: 77, size: 88)])
        try ledger.saveScanState(mark, replacing: ScanState(), providerId: "claude")

        let now1 = utcDate(2025, 1, 20, 0, 0, 0)
        try ledger.deleteExpired(retentionDays: 10, now: now1)

        let afterFirst = Data("\(line2)\n\(line3)\n\(line4)\n".utf8)
        XCTAssertEqual(try Data(contentsOf: file), afterFirst)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["exp2", "keep1"])
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["exp2", "keep1"])
        XCTAssertEqual(try ledger.scanState(providerId: "claude"), mark)

        let now2 = utcDate(2025, 1, 20, 12, 0, 0)
        try ledger.deleteExpired(retentionDays: 10, now: now2)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["keep1"])
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["keep1"])
        XCTAssertEqual(try Data(contentsOf: file), afterFirst)

        let now3 = utcDate(2025, 1, 21, 0, 0, 1)
        try ledger.deleteExpired(retentionDays: 10, now: now3)
        let afterSecond = Data("\(line3)\n\(line4)\n".utf8)
        XCTAssertEqual(try Data(contentsOf: file), afterSecond)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["keep1"])
        XCTAssertEqual(try ledger.scanState(providerId: "claude"), mark)
    }

    // 9. deleteExpired with renameFile failing
    func testDeleteExpiredRenameFailure() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        let tmp = file.appendingPathExtension("tmp")
        var failRename = true
        var ops = DurabilityOps.production
        ops.renameFile = { src, dst in
            if failRename {
                errno = EIO
                return -1
            }
            return DurabilityOps.production.renameFile(src, dst)
        }

        let ledger = UsageLedger(fileURL: file, durabilityOps: ops)
        let now1 = utcDate(2025, 1, 20, 0, 0, 0)
        let oldEvent = makeEvent("old", at: utcDate(2025, 1, 5).timeIntervalSince1970)
        let recentEvent = makeEvent("recent", at: utcDate(2025, 1, 19).timeIntervalSince1970)
        XCTAssertEqual(try ledger.append([oldEvent, recentEvent]), 2)

        let initialBytes = ledgerLines([oldEvent, recentEvent])
        XCTAssertEqual(try Data(contentsOf: file), initialBytes)

        XCTAssertThrows { try ledger.deleteExpired(retentionDays: 10, now: now1) }
        XCTAssertEqual(try Data(contentsOf: file), initialBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.path))

        failRename = false
        try ledger.deleteExpired(retentionDays: 10, now: now1.addingTimeInterval(86_401))
        XCTAssertEqual(try Data(contentsOf: file), ledgerLines([recentEvent]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.path))
        assertEventsEqual(openLedger(dir).allEvents, [recentEvent])
    }

    // 10. undecodable line with id "x" reserves id
    func testUndecodableLineReservesId() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        let e1 = makeEvent("e1", at: 1_700_000_000)
        let badLine = Data(#"{"id":"x","providerId":"claude","futureField":true}"#.utf8) + Data([0x0A])
        let initialBytes = ledgerLines([e1]) + badLine
        try initialBytes.write(to: file)

        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        XCTAssertTrue(ledger.containsEvent(id: "x"))
        XCTAssertTrue(ledger.hasUnreadableLines(providerId: "claude"))

        let collision = makeEvent("x", at: 1_700_000_010)
        XCTAssertEqual(try ledger.append([collision]), 0)
        XCTAssertEqual(try Data(contentsOf: file), initialBytes)
        XCTAssertTrue(ledger.containsEvent(id: "x"))

        let fresh = openLedger(dir)
        XCTAssertTrue(fresh.containsEvent(id: "x"))
        assertEventsEqual(fresh.allEvents, [e1])
    }

    // 11. two UsageLedger instances on one folder appending alternately
    func testTwoInstancesAlternatingAppends() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        let a = openLedger(dir)
        let b = openLedger(dir)

        let e1 = makeEvent("e1", at: 1_700_000_000)
        let e2 = makeEvent("e2", at: 1_700_000_010)
        let e3 = makeEvent("e3", at: 1_700_000_020)
        let e4 = makeEvent("e4", at: 1_700_000_030)

        XCTAssertEqual(try a.append([e1]), 1)
        XCTAssertEqual(try b.append([e2]), 1)
        XCTAssertEqual(try a.append([e3]), 1)
        XCTAssertEqual(try b.append([e4]), 1)
        XCTAssertEqual(try a.append([e2]), 0)

        let expected = [e1, e2, e3, e4]
        XCTAssertEqual(try Data(contentsOf: file), ledgerLines(expected))
        assertEventsEqual(a.allEvents, expected)
        assertEventsEqual(b.allEvents, expected)
        assertEventsEqual(openLedger(dir).allEvents, expected)
    }

    // 12. rebuilt index equals the incrementally built one
    func testRebuiltIndexEqualsIncrementalIndex() throws {
        let dir = makeTempDir()
        let file = ledgerFile(dir)
        let indexURL = dir.appendingPathComponent(UsageLedger.indexName)

        let input = [
            makeEvent("pre-frac", at: -100.5),
            makeEvent("pre-whole", at: -10.0),
            makeEvent("frac-0", at: 1_700_000_000.0),
            makeEvent("frac-5", at: 1_700_000_001.5),
            makeEvent("frac-9", at: 1_700_000_002.999999),
        ]
        let expected = [
            makeEvent("pre-frac", at: -101.0),
            makeEvent("pre-whole", at: -10.0),
            makeEvent("frac-0", at: 1_700_000_000.0),
            makeEvent("frac-5", at: 1_700_000_001.0),
            makeEvent("frac-9", at: 1_700_000_002.0),
        ]

        let incremental: [UsageEvent]
        do {
            let ledger = openLedger(dir)
            XCTAssertEqual(try ledger.append(input), input.count)
            incremental = ledger.allEvents
        }

        XCTAssertEqual(try Data(contentsOf: file), ledgerLines(expected))
        assertEventsEqual(incremental, expected)

        for suffix in ["", "-wal", "-shm"] { unlink(indexURL.path + suffix) }

        let fresh = openLedger(dir)
        XCTAssertNil(fresh.loadError)
        let rebuilt = fresh.allEvents
        assertEventsEqual(rebuilt, incremental)
        assertEventsEqual(rebuilt, expected)
        XCTAssertEqual(try Data(contentsOf: file), ledgerLines(expected))
    }

    // Nobody used anything for longer than the retention period, and one line is damaged. A file with only that line would
    // be refused as "not a ledger" from then on.
    func testCleaningUpNeverLeavesALedgerThatIsRefused() throws {
        let dir = makeTempDir(), now = utcDate(2025, 6, 1)
        let old = ledgerLines([makeEvent("old", at: utcDate(2025, 1, 5).timeIntervalSince1970)])
        try (old + Data("{\"id\":\"cut\n".utf8)).write(to: ledgerFile(dir))
        try openLedger(dir).deleteExpired(retentionDays: 10, now: now)
        for suffix in ["", "-wal", "-shm"] { unlink(dir.appendingPathComponent(UsageLedger.indexName + suffix).path) }
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        try ledger.deleteExpired(retentionDays: 10, now: now)
        XCTAssertEqual(ledger.allEvents.count, 0)
        let new = makeEvent("new", at: now.timeIntervalSince1970)
        XCTAssertEqual(try ledger.append([new]), 1)
        try openLedger(dir).deleteExpired(retentionDays: 10, now: now.addingTimeInterval(90_000))
        XCTAssertEqual(try Data(contentsOf: ledgerFile(dir)), Data("{\"id\":\"cut\n".utf8) + ledgerLines([new]), "cleaned up once that is safe")
    }

    // 13. Making the index must not hold it in memory, whatever its size. The long ids are stored twice, so it is about 60 MB.
    func testMemoryStaysLowWhileTheIndexIsMade() throws {
        let dir = makeTempDir()
        let count = 15_000
        FileManager.default.createFile(atPath: ledgerFile(dir).path, contents: nil)
        let handle = try FileHandle(forWritingTo: ledgerFile(dir))
        let pad = String(repeating: "x", count: 2_000)
        for part in 0..<15 {
            try autoreleasepool {
                try handle.write(contentsOf: ledgerLines((0..<count / 15).map { makeEvent("\(part)-\($0)-\(pad)", at: 1_700_000_000) }))
            }
        }
        try handle.close()

        func used() -> Int {   // what Activity Monitor shows
            var info = task_vm_info_data_t()
            var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let rc = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) }
            }
            return rc == KERN_SUCCESS ? Int(info.phys_footprint) : 0
        }
        let before = used(), lock = NSLock()
        var peak = 0, running = true
        let sampled = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            while true {
                let now = used()
                lock.lock(); peak = max(peak, now); let goOn = running; lock.unlock()
                guard goOn else { break }
                usleep(1_000)
            }
            sampled.signal()
        }
        let ledger = openLedger(dir)
        lock.lock(); running = false; lock.unlock()
        sampled.wait()
        XCTAssertGreaterThan(before, 0)
        XCTAssertNil(ledger.loadError)
        XCTAssertEqual(ledger.totals(in: DateInterval(start: .distantPast, end: .distantFuture)).input, 10 * count)
        let grown = (peak - before) >> 20
        XCTAssertTrue(grown < 30, "\(grown) MB more while the index was made")
    }

    // 14. The index is deleted and made again by another process while this one has the old file open.
    func testIndexReplacedByAnotherProcess() throws {
        let dir = makeTempDir()
        let mine = openLedger(dir)
        XCTAssertEqual(try mine.append([makeEvent("a")]), 1)
        for suffix in ["", "-wal", "-shm"] { unlink(dir.appendingPathComponent(UsageLedger.indexName + suffix).path) }
        let other = openLedger(dir)
        XCTAssertEqual(try other.append([makeEvent("b", at: 1_700_000_001)]), 1)
        XCTAssertThrows("the ledger is not as this index knows it") { _ = try mine.append([self.makeEvent("b", at: 1_700_000_001)]) }
        mine.recover()
        XCTAssertNil(mine.loadError)
        XCTAssertEqual(try mine.append([makeEvent("b", at: 1_700_000_001), makeEvent("c", at: 1_700_000_002)]), 1)
        for ledger in [mine, other, openLedger(dir)] { XCTAssertEqual(ledger.allEvents.map(\.id), ["a", "b", "c"]) }

        // Also if the ledger did not change: what is stored from now on must be in the file others read.
        for suffix in ["", "-wal", "-shm"] { unlink(dir.appendingPathComponent(UsageLedger.indexName + suffix).path) }
        XCTAssertEqual(openLedger(dir).allEvents.count, 3)
        mine.recover()
        let marks = ScanState(files: ["/l": FileScanMark(offset: 1, size: 1)])
        try mine.saveScanState(marks, replacing: ScanState(), providerId: "claude")
        XCTAssertEqual(try openLedger(dir).scanState(providerId: "claude"), marks)
        XCTAssertEqual(try Data(contentsOf: ledgerFile(dir)).split(separator: 0x0A).count, 3)
    }

    // 15. Saving the limits failed after the file was replaced. A process started later sees the new contents, but a
    // power cut could still bring the old ones back: it must have them on disk before the scan marks may move on.
    func testLimitsLeftUnconfirmedByAnotherProcessAreConfirmed() throws {
        let dir = makeTempDir()
        var directoryFails = true, synced = 0
        var ops = DurabilityOps.production
        ops.syncDirectory = { path in
            if directoryFails { errno = EIO; return -1 }
            return DurabilityOps.production.syncDirectory(path)
        }
        ops.syncFile = { fd in synced += 1; return DurabilityOps.production.syncFile(fd) }
        func engine() -> LimitEngine { LimitEngine(fileURL: limitsFile(dir), durabilityOps: ops) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reading = RateLimitReading(providerId: "claude-code", observedAt: now,
                                       primary: RateLimitWindowReading(usedPercent: 40, windowMinutes: 300,
                                                                       resetsAt: now.addingTimeInterval(3600)),
                                       secondary: nil, planType: nil)
        func ingest(_ engine: LimitEngine) -> String {
            switch engine.ingest(readings: [reading], settings: CoreSettings(), firstContact: true, now: now) {
            case .unchanged: return "unchanged"
            case .committed: return "committed"
            case .failed: return "failed"
            }
        }
        XCTAssertEqual(ingest(engine()), "failed")
        XCTAssertEqual(storedLimits(dir)["claude-code"]?.primary?.percent, 40)
        XCTAssertEqual(ingest(engine()), "failed")   // the marks stay where they are

        directoryFails = false
        synced = 0
        let later = engine()
        XCTAssertEqual(ingest(later), "unchanged")
        XCTAssertEqual(synced, 1)
        later.reload()
        XCTAssertEqual(ingest(later), "unchanged")
        XCTAssertEqual(synced, 1)   // once is enough
    }

    // 16. An unreadable line reserves its id against `append`, so usage does not depend on whether the index was made
    // again. A readable line with that id that is in the ledger anyway counts, as it did in earlier versions.
    func testReservedIdsGiveTheSameUsageAfterARebuild() throws {
        let dir = makeTempDir()
        let raw = Data(#"{"id":"x","providerId":"claude","future":1}"#.utf8) + Data([0x0A])
        try (ledgerLines([makeEvent("a")]) + raw).write(to: ledgerFile(dir))
        func removeIndex() { for suffix in ["", "-wal", "-shm"] { unlink(dir.appendingPathComponent(UsageLedger.indexName + suffix).path) } }

        XCTAssertEqual(try openLedger(dir).append([makeEvent("x"), makeEvent("b")]), 1)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["a", "b"])
        removeIndex()
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["a", "b"])

        try (ledgerLines([makeEvent("a")]) + raw + ledgerLines([makeEvent("x")])).write(to: ledgerFile(dir))
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["a", "x"])
        removeIndex()
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["a", "x"])
    }

    // 17. Cleaning up removes an expired unreadable line: its id and provider must go from the index with it, as they
    // would if the index was made again. Those of the lines that stay remain, also if one of them has the same id.
    func testReservedIdsGoWithTheirExpiredLines() throws {
        let dir = makeTempDir()
        let old = "2025-01-05T00:00:00Z", new = "2025-01-19T00:00:00Z"
        func raw(_ id: String, _ provider: String, _ time: String) -> Data {
            Data("{\"id\":\"\(id)\",\"providerId\":\"\(provider)\",\"timestamp\":\"\(time)\"}\n".utf8)
        }
        let recent = utcDate(2025, 1, 19).timeIntervalSince1970
        let kept = raw("stays", "p2", new) + raw("both", "p3", new) + ledgerLines([makeEvent("e", at: recent)])
        try (raw("gone", "p1", old) + raw("both", "p1", old) + ledgerLines([makeEvent("expired", at: 1_700_000_000)]) + kept)
            .write(to: ledgerFile(dir))
        func state(_ ledger: UsageLedger) -> [Bool] {
            ["gone", "stays", "both", "e"].map(ledger.containsEvent) + ["p1", "p2", "p3"].map(ledger.hasUnreadableLines)
        }
        let ledger = openLedger(dir)
        XCTAssertEqual(state(ledger), [true, true, true, true, true, true, false])
        try ledger.deleteExpired(retentionDays: 10, now: utcDate(2025, 1, 20))
        XCTAssertEqual(try Data(contentsOf: ledgerFile(dir)), kept)
        let cleaned = state(ledger)
        for suffix in ["", "-wal", "-shm"] { unlink(dir.appendingPathComponent(UsageLedger.indexName + suffix).path) }
        XCTAssertEqual(state(openLedger(dir)), [false, true, true, true, false, true, true])
        XCTAssertEqual(cleaned, [false, true, true, true, false, true, true])
    }

    // 18. If the clean-up leaves the ledger as it is (only unreadable lines would remain), the ids stay reserved.
    func testReservedIdsStayIfTheLedgerIsNotCleaned() throws {
        let dir = makeTempDir()
        let raw = Data((#"{"id":"r1","providerId":"p1","timestamp":"2025-01-05T00:00:00Z"}"# + "\n"
                        + #"{"id":"r2","providerId":"p2"}"# + "\n").utf8)
        let contents = raw + ledgerLines([makeEvent("expired", at: 1_700_000_000)])
        try contents.write(to: ledgerFile(dir))
        let ledger = openLedger(dir)
        try ledger.deleteExpired(retentionDays: 10, now: utcDate(2025, 1, 20))
        XCTAssertEqual(try Data(contentsOf: ledgerFile(dir)), contents)
        XCTAssertEqual(["r1", "r2"].map(ledger.containsEvent), [true, true])
        XCTAssertEqual(["p1", "p2"].map(ledger.hasUnreadableLines), [true, true])
    }

    // 19. Whatever the ledger holds (ids there twice, unreadable and cut-off lines, expired or not): after the clean-up
    // the index says the same as one made anew from the ledger, and the scan marks are still there.
    func testCleanedIndexEqualsOneMadeAnew() throws {
        var seed: UInt64 = 42
        func random(_ n: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(n))
        }
        let now = utcDate(2025, 1, 20), marks = ScanState(files: ["/l": FileScanMark(offset: 1, size: 1)])
        var cleaned = 0
        for round in 0..<60 {
            let dir = makeTempDir()
            var contents = Data()
            for _ in 0..<(1 + random(12)) {
                let id = "id\(random(5))", provider = "p\(random(3))"
                let time = now.timeIntervalSince1970 - Double(random(20)) * 86400
                switch random(6) {
                case 0: contents += Data("{\"id\":\"\(id)\",\"providerId\":\"\(provider)\",\"timestamp\":\"\(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: time)))\"}\n".utf8)
                case 1: contents += Data("{\"id\":\"\(id)\",\"provi\n".utf8)
                default: contents += ledgerLines([makeEvent(id, at: time, provider: provider, input: 1 + random(1000))])
                }
            }
            try contents.write(to: ledgerFile(dir))
            func state(_ ledger: UsageLedger) -> [String] {
                ledger.allEvents.map { "\($0.id) \($0.providerId) \($0.timestamp.timeIntervalSince1970) \($0.tokens.input)" }.sorted()
                    + (0..<5).map { "\(ledger.containsEvent(id: "id\($0)"))" }
                    + (0..<3).map { "\(ledger.hasUnreadableLines(providerId: "p\($0)"))" }
            }
            let ledger = openLedger(dir)
            guard ledger.loadError == nil else { continue }   // only unreadable lines
            try ledger.saveScanState(marks, replacing: ScanState(), providerId: "claude")
            try ledger.deleteExpired(retentionDays: 10, now: now)
            guard try Data(contentsOf: ledgerFile(dir)) != contents else { continue }
            cleaned += 1
            let before = state(ledger)
            XCTAssertEqual(try ledger.scanState(providerId: "claude"), marks)
            for suffix in ["", "-wal", "-shm"] { unlink(dir.appendingPathComponent(UsageLedger.indexName + suffix).path) }
            XCTAssertEqual(before, state(openLedger(dir)), "round \(round)")
        }
        XCTAssertGreaterThan(cleaned, 20)
    }

    // 20. A provider's limits could not be stored for certain, and another provider's save then replaces the file by
    // one without them. Nothing is lost: `.failed` leaves the first one's scan marks, so its readings come again.
    func testLimitsAfterAFailedSaveComeBackWithTheNextReading() throws {
        let dir = makeTempDir()
        var directoryFails = true
        var ops = DurabilityOps.production
        ops.syncDirectory = { path in
            if directoryFails { errno = EIO; return -1 }
            return DurabilityOps.production.syncDirectory(path)
        }
        let engine = LimitEngine(fileURL: limitsFile(dir), durabilityOps: ops)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func ingest(_ provider: String, _ percent: Double) -> String {
            let reading = RateLimitReading(providerId: provider, observedAt: now,
                                           primary: RateLimitWindowReading(usedPercent: percent, windowMinutes: 300,
                                                                           resetsAt: now.addingTimeInterval(3600)),
                                           secondary: nil)
            switch engine.ingest(readings: [reading], settings: CoreSettings(), firstContact: true, now: now) {
            case .unchanged: return "unchanged"
            case .committed: return "committed"
            case .failed: return "failed"
            }
        }
        XCTAssertEqual(ingest("claude-code", 40), "failed")
        directoryFails = false
        XCTAssertEqual(ingest("grok-code", 20), "committed")
        XCTAssertNil(storedLimits(dir)["claude-code"])
        engine.reload()   // the next refresh
        XCTAssertEqual(ingest("claude-code", 40), "committed")
        XCTAssertEqual(storedLimits(dir)["claude-code"]?.primary?.percent, 40)
        XCTAssertEqual(storedLimits(dir)["grok-code"]?.primary?.percent, 20)
    }

    // 21. The ledger can hold expired lines for up to a day. If the index is made again meanwhile, they are in it until
    // the next refresh, but no page shows them.
    func testExpiredUsageIsNotShownAfterARebuild() throws {
        let dir = makeTempDir(), now = Date()
        func event(_ id: String, daysAgo: Double, input: Int) -> UsageEvent {
            makeEvent(id, at: now.timeIntervalSince1970 - daysAgo * 86400, provider: "mock", input: input, output: 0)
        }
        openLedger(dir).add([event("old1", daysAgo: 120, input: 1000), event("recent", daysAgo: 2, input: 7)])
        var settings = CoreSettings()
        settings.enabledProviders = ["mock"]
        func coordinator() -> UsageCoordinator {
            UsageCoordinator(dataDir: dir, settings: settings, adapters: [MockAdapter("mock") { (AdapterRefreshResult(), $0) }])
        }
        XCTAssertFalse(refreshAndWait(coordinator()).skipped)   // rewrites the ledger, the next time is a day later
        openLedger(dir).add([event("old2", daysAgo: 100, input: 1000)])
        XCTAssertFalse(refreshAndWait(coordinator()).skipped)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["recent"])
        XCTAssertEqual(try Data(contentsOf: ledgerFile(dir)).split(separator: 0x0A).count, 2)

        for suffix in ["", "-wal", "-shm"] { unlink(dir.appendingPathComponent(UsageLedger.indexName + suffix).path) }
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["old2", "recent"])
        let all = DateInterval(start: .distantPast, end: now.addingTimeInterval(60))
        let fresh = coordinator()
        let done = DispatchSemaphore(value: 0)
        var shown: [Int] = []
        Task {
            shown = [await fresh.projectPage(range: all).totals.input,
                     await fresh.modelPage(range: all).models.reduce(0) { $0 + $1.tokens.input }]
            done.signal()
        }
        done.wait()
        XCTAssertEqual(shown, [7, 7])
        XCTAssertFalse(refreshAndWait(fresh).skipped)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["recent"])
    }

    // 22. Only the index is not ours to write (restored read-only, or made by another user): it is replaced.
    func testIndexWithoutWritePermissionIsMadeAgain() throws {
        for mode in [0o400, 0o000] as [mode_t] {
            let dir = makeTempDir()
            openLedger(dir).add([makeEvent("a")])
            let index = dir.appendingPathComponent(UsageLedger.indexName).path
            XCTAssertEqual(chmod(index, mode), 0)
            let ledger = openLedger(dir)
            XCTAssertNil(ledger.loadError)
            XCTAssertEqual(ledger.allEvents.map(\.id), ["a"])
            ledger.add([makeEvent("b", at: 1_700_000_001)])
            XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["a", "b"])
        }
    }
}
