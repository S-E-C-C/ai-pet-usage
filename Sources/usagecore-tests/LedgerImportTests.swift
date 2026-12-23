import Darwin
import Foundation
@testable import UsageCore

/// The one-time import of `ledger.jsonl` into `usage.sqlite`.
final class LedgerImportTests: XCTestCase {
    private func ledgerFile(_ dir: URL) -> URL { dir.appendingPathComponent("ledger.jsonl") }
    private func marksFile(_ dir: URL) -> URL { dir.appendingPathComponent("scan-state.json") }

    private func event(_ id: String, _ seconds: Double = 0, provider: String = "codex", input: Int = 1,
                       project: String? = nil) -> UsageEvent {
        UsageEvent(id: id, providerId: provider, projectId: project,
                   timestamp: Date(timeIntervalSince1970: 1_790_000_000 + seconds),
                   tokens: TokenBreakdown(input: input), sourceKind: "test")
    }

    // (a)
    func testEveryFieldSurvives() throws {
        let dir = makeTempDir()
        let full = UsageEvent(id: "id-é-日本-😀-\"q\"'", providerId: "claude-code", accountId: "acc ñ", projectId: "/Users/x/プロジェクト 'a'",
                              projectName: "プロジェクト 'a'", modelId: "claude-opus-5-6", timestamp: date("2026-10-01T10:20:30Z"),
                              tokens: TokenBreakdown(input: 1, output: 2, cacheRead: 3, cacheWrite5m: 4, cacheWrite1h: 5, cacheWriteUnknown: 6),
                              sourceKind: "claude-jsonl", sourcePath: "/logs/ü/a.jsonl", providerCostUSD: 0.123456789012345, speed: "fast")
        let bare = UsageEvent(id: "bare", providerId: "codex", timestamp: date("2026-10-01T10:20:31Z"),
                              tokens: TokenBreakdown(input: 9_007_199_254_740_993), sourceKind: "k")
        let empty = UsageEvent(id: "empty", providerId: "codex", accountId: "", projectId: "", projectName: "", modelId: "",
                               timestamp: date("2026-10-01T10:20:32Z"), tokens: .zero, sourceKind: "", sourcePath: "",
                               providerCostUSD: 0, speed: "")
        var data = legacyLedger([full, bare, empty])
        data.append(Data(#"{"id":"frac","providerId":"codex","timestamp":"2026-10-01T10:20:33.125+08:00","tokens":{"input":7,"output":0,"cacheRead":0,"cacheWrite5m":0,"cacheWrite1h":0},"sourceKind":"k"}"#.utf8 + [0x0A]))
        try data.write(to: ledgerFile(dir))
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        var frac = UsageEvent(id: "frac", providerId: "codex", timestamp: date("2026-10-01T02:20:33Z").addingTimeInterval(0.125),
                              tokens: TokenBreakdown(input: 7), sourceKind: "k")
        let expected = [frac, full, bare, empty].map { e -> UsageEvent in var e = e; e.sourcePath = nil; return e }
        XCTAssertEqual(ledger.allEvents, expected)
        XCTAssertEqual(openLedger(dir).allEvents, expected)
        frac.sourcePath = nil
        XCTAssertEqual(try rawDatabase(dir).texts("SELECT n.text FROM events e LEFT JOIN names n ON n.id = e.path ORDER BY e.seq"),
                       ["/logs/ü/a.jsonl", nil, "", nil], "the source path is stored")
    }

    /// `id`s are one per line, so the expected result is simply the list.
    private func checkImport(_ data: Data, _ ids: [String], _ label: String) throws {
        let dir = makeTempDir()
        try data.write(to: ledgerFile(dir))
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError, label)
        let found = ledger.allEvents.map(\.id)
        XCTAssertTrue(found == ids, "\(label): \(found.count) of \(ids.count) events, or in another order")
    }

    // (b)
    func testOddLines() throws {
        let line = { (id: String, s: Double) in legacyLedger([self.event(id, s)]) }
        try checkImport(line("a", 0) + line("b", 1) + line("c", 2).dropLast(20), ["a", "b"], "torn last line")
        try checkImport(line("a", 0) + line("b", 1).dropLast(), ["a", "b"], "complete last line without newline")
        try checkImport(Data("\n\n".utf8) + line("a", 0) + Data("\n".utf8) + line("b", 1) + Data("\n\n".utf8), ["a", "b"], "blank lines")
        try checkImport(line("a", 0).dropLast() + Data("\r\n".utf8) + line("b", 1).dropLast() + Data("\r\n".utf8), ["a", "b"], "CRLF")
        try checkImport(line("a", 0) + Data([0xFF, 0xFE, 0x00, 0x0A]) + Data("{}\n[]\nnull\n".utf8) + line("b", 1), ["a", "b"], "garbage between")
        try checkImport(line("late", 9) + line("early", 0) + line("same1", 5) + line("same2", 5), ["early", "same1", "same2", "late"], "order")

        let dir = makeTempDir()
        try (legacyLedger([event("dup", 0, input: 5), event("x", 1, input: 1), event("dup", 2, provider: "claude-code", input: 700)]))
            .write(to: ledgerFile(dir))
        XCTAssertEqual(openLedger(dir).allEvents, [event("dup", 0, input: 5), event("x", 1, input: 1)], "the first copy wins")
    }

    // (b) The file is read in 1 MiB pieces.
    func testLinesAcrossTheReadChunk() throws {
        let chunk = 1 << 20
        func padded(_ id: String, _ s: Double, bytes: Int, fill: String = "x") -> Data {
            let base = legacyLedger([event(id, s, project: "")]).count
            let count = (bytes - base) / fill.utf8.count
            let pad = String(repeating: fill, count: count) + String(repeating: "y", count: bytes - base - count * fill.utf8.count)
            return legacyLedger([event(id, s, project: pad)])
        }
        XCTAssertEqual(padded("a", 0, bytes: 5000, fill: "é").count, 5000, "helper")
        let b = legacyLedger([event("b", 1)]), c = legacyLedger([event("c", 2)])
        for size in [chunk - 1, chunk, chunk + 1, chunk - b.count / 2, chunk - b.count] {
            try checkImport(padded("a", 0, bytes: size) + b + c, ["a", "b", "c"], "first line of \(size) bytes")
        }
        for size in [2 * chunk + 17, 3 * chunk] {
            try checkImport(b + padded("long", 1.5, bytes: size, fill: "é") + c, ["b", "long", "c"], "line of \(size) bytes")
        }
        // The long value itself arrives unchanged, with characters cut by the chunk edge.
        let dir = makeTempDir()
        let long = event("long", 0, project: String(repeating: "é日😀", count: 200_000))
        try legacyLedger([long]).write(to: ledgerFile(dir))
        XCTAssertTrue(openLedger(dir).allEvents == [long])
        // Many ordinary lines over several chunks.
        let many = (0..<12_000).map { event("e\($0)", Double($0), project: "/p/\($0 % 50)") }
        let data = legacyLedger(many)
        XCTAssertGreaterThan(data.count, 2 * chunk)
        try checkImport(data, many.map(\.id), "many lines")
    }

    // (b) Undecodable lines are skipped, but their provider is remembered.
    func testProviderOfUnreadableLinesIsRemembered() throws {
        let dir = makeTempDir()
        let bad = #"{"id":"x","providerId":"PROVIDER","timestamp":"yesterday","tokens":{"input":1},"sourceKind":"k"}"# + "\n"
        try (legacyLedger([event("a")]) + Data(bad.replacingOccurrences(of: "PROVIDER", with: "opencode").utf8)
            + Data(bad.replacingOccurrences(of: "PROVIDER", with: "agy").utf8)).write(to: ledgerFile(dir))
        for ledger in [openLedger(dir), openLedger(dir)] {
            XCTAssertTrue(ledger.hasUnreadableLines(providerId: "opencode"))
            XCTAssertTrue(ledger.hasUnreadableLines(providerId: "antigravity"))
            XCTAssertFalse(ledger.hasUnreadableLines(providerId: "codex"))
        }
    }

    // (c)
    func testGarbageFileIsRefusedAndImportedOnceRepaired() throws {
        let dir = makeTempDir()
        let garbage = Data("not json\nnor this\n".utf8)
        try garbage.write(to: ledgerFile(dir))
        for _ in 0..<2 {
            let ledger = openLedger(dir)
            XCTAssertNotNil(ledger.loadError)
            XCTAssertThrows { try ledger.append([self.event("new")]) }
            XCTAssertEqual(ledger.allEvents.count, 0)
            XCTAssertEqual(try Data(contentsOf: ledgerFile(dir)), garbage)
        }
        try legacyLedger([event("a"), event("b", 1)]).write(to: ledgerFile(dir))
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["a", "b"])
    }

