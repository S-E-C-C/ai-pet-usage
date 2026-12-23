import Foundation
@testable import UsageCore

/// A whole refresh with failures between its steps (events, then limits, then scan marks), and with logs that change.
final class RefreshIntegrityTests: XCTestCase {
    private func settings(_ providers: String...) -> CoreSettings { CoreSettings(enabledProviders: Set(providers)) }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func append(_ text: String, _ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private let recent = ISO8601.format(Date().addingTimeInterval(-3600))
    private func claudeLine(_ id: String, _ input: Int) -> String {
        #"{"type":"assistant","timestamp":"\#(recent)","requestId":"r","cwd":"/w/p","message":{"id":"\#(id)","model":"claude-opus-4-6","usage":{"input_tokens":\#(input),"output_tokens":5}}}"# + "\n"
    }
    private func claude(_ root: URL) -> ClaudeCodeAdapter { ClaudeCodeAdapter(roots: [root], statuslineFiles: [], planConfigFiles: []) }
    private func codexLines(_ totals: [Int]) -> String {
        #"{"timestamp":"\#(recent)","type":"session_meta","payload":{"id":"s","cwd":"/w/c"}}"# + "\n" + totals.map(codexTokens).joined()
    }
    private func codexTokens(_ total: Int) -> String {
        #"{"timestamp":"\#(recent)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(total),"cached_input_tokens":0,"output_tokens":0,"total_tokens":\#(total)}}}}"# + "\n"
    }
    private func inputs(_ dir: URL) -> [Int] { openLedger(dir).allEvents.map(\.tokens.input).sorted() }

    // (r)
    func testCrashBetweenEventsAndMarksCountsNothingTwice() throws {
        let dir = makeTempDir(), claudeRoot = makeTempDir(), codexRoot = makeTempDir()
        try write(claudeLine("m1", 10) + claudeLine("m2", 20), claudeRoot.appendingPathComponent("a.jsonl"))
        try write(codexLines([100, 250]), codexRoot.appendingPathComponent("rollout-a.jsonl"))
        func coordinator() -> UsageCoordinator {
            UsageCoordinator(dataDir: dir, settings: settings("claude-code", "codex"), adapters: [CodexAdapter(roots: [codexRoot]), claude(claudeRoot)])
        }
        _ = openLedger(dir)
        let database = try rawDatabase(dir)
        try database.execute("CREATE TRIGGER failMarks BEFORE INSERT ON marks BEGIN SELECT RAISE(ABORT, 'injected'); END")
        XCTAssertEqual(refreshAndWait(coordinator()).insertedEvents, 4)
        XCTAssertEqual(inputs(dir), [10, 20, 100, 150])
        XCTAssertEqual(try database.value("SELECT count(*) FROM marks"), 0, "the crash point: events stored, marks not")
        try append(claudeLine("m3", 30), claudeRoot.appendingPathComponent("a.jsonl"))
        try append(codexTokens(300), codexRoot.appendingPathComponent("rollout-a.jsonl"))
        XCTAssertEqual(refreshAndWait(coordinator()).insertedEvents, 2, "only what is new, marks fail again")
        try database.execute("DROP TRIGGER failMarks")
        XCTAssertEqual(refreshAndWait(coordinator()).insertedEvents, 0)
        XCTAssertEqual(inputs(dir), [10, 20, 30, 50, 100, 150])
        for (provider, file) in [("claude-code", claudeRoot.appendingPathComponent("a.jsonl")), ("codex", codexRoot.appendingPathComponent("rollout-a.jsonl"))] {
            let marks = try openLedger(dir).scanState(providerId: provider).files
            XCTAssertEqual(marks.count, 1, provider)
            XCTAssertEqual(marks.values.first?.offset, Int64(try Data(contentsOf: file).count), provider)
        }
    }

    /// Events that could not be stored must be read again: their marks stay.
    func testFailedEventWriteKeepsMarks() throws {
        let dir = makeTempDir(), root = makeTempDir()
        let log = root.appendingPathComponent("a.jsonl")
        try write(claudeLine("m1", 10), log)
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings("claude-code"), adapters: [claude(root)])
        XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 1)
        let marks = try openLedger(dir).scanState(providerId: "claude-code")
        try append(claudeLine("m2", 20) + claudeLine("m3", 30), log)
        let database = try rawDatabase(dir)
        try database.failEventInserts(when: "NEW.id LIKE '%m3%'")
        XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 0)
        XCTAssertEqual(inputs(dir), [10])
        XCTAssertEqual(try openLedger(dir).scanState(providerId: "claude-code"), marks)
        try database.allowEventInserts()
        XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 2)
        XCTAssertEqual(inputs(dir), [10, 20, 30])
    }

    // (s)
    func testLimitsSaveFailureKeepsThatProvidersMarks() throws {
        let dir = makeTempDir()
        func adapter(_ provider: String) -> MockAdapter {
            var round = 0
            return MockAdapter(provider) { _ in
                round += 1
                let at = Date().addingTimeInterval(Double(round) * 10 - 1000)
                let reading = RateLimitReading(providerId: provider, observedAt: at,
                                               primary: RateLimitWindowReading(usedPercent: Double(round) * 10, windowMinutes: 300, resetsAt: Date().addingTimeInterval(7200)),
                                               secondary: nil)
                return (AdapterRefreshResult(events: [UsageEvent(id: "\(provider)-\(round)", providerId: provider, timestamp: at, tokens: TokenBreakdown(input: 1), sourceKind: "m")],
                                             rateLimits: [reading]), ScanState(files: ["/\(provider)": FileScanMark(offset: Int64(round), size: 9)]))
            }
        }
        let first = adapter("pa"), second = adapter("pb")
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings("pa", "pb"), adapters: [first, second])
        func offset(_ provider: String) throws -> Int64? { try openLedger(dir).scanState(providerId: provider).files["/\(provider)"]?.offset }
        _ = refreshAndWait(coordinator)
        XCTAssertEqual([try offset("pa"), try offset("pb")], [1, 1])
        let database = try rawDatabase(dir)
        try database.failLimitWrites(when: "NEW.provider = 'pa'")
        let outcome = refreshAndWait(coordinator)
        XCTAssertEqual([try offset("pa"), try offset("pb")], [1, 2], "pa's limits were not saved")
        XCTAssertTrue(outcome.dashboard.dataQuality.contains { $0.hasPrefix("pa: limits could not be saved") })
        XCTAssertEqual(outcome.insertedEvents, 2, "its events are stored all the same")
        try database.allowLimitWrites()
        _ = refreshAndWait(coordinator)
        XCTAssertEqual(first.lastSeenState?.files["/pa"]?.offset, 1, "read again from the old mark")
        XCTAssertEqual([try offset("pa"), try offset("pb")], [3, 3])
        XCTAssertEqual(openLedger(dir).allEvents.count, 6)
    }

    // (t)
    func testChangedLogsGiveTheTotalsOfReadingThemFromScratch() throws {
        let dir = makeTempDir(), root = makeTempDir(), everything = makeTempDir()   // `everything`: each content that ever existed
        let log = root.appendingPathComponent("p/s.jsonl")
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings("claude-code"), adapters: [claude(root)])
        var step = 0
        func check(_ label: String) throws {
            step += 1
            try write(String(contentsOf: log, encoding: .utf8), everything.appendingPathComponent("\(step).jsonl"))
            _ = refreshAndWait(coordinator)
            let scratch = makeTempDir()
            _ = refreshAndWait(UsageCoordinator(dataDir: scratch, settings: settings("claude-code"), adapters: [claude(everything)]))
            let byId = { (events: [UsageEvent]) in events.sorted { $0.id < $1.id } }
            XCTAssertEqual(byId(openLedger(dir).allEvents), byId(openLedger(scratch).allEvents), label)
        }
        let lines = (0..<30).map { claudeLine("m\($0)", 100 + $0) }
        try write(lines[0..<10].joined(), log); try check("first")
        try append(lines[10..<12].joined(), log); try check("grown")
        try append(String(lines[12].prefix(40)), log); try check("half a line")
        try append(String(lines[12].dropFirst(40)) + lines[13], log); try check("the other half")
        try write(lines[0..<4].joined(), log); try check("truncated")
        try append(lines[14..<16].joined(), log); try check("grown after truncation")
        try FileManager.default.removeItem(at: log)
        try write(lines[20..<23].joined(), log); try check("replaced by a shorter file")
        try write("", log); try check("emptied")
        try append(lines[23], log); try check("grown from empty")
        XCTAssertEqual(openLedger(dir).allEvents.count, 14 + 2 + 3 + 1)
    }

    /// The same for the providers whose events are differences of running totals.
    func testGrownAndTruncatedRunningTotals() throws {
        let dir = makeTempDir(), root = makeTempDir()
        let log = root.appendingPathComponent("rollout-a.jsonl")
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings("codex"), adapters: [CodexAdapter(roots: [root])])
        try write(codexLines([100]), log); _ = refreshAndWait(coordinator)
        try append(codexTokens(160) + codexTokens(160), log); _ = refreshAndWait(coordinator)
        XCTAssertEqual(inputs(dir), [60, 100])
        try write(codexLines([100]), log); _ = refreshAndWait(coordinator)
        try append(codexTokens(160) + codexTokens(160) + codexTokens(400), log); _ = refreshAndWait(coordinator)
        XCTAssertEqual(inputs(dir), [60, 100, 240])
    }

    /// Before, marks held the resolved path of a log below a linked folder. The same log under its other name is read
    /// again and must add nothing.
    func testMarksUnderTheOldSpellingOfALinkedFolder() throws {
        let base = makeTempDir()
        try write(claudeLine("m1", 10), base.appendingPathComponent("real/projects/p/a.jsonl"))
        try write(codexLines([100, 250]), base.appendingPathComponent("real/sessions/rollout-a.jsonl"))
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base.appendingPathComponent("real"))
        func adapters(_ folder: URL) -> [any ProviderAdapter] {
            [claude(folder.appendingPathComponent("projects")), CodexAdapter(roots: [folder.appendingPathComponent("sessions")])]
        }
        // What the old version left behind.
        let dir = makeTempDir()
        var events: [UsageEvent] = [], marks: [String: ScanState] = [:]
        for adapter in adapters(base.appendingPathComponent("real").resolvingSymlinksInPath()) {
            let (result, state) = try adapter.refreshUsage(state: ScanState())
            events += result.events
            marks[adapter.providerId] = state
        }
        try legacyLedger(events).write(to: dir.appendingPathComponent("ledger.jsonl"))
        try AtomicJSON.write(marks, to: dir.appendingPathComponent("scan-state.json"))
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings("claude-code", "codex"), adapters: adapters(link))
        XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 0)
        XCTAssertEqual(inputs(dir), [10, 100, 150])
    }

    // (n)
    func testRefreshIsSkippedWhileTheDatabaseIsUnusableAndRecovers() throws {
        let fm = FileManager.default
        let causes: [(String, (URL) throws -> Void, (URL) throws -> Void)] = [
            ("not a database", { try Data(repeating: 0x41, count: 8192).write(to: $0) }, { try fm.removeItem(at: $0) }),
            ("a folder in its place", { try fm.createDirectory(at: $0, withIntermediateDirectories: false) }, { try fm.removeItem(at: $0) }),
            ("no permission", { try Data().write(to: $0); chmod($0.path, 0) }, { chmod($0.path, 0o600) }),
        ]
        for (label, damage, repair) in causes {
            let dir = makeTempDir(), root = makeTempDir()
            let file = dir.appendingPathComponent("usage.sqlite")
            try write(claudeLine("m1", 10), root.appendingPathComponent("a.jsonl"))
            try damage(file)
            if label == "no permission", fm.isReadableFile(atPath: file.path) { continue }   // running as root
            let before = try? Data(contentsOf: file)
            let adapter = MockAdapter("claude-code") { try! self.claude(root).refreshUsage(state: $0) }
            let coordinator = UsageCoordinator(dataDir: dir, settings: settings("claude-code"), adapters: [adapter])
            for _ in 0..<2 {
                let outcome = refreshAndWait(coordinator)
                XCTAssertTrue(outcome.skipped, label)
                XCTAssertEqual(outcome.insertedEvents, 0, label)
                XCTAssertTrue(outcome.dashboard.dataQuality.contains { $0.contains("state read failed") }, "\(label): \(outcome.dashboard.dataQuality)")
            }
            XCTAssertNil(adapter.lastSeenState, "\(label): no log is read")
            XCTAssertEqual(try? Data(contentsOf: file), before, "\(label): the file is left alone")
            XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("limits-state.json").path), label)
            try repair(file)
            XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 1, "\(label): works again without a new coordinator")
            XCTAssertEqual(inputs(dir), [10], label)
        }
    }

    // Without write access (`aipet status` in a sandbox) the stored usage is shown, converted or not, and nothing is stored.
    func testStoredUsageIsShownWithoutWriteAccess() throws {
        guard geteuid() != 0 else { return }
        for state in ["converted", "converted, side files gone", "side files gone, only the folder is closed", "journal not empty", "old ledger only"] {
            let dir = makeTempDir(), root = makeTempDir(), log = root.appendingPathComponent("a.jsonl")
            try write(claudeLine("m1", 10), log)
            var writer: UsageLedger?
            if state == "old ledger only" {
                try legacyLedger(claude(root).refreshUsage(state: ScanState()).0.events).write(to: dir.appendingPathComponent("ledger.jsonl"))
            } else {
                _ = refreshAndWait(UsageCoordinator(dataDir: dir, settings: settings("claude-code"), adapters: [claude(root)]))
                if state == "journal not empty" {   // held open, so its last write stays in the journal
                    writer = openLedger(dir)
                    try writer?.saveScanState(ScanState(files: ["/x": FileScanMark(offset: 1, size: 1)]), replacing: ScanState(), providerId: "x")
                }
                if state.contains("gone") {
                    try rawDatabase(dir).execute("PRAGMA wal_checkpoint(TRUNCATE)")
                    for side in ["-wal", "-shm"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent("usage.sqlite" + side)) }
                }
            }
            func contents() throws -> [String: Data] {
                try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { !$0.hasSuffix("-shm") }
                    .reduce(into: [:]) { $0[$1] = try Data(contentsOf: dir.appendingPathComponent($1)) }
            }
            func allow(_ writing: Bool) throws {
                for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where !state.contains("only the folder") {
                    chmod(dir.appendingPathComponent(name).path, writing ? 0o600 : 0o400)
                }
                chmod(dir.path, writing ? 0o700 : 0o500)
            }
            let before = try contents()
            try allow(false)
            do {
                let ledger = openLedger(dir)
                XCTAssertNil(ledger.loadError, state)
                XCTAssertEqual(ledger.allEvents.map(\.tokens.input), [10], state)
                XCTAssertThrows { try ledger.append(ledger.allEvents) }
            }
            let coordinator = UsageCoordinator(dataDir: dir, settings: settings("claude-code"), adapters: [claude(root)])
            try append(claudeLine("m2", 7), log)
            XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 0, state)
            XCTAssertTrue(try contents() == before, "\(state): nothing written")
            try allow(true)
            writer = nil
            XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 1, "\(state): stores again once it can")
            XCTAssertEqual(inputs(dir), [7, 10], state)
        }
    }

    /// A journal that still holds usage, without the index file SQLite needs to read it: say so, never show old totals.
    func testPendingJournalWithoutWriteAccessIsNotIgnored() throws {
        guard geteuid() != 0 else { return }
        let source = makeTempDir(), dir = makeTempDir()
        func claudeEvents(_ id: String) -> [UsageEvent] {
            [UsageEvent(id: id, providerId: "claude-code", timestamp: Date(), tokens: TokenBreakdown(input: 1), sourceKind: "log")]
        }
        let writer = openLedger(source)
        writer.add(claudeEvents("a"))
        try rawDatabase(source).execute("PRAGMA wal_checkpoint(TRUNCATE)")
        writer.add(claudeEvents("b"))
        for suffix in ["", "-wal"] {
            try FileManager.default.copyItem(at: source.appendingPathComponent("usage.sqlite" + suffix), to: dir.appendingPathComponent("usage.sqlite" + suffix))
        }
        chmod(dir.path, 0o500)
        let ledger = openLedger(dir)
        let shown = ledger.allEvents.map(\.id).sorted()
        XCTAssertTrue(ledger.loadError != nil || shown == ["a", "b"], "shown: \(shown)")
        chmod(dir.path, 0o700)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id).sorted(), ["a", "b"])
    }

    // (n) Damage while the app runs: overwritten pages, then the good bytes back in place. The same coordinator
    // and one started after the repair must find everything stored before and read what came meanwhile.
    func testDamageWhileRunningIsNoticedAndNothingIsLost() throws {
        let dir = makeTempDir(), root = makeTempDir()
        let log = root.appendingPathComponent("a.jsonl"), file = dir.appendingPathComponent("usage.sqlite")
        try write((0..<400).map { claudeLine("m\($0)", 1) }.joined(), log)
        let coordinator = UsageCoordinator(dataDir: dir, settings: settings("claude-code"), adapters: [claude(root)])
        XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 400)
        try rawDatabase(dir).execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let good = try Data(contentsOf: file)
        func overwrite(_ data: Data) throws {   // same file, as a disk error would
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: data)
            try handle.close()
        }
        try overwrite(Data(repeating: 0x5A, count: good.count))
        try append(claudeLine("new", 7), log)
        XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 0)
        try overwrite(good)
        XCTAssertEqual(openLedger(dir).allEvents.count, 400)
        XCTAssertEqual(refreshAndWait(coordinator).insertedEvents, 1)
        let restarted = UsageCoordinator(dataDir: dir, settings: settings("claude-code"), adapters: [claude(root)])
        XCTAssertEqual(refreshAndWait(restarted).insertedEvents, 0)
        XCTAssertEqual(openLedger(dir).allEvents.count, 401)
        XCTAssertEqual(try rawDatabase(dir).texts("PRAGMA integrity_check"), ["ok"])
    }
}