    private func claudeLog(_ root: URL, _ ids: [String]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let recent = ISO8601.format(Date().addingTimeInterval(-3600))
        try Data(ids.map {
            #"{"type":"assistant","timestamp":"\#(recent)","requestId":"r","message":{"id":"\#($0)","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":5}}}"# + "\n"
        }.joined().utf8).write(to: root.appendingPathComponent("s.jsonl"))
    }
    private func claude(_ root: URL) -> ClaudeCodeAdapter { ClaudeCodeAdapter(roots: [root], statuslineFiles: [], planConfigFiles: []) }

    // (d) The ledger lacks an event although the old marks say its log was read to the end.
    func testOldMarksNeverHideMissingEvents() throws {
        for marks in ["{ not json", "", "[]", "complete"] {
            let dir = makeTempDir(), root = makeTempDir()
            try claudeLog(root, ["m1", "m2", "m3"])
            let (all, state) = try claude(root).refreshUsage(state: ScanState())
            XCTAssertEqual(state.files.count, 1)
            let damage = marks == "complete" ? try AtomicJSON.encoder().encode(["claude-code": state]) : Data(marks.utf8)
            try legacyLedger(all.events.dropLast()).write(to: ledgerFile(dir))
            try damage.write(to: marksFile(dir))
            let ledger = openLedger(dir)
            XCTAssertNil(ledger.loadError)
            XCTAssertEqual(ledger.allEvents.count, 2)
            XCTAssertEqual(try ledger.scanState(providerId: "claude-code"), ScanState())
            let coordinator = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["claude-code"]), adapters: [claude(root)])
            XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 1, "only the one that was missing")
            XCTAssertEqual(openLedger(dir).allEvents.map(\.tokens.input), [10, 10, 10])
            XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 0)
            XCTAssertEqual(try Data(contentsOf: marksFile(dir)), damage)
        }
    }

    // (e)
    func testSourceFilesStayAsTheyAreAndAreReadOnce() throws {
        let dir = makeTempDir()
        try legacyLedger([event("a"), event("b", 1)]).write(to: ledgerFile(dir))
        // As written by the last version with Full Reindex, with its extra keys.
        try Data(#"{"codex":{"ackGeneration":3,"files":{"/logs/a.jsonl":{"context":{"cwd":"/p ü","in":"5"},"offset":12,"size":34},"/logs/b.jsonl":{"offset":1,"size":1}},"pendingFullReconcile":true}}"#.utf8)
            .write(to: marksFile(dir))
        func identity(_ url: URL) throws -> [String] {
            var st = stat()
            XCTAssertEqual(lstat(url.path, &st), 0)
            return ["\(st.st_ino) \(st.st_mode) \(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)", try Data(contentsOf: url).base64EncodedString()]
        }
        let before = try [identity(ledgerFile(dir)), identity(marksFile(dir))]
        let ledger = openLedger(dir)
        XCTAssertEqual(try ledger.scanState(providerId: "codex"), ScanState())
        ledger.add([event("c", 2)])
        try ledger.saveScanState(ScanState(files: ["/logs/a.jsonl": FileScanMark(offset: 34, size: 34)]), replacing: ScanState(), providerId: "codex")
        XCTAssertEqual(try [identity(ledgerFile(dir)), identity(marksFile(dir))], before)
        // An older app version went on writing: not imported a second time.
        try legacyLedger([event("a"), event("b", 1), event("old-app", 3)]).write(to: ledgerFile(dir))
        let again = openLedger(dir)
        XCTAssertEqual(again.allEvents.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(try again.scanState(providerId: "codex").files.count, 1)
    }

    func testFreshInstallWithoutOldFiles() throws {
        let dir = makeTempDir()
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        XCTAssertEqual(ledger.allEvents.count, 0)
        XCTAssertNil(ledger.oldestTimestamp)
        // Marks without a ledger must not be believed: the events they stand for are gone.
        let orphan = makeTempDir()
        try AtomicJSON.write(["codex": ScanState(files: ["/l": FileScanMark(offset: 5, size: 5)])], to: marksFile(orphan))
        XCTAssertEqual(try openLedger(orphan).scanState(providerId: "codex"), ScanState())
    }

    // Limits read by a live check are in no log, so the ones an earlier version stored are taken over, once.
    func testLimitsOfEarlierVersionsAreImportedOnce() throws {
        let dir = makeTempDir(), file = dir.appendingPathComponent("limits-state.json")
        func window(_ percent: Int, _ minutes: Int, _ more: String = "") -> String {
            #"{"corrected":false,"expiryHandled":false,"history":[],"observedAt":"2026-01-15T10:00:00Z","percent":\#(percent),"resetsAt":"2099-01-20T00:00:00Z","windowMinutes":\#(minutes)\#(more)}"#
        }
        // Fields of several earlier versions, a provider without limits, and a weekly window stored as five-hour one.
        let old = Data("""
            {"antigravity":{"estimatedResetHandled":true,"primary":\(window(42, 300)),"reconcileGeneration":7,"secondary":\(window(10, 10080, #","sourceObservedAt":"2026-01-15T09:00:00Z""#))},
             "cursor-ide":{"reconcileGeneration":1},"grok-code":{"planType":"SuperGrok"},
             "codex":{"primary":\(window(46, 10080)),"secondary":\(window(17, 10080))}}
            """.utf8)
        try old.write(to: file)
        XCTAssertNil(openLedger(dir).loadError)
        let limits = storedLimits(dir)
        XCTAssertEqual(limits.keys.sorted(), ["antigravity", "codex", "grok-code"])
        XCTAssertEqual(limits["antigravity"]?.primary?.percent, 42)
        XCTAssertEqual(limits["antigravity"]?.secondary?.sourceObservedAt, date("2026-01-15T09:00:00Z"))
        XCTAssertNil(limits["codex"]?.primary)
        XCTAssertEqual(limits["codex"]?.codexFiveHourAbsentSince, date("2026-01-15T10:00:00Z"))
        let late = LimitEngine(dataDir: dir)
        _ = late.ingest(readings: [RateLimitReading(providerId: "codex", observedAt: date("2026-01-15T09:00:00Z"),
                                                    primary: RateLimitWindowReading(usedPercent: 80, windowMinutes: 300, resetsAt: date("2099-01-20T00:00:00Z")), secondary: nil)],
                        settings: CoreSettings(), now: date("2026-01-15T11:00:00Z"))
        XCTAssertNil(storedLimits(dir)["codex"]?.primary, "an older five-hour reading does not come back")
        XCTAssertEqual(limits["codex"]?.secondary?.percent, 17)
        XCTAssertEqual(limits["grok-code"]?.planType, "SuperGrok")
        XCTAssertEqual(try Data(contentsOf: file), old)

        try Data(#"{"claude-code":{"planType":"later"}}"#.utf8).write(to: file)
        XCTAssertEqual(storedLimits(dir), limits, "changes made by an older version later are not taken over")

        let damaged = makeTempDir()
        try Data("{ not json".utf8).write(to: damaged.appendingPathComponent("limits-state.json"))
        XCTAssertNil(openLedger(damaged).loadError, "the logs and the next check bring the limits back")
        XCTAssertEqual(storedLimits(damaged).count, 0)
    }

    /// The import commits only after this: usage stored without its OpenCode totals would stop the counting.
    func testCopiedOpenCodeTotalsAreOnDiskBeforeTheImportCommits() throws {
        let dir = makeTempDir()
        try Data("{}".utf8).write(to: dir.appendingPathComponent("cumulative-anchors.json"))
        var synced: [String] = []
        var ops = DurabilityOps.production
        ops.syncFile = { _ in synced.append("file"); return 0 }
        ops.syncDirectory = { synced.append($0); return 0 }
        try LegacyLedgerImport.copyAnchors(in: dir, ops: ops)
        XCTAssertEqual(synced, ["file", dir.path])
        ops.syncDirectory = { _ in errno = EIO; return -1 }
        XCTAssertThrows { try LegacyLedgerImport.copyAnchors(in: dir, ops: ops) }
    }

    /// The app imports on its main thread, whose outer autorelease pool is emptied only when it quits.
    func testImportDoesNotKeepTheOldFileInMemory() throws {
        let dir = makeTempDir()
        let pad = String(repeating: "x", count: 1 << 16)
        var data = Data()
        for i in 0..<320 { data.append(legacyLedger([event("e\(i)", Double(i))]).dropLast(2) + Data(",\"pad\":\"\(pad)\"}\n".utf8)) }
        try data.write(to: ledgerFile(dir))
        data = Data()
        try autoreleasepool {
            let before = mstats().bytes_used
            let ledger = openLedger(dir)
            let kept = (Int(mstats().bytes_used) - Int(before)) >> 20
            XCTAssertNil(ledger.loadError)
            XCTAssertEqual(ledger.allEvents.count, 320)
            XCTAssertTrue(kept < 8, "\(kept) MB of a 20 MB file are still held after the import")
        }
    }

    // Each new connection starts with an empty table of names: numbers of the previous one mean nothing there.
    func testProviderAndProjectSurviveChangesOfWriteAccess() throws {
        guard geteuid() != 0 else { return }
        let dir = makeTempDir()
        let events = [event("a", input: 10, project: "/p/a"), event("b", 1, provider: "claude-code", input: 20, project: "/p/b")]
        try legacyLedger(events).write(to: ledgerFile(dir))
        chmod(dir.path, 0o500)
        defer { chmod(dir.path, 0o700) }
        let ledger = openLedger(dir)
        XCTAssertEqual(ledger.allEvents, events)
        for _ in 0..<2 {
            ledger.recover()
            XCTAssertEqual(ledger.allEvents, events, "still without write access")
        }
        chmod(dir.path, 0o700)
        ledger.recover()
        XCTAssertNil(ledger.loadError)
        let new = event("c", 2, provider: "grok-code", input: 30, project: "/p/c")
        ledger.add([new])
        XCTAssertEqual(ledger.allEvents, events + [new])
        XCTAssertEqual(openLedger(dir).allEvents, events + [new])
    }

    func testMissingFolderWithoutWriteAccessIsJustEmpty() throws {
        guard geteuid() != 0 else { return }
        let parent = makeTempDir()
        chmod(parent.path, 0o500)
        defer { chmod(parent.path, 0o700) }
        let ledger = openLedger(parent.appendingPathComponent("data"))
        XCTAssertNil(ledger.loadError)
        XCTAssertEqual(ledger.allEvents.count, 0)
        XCTAssertThrows { try ledger.append([self.event("a")]) }
    }

    func testAgyBecomesAntigravity() throws {
        let dir = makeTempDir()
        try Data(String(decoding: legacyLedger([event("g", provider: "antigravity"), event("c", 1)]), as: UTF8.self)
            .replacingOccurrences(of: "\"antigravity\"", with: "\"agy\"").utf8).write(to: ledgerFile(dir))
        XCTAssertEqual(openLedger(dir).allEvents.map(\.providerId), ["antigravity", "codex"])
    }

    // (f) One of the two finds the file busy while the other switches it to WAL, where SQLite itself does not wait.
    func testTwoInstancesOpeningAFreshFolderAtOnce() throws {
        let events = (0..<3000).map { event("e\($0)", Double($0), project: "/p/\($0 % 40)") }
        for round in 0..<8 {
            let dir = makeTempDir()
            try legacyLedger(events).write(to: ledgerFile(dir))
            var ledgers = [UsageLedger?](repeating: nil, count: 2)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: 2) { i in
                let ledger = openLedger(dir)
                lock.lock(); ledgers[i] = ledger; lock.unlock()
            }
            for ledger in ledgers.compactMap({ $0 }) {
                XCTAssertNil(ledger.loadError, "round \(round)")
                XCTAssertEqual(ledger.allEvents.count, events.count, "round \(round)")
            }
            XCTAssertEqual(try rawDatabase(dir).value("SELECT count(*) FROM events"), events.count)
        }
    }

    // An older version in the middle of a refresh has not written everything yet.
    func testImportWaitsForARunningRefresh() throws {
        let dir = makeTempDir()
        try legacyLedger([event("a")]).write(to: ledgerFile(dir))
        let lock = FileLock(url: dir.appendingPathComponent("refresh.lock"))
        XCTAssertTrue(lock.acquire(timeout: 0))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
            try? legacyLedger([self.event("a"), self.event("b", 1)]).write(to: self.ledgerFile(dir))
            lock.release()
        }
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["a", "b"])
        XCTAssertTrue(lock.acquire(timeout: 0), "released afterwards")
        lock.release()
    }

    // (g) A file size limit stops the import when part of it is already in the journal, as a full disk would.
    func testFailureInTheMiddleOfTheImportLeavesNothing() throws {
        let dir = makeTempDir()
        let events = (0..<20_000).map { event("event-number-\($0)", Double($0), project: "/project/\($0 % 100)") }
        let source = legacyLedger(events)
        try source.write(to: ledgerFile(dir))

        let previousHandler = signal(SIGXFSZ, SIG_IGN)
        var limit = rlimit()
        XCTAssertEqual(getrlimit(RLIMIT_FSIZE, &limit), 0)
        var small = limit
        small.rlim_cur = 1_500_000
        XCTAssertEqual(setrlimit(RLIMIT_FSIZE, &small), 0)
        let failed = openLedger(dir)
        let failedEvents = failed.allEvents.count
        XCTAssertEqual(setrlimit(RLIMIT_FSIZE, &limit), 0)
        signal(SIGXFSZ, previousHandler)

        XCTAssertNotNil(failed.loadError, "the import must have failed, or this test shows nothing")
        XCTAssertEqual(failedEvents, 0)
        let database = try rawDatabase(dir)
        XCTAssertEqual(try database.value("PRAGMA user_version"), 0)
        XCTAssertEqual(try database.value("SELECT count(*) FROM sqlite_master"), 0, "no half-imported tables")
        XCTAssertEqual(try Data(contentsOf: ledgerFile(dir)), source)

        failed.recover()
        XCTAssertNil(failed.loadError)
        for ledger in [failed, openLedger(dir)] {
            XCTAssertNil(ledger.loadError)
            XCTAssertTrue(ledger.allEvents == events)
        }
    }
}
