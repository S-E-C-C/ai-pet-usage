import Foundation
@testable import UsageCore

/// `UsageLedger` on `ledger.jsonl`: nothing lost, nothing counted twice, whatever fails.
final class LedgerStorageTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    private func event(_ id: String, _ seconds: Double = 0, provider: String = "codex", input: Int = 1,
                       model: String? = nil, project: String? = nil) -> UsageEvent {
        UsageEvent(id: id, providerId: provider, projectId: project, projectName: project, modelId: model,
                   timestamp: start.addingTimeInterval(seconds), tokens: TokenBreakdown(input: input), sourceKind: "test")
    }

    func testFieldsAndFractionalSecondsAreCutToWholeSecondsOnAppend() throws {
        let dir = makeTempDir()
        let full = UsageEvent(id: "a'\"é😀\n", providerId: "claude-code", accountId: "x", projectId: "/p", projectName: "p", modelId: "m",
                              timestamp: Date(timeIntervalSince1970: 1_790_000_000.123456), tokens: TokenBreakdown(input: 1, output: 2, cacheRead: 3, cacheWrite5m: 4, cacheWrite1h: 5, cacheWriteUnknown: 6),
                              sourceKind: "k", providerCostUSD: 1e-9, speed: "fast")
        let events = [full, event("bare", 1)]
        XCTAssertEqual(try openLedger(dir).append(events), 2)
        var expected = events
        expected[0].timestamp = Date(timeIntervalSince1970: 1_790_000_000)
        XCTAssertEqual(try Data(contentsOf: ledgerFile(dir)), ledgerLines(expected))
        XCTAssertEqual(openLedger(dir).allEvents, expected)
    }

    // (h)
    func testFailedAppendStoresNothingAndNamesStayRight() throws {
        let dir = makeTempDir()
        let ledger = openLedger(dir)
        ledger.add([event("old", 0, provider: "codex", model: "m-old", project: "/old")])
        let database = try rawDatabase(dir)
        try database.failEventInserts(when: "NEW.id = 'bad'")
        // New names get their numbers in the failing transaction…
        let first = event("n1", 1, provider: "p-1", model: "m-1", project: "/1"), second = event("n2", 2, provider: "p-2", model: "m-2", project: "/2")
        XCTAssertThrows { try ledger.append([first, second, self.event("bad", 3), self.event("never", 4)]) }
        XCTAssertEqual(ledger.allEvents.map(\.id), ["old"])
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["old"])
        XCTAssertFalse(ledger.containsEvent(id: "n1"))
        XCTAssertNil(ledger.loadError, "a failed write is not a damaged database")
        try database.allowEventInserts()
        // …and those numbers now go to other names, in the opposite order.
        let expected = [event("old", 0, provider: "codex", model: "m-old", project: "/old"), first, second,
                        event("x", 5, provider: "p-x", model: "m-x", project: "/x")]
        XCTAssertEqual(try ledger.append([expected[3]]), 1)
        XCTAssertEqual(try ledger.append([second, first]), 2)
        XCTAssertEqual(ledger.allEvents, expected)
        XCTAssertEqual(openLedger(dir).allEvents, expected, "the same through a connection without cached names")
        XCTAssertEqual(ledger.totals(in: DateInterval(start: .distantPast, end: .distantFuture), providerId: "p-2").input, 1)
    }

    // (h) The same for a write lock held by another process.
    func testAppendWaitsForAnotherWriter() throws {
        let dir = makeTempDir()
        let ledger = openLedger(dir)
        let other = try rawDatabase(dir)
        try other.execute("BEGIN IMMEDIATE")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { try! other.execute("COMMIT") }
        XCTAssertEqual(try ledger.append([event("a")]), 1)
        XCTAssertEqual(openLedger(dir).allEvents.count, 1)
    }

    // (i)
    func testAnIdIsStoredOnceWithinABatchAndAcrossInstances() throws {
        let dir = makeTempDir()
        let a = openLedger(dir), b = openLedger(dir)
        XCTAssertEqual(try a.append([event("x", 0, input: 5), event("x", 1, provider: "other", input: 7), event("y", 2)]), 2)
        XCTAssertEqual(try b.append([event("x", 3, input: 9), event("z", 3), event("y", 4)]), 1)
        XCTAssertEqual(try a.append([event("z", 5, input: 100)]), 0)
        XCTAssertEqual(a.allEvents, [event("x", 0, input: 5), event("y", 2), event("z", 3)])
        XCTAssertEqual(b.allEvents, a.allEvents)
        // Two writers at once.
        let batch = (0..<400).map { event("c\($0)", Double($0)) }
        var added = [0, 0]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            for part in stride(from: 0, to: 400, by: 20) {
                let n = (i == 0 ? a : b).add(Array(batch[part..<part + 20]))
                lock.lock(); added[i] += n; lock.unlock()
            }
        }
        XCTAssertEqual(added[0] + added[1], 400)
        XCTAssertEqual(a.allEvents.count, 403)
    }

    // (j)
    func testOrder() throws {
        let dir = makeTempDir()
        let ledger = openLedger(dir)
        ledger.add([event("t5-first", 5), event("t9", 9), event("t5-second", 5)])
        ledger.add([event("t1", 1), event("t5-third", 5), event("t5.0001", 5.0001)])
        let expected = ["t1", "t5-first", "t5-second", "t5-third", "t5.0001", "t9"]
        XCTAssertEqual(ledger.allEvents.map(\.id), expected)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), expected)
        XCTAssertEqual(ledger.newestEvent()?.id, "t9")
        XCTAssertEqual(ledger.oldestTimestamp, start.addingTimeInterval(1))
        ledger.add([event("t9-later", 9)])
        XCTAssertEqual(ledger.newestEvent()?.id, "t9-later")
        XCTAssertEqual(ledger.newestEvent(providerId: "nobody")?.id, nil)
        // Half-open interval, exact at both ends.
        var seen: [String] = []
        ledger.forEachEvent(in: DateInterval(start: start.addingTimeInterval(5), end: start.addingTimeInterval(9))) { seen.append($0.id) }
        XCTAssertEqual(seen, ["t5-first", "t5-second", "t5-third", "t5.0001"])
    }

    // (k)
    func testRetentionCutoffIsExact() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let cutoff = UsageLedger.retentionCutoff(retentionDays: 92, now: now)
        let ledger = openLedger(makeTempDir())
        func at(_ id: String, _ offset: Double) -> UsageEvent {
            UsageEvent(id: id, providerId: "codex", timestamp: cutoff.addingTimeInterval(offset), tokens: TokenBreakdown(input: 1), sourceKind: "t")
        }
        ledger.add([at("before", -0.001), at("long-before", -86400), at("at", 0), at("after", 0.001)])
        for _ in 0..<2 {
            try ledger.deleteExpired(retentionDays: 92, now: now)
            XCTAssertEqual(ledger.allEvents.map(\.id), ["at", "after"])
        }
        XCTAssertEqual(ledger.newestRetainedEvent(retentionDays: 92, now: now)?.id, "after")
        XCTAssertEqual(try ledger.append([at("at", 0)]), 0)

        // The ledger keeps whole seconds: an event in the second of the cutoff counts as its start.
        let fraction = openLedger(makeTempDir())
        fraction.add([at("same second", 0.8), at("next second", 1)])
        try fraction.deleteExpired(retentionDays: 92, now: now.addingTimeInterval(0.75))
        XCTAssertEqual(fraction.allEvents.map(\.id), ["next second"])
    }

    // Project names and paths go with the last event that used them; another instance's memory of them must not leak in.
    func testUnusedNamesAreRemovedAndNeverMixedUp() throws {
        let dir = makeTempDir()
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        func at(_ id: String, _ project: String, daysAgo: Double) -> UsageEvent {
            UsageEvent(id: id, providerId: "codex", projectId: project, timestamp: now.addingTimeInterval(-daysAgo * 86400),
                       tokens: TokenBreakdown(input: 1), sourceKind: "t")
        }
        let mine = openLedger(dir), other = openLedger(dir)
        mine.add([at("new", "/kept", daysAgo: 1), at("old", "/gone", daysAgo: 100)])
        XCTAssertEqual(mine.allEvents.map(\.projectId), ["/gone", "/kept"])
        try other.deleteExpired(retentionDays: 92, now: now)
        XCTAssertEqual(Set(try rawDatabase(dir).texts("SELECT text FROM names").compactMap { $0 }), ["codex", "/kept", "t"])
        other.add([at("b", "/other", daysAgo: 1)])
        mine.add([at("c", "/gone", daysAgo: 1)])   // `mine` knew the removed name's id
        for ledger in [mine, other, openLedger(dir)] {
            XCTAssertEqual(ledger.allEvents.map { "\($0.id) \($0.projectId ?? "-")" }.sorted(), ["b /other", "c /gone", "new /kept"])
        }
    }

    func testTextsWithNULAndEmptyTextsStayDistinct() throws {
        let dir = makeTempDir()
        let texts = ["a\u{0}b", "a\u{0}c", "a", "", "\u{0}", "é漢🙂"]
        let events = texts.enumerated().map { event("id\($1)", Double($0), project: $1) }
        XCTAssertEqual(try openLedger(dir).append(events), texts.count)
        XCTAssertEqual(try openLedger(dir).append(events), 0)
        XCTAssertEqual(openLedger(dir).allEvents, events)
    }

    // A write refused by a broken connection must not be repeated on it for ever.
    func testFailedWriteReopensTheDatabase() throws {
        let dir = makeTempDir()
        let ledger = openLedger(dir)
        ledger.add([event("a")])
        try rawDatabase(dir).execute("CREATE TRIGGER t BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'no'); END")
        XCTAssertThrows { try ledger.append([self.event("b")]) }
        try rawDatabase(dir).execute("DROP TRIGGER t")
        ledger.recover()
        XCTAssertNil(ledger.loadError)
        XCTAssertEqual(try ledger.append([event("b")]), 1)
        XCTAssertEqual(ledger.allEvents.count, 2)
    }

    // (l)
    func testRevision() throws {
        let dir = makeTempDir()
        let mine = openLedger(dir), other = openLedger(dir)
        mine.add([event("a")])
        let revision = mine.revision
        _ = mine.allEvents; _ = mine.newestEvent(); _ = mine.containsEvent(id: "a"); _ = try mine.scanState(providerId: "codex")
        _ = mine.totals(in: DateInterval(start: .distantPast, end: .distantFuture)); _ = other.allEvents
        XCTAssertEqual(mine.revision, revision, "reading changes nothing")
        other.add([event("a")])
        XCTAssertEqual(mine.revision, revision, "a write that adds nothing")
        other.add([event("b", 1)])
        let afterInsert = mine.revision
        XCTAssertTrue(afterInsert != revision, "another connection added an event")
        XCTAssertEqual(mine.revision, afterInsert)
        try other.deleteExpired(retentionDays: 1, now: start.addingTimeInterval(200 * 86400))
        XCTAssertTrue(mine.revision != afterInsert, "another connection deleted events")
        XCTAssertEqual(mine.allEvents.count, 0)
    }

    // (m)
    func testQueriesAndWritesInsideAWalk() throws {
        let dir = makeTempDir()
        let ledger = openLedger(dir)
        let everything = DateInterval(start: .distantPast, end: .distantFuture)
        let events = (0..<50).map { event("e\($0)", Double($0), provider: "p\($0 % 3)", model: "m\($0 % 7)") }
        ledger.add(events)
        XCTAssertEqual(ledger.allEvents.count, 50)   // from here on the walk's statement is a cached one
        var outer: [UsageEvent] = [], innerCounts = Set<Int>(), newest = Set<String>()
        ledger.forEachEvent(in: everything) { e in
            outer.append(e)
            var inner = 0
            ledger.forEachEvent(in: everything) { _ in inner += 1 }   // the same statement, nested
            innerCounts.insert(inner)
            newest.insert(ledger.newestEvent()?.id ?? "none")
            XCTAssertTrue(ledger.containsEvent(id: e.id))
        }
        XCTAssertEqual(outer, events)
        XCTAssertEqual(innerCounts, [50])
        XCTAssertEqual(newest, ["e49"])

        // Writes from inside: an insert (before the current position), one that fails and rolls back, and marks.
        let database = try rawDatabase(dir)
        try database.failEventInserts(when: "NEW.id = 'bad'")
        var walked: [UsageEvent] = []
        ledger.forEachEvent(in: everything) { e in
            walked.append(e)
            guard walked.count % 10 == 5 else { return }
            ledger.add([self.event("w\(walked.count)", -Double(walked.count), provider: "new\(walked.count)")])
            XCTAssertThrows { try ledger.append([self.event("n", 0, provider: "lost\(walked.count)"), self.event("bad")]) }
            try! ledger.saveScanState(ScanState(files: ["/\(walked.count)": FileScanMark(offset: 1, size: 1)]), replacing: ScanState(), providerId: "codex")
        }
        XCTAssertEqual(walked, events, "the walk goes on undisturbed")
        XCTAssertNil(ledger.loadError)
        let after = [45, 35, 25, 15, 5].map { event("w\($0)", -Double($0), provider: "new\($0)") } + events
        XCTAssertEqual(ledger.allEvents, after)
        XCTAssertEqual(openLedger(dir).allEvents, after)
        XCTAssertEqual(try ledger.scanState(providerId: "codex").files.count, 5)
        XCTAssertEqual(try database.texts("PRAGMA integrity_check"), ["ok"])
    }

    // (o)
    func testDatabaseFilesAreReadableByTheUserOnly() throws {
        let previous = umask(0)
        defer { umask(previous) }
        let dir = makeTempDir()
        let ledger = openLedger(dir)
        ledger.add([event("a")])
        for name in [UsageLedger.indexName, UsageLedger.indexName + "-wal", UsageLedger.indexName + "-shm", "ledger.jsonl"] {
            let attributes = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(name).path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, name)
        }
        XCTAssertEqual(ledger.allEvents.count, 1)
    }

    // (p)
    func testDatabaseOfANewerVersionIsRebuiltFromLedger() throws {
        let dir = makeTempDir()
        do {
            let ledger = openLedger(dir)
            ledger.add([event("a")])
            try ledger.saveScanState(ScanState(files: ["/l": FileScanMark(offset: 1, size: 1)]), replacing: ScanState(), providerId: "codex")
        }
        // Not in WAL mode, so that even switching the mode would show as a change.
        do { try rawDatabase(dir).execute("PRAGMA user_version=2; PRAGMA journal_mode=DELETE") }
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["a"])
        XCTAssertEqual(try ledger.append([event("b")]), 1)
        XCTAssertEqual(openLedger(dir).allEvents.map(\.id), ["a", "b"])
    }

    // (q)
    func testMarks() throws {
        let dir = makeTempDir()
        let ledger = openLedger(dir), database = try rawDatabase(dir)
        let context = ["cwd": "/ü 'x' \"y\"\n", "empty": "", "k😀": "v"]
        let first = ScanState(files: ["/a": FileScanMark(offset: 1, size: 2, context: context), "/b é": FileScanMark(offset: Int64.max, size: 0),
                                      "/c": FileScanMark(offset: 3, size: 3, context: [:])])
        try ledger.saveScanState(first, replacing: ScanState(), providerId: "codex")
        try ledger.saveScanState(ScanState(files: ["/a": FileScanMark(offset: 77, size: 77)]), replacing: ScanState(), providerId: "claude-code")
        XCTAssertEqual(try openLedger(dir).scanState(providerId: "codex"), first)
        XCTAssertEqual(try ledger.scanState(providerId: "claude-code").files["/a"]?.offset, 77)
        XCTAssertEqual(try ledger.scanState(providerId: "grok-code"), ScanState())

        // Only the difference is written: record every change of the table.
        try database.execute("""
            CREATE TABLE changes(text TEXT);
            CREATE TRIGGER i AFTER INSERT ON marks BEGIN INSERT INTO changes VALUES('write ' || NEW.provider || ' ' || NEW.path); END;
            CREATE TRIGGER d AFTER DELETE ON marks BEGIN INSERT INTO changes VALUES('delete ' || OLD.provider || ' ' || OLD.path); END;
            """)
        var second = first
        second.files["/a"]?.offset = 2
        second.files["/b é"] = nil
        second.files["/d"] = FileScanMark(offset: 4, size: 4)
        try ledger.saveScanState(second, replacing: first, providerId: "codex")
        XCTAssertEqual(try database.texts("SELECT DISTINCT text FROM changes ORDER BY text"), ["delete codex /b é", "write codex /a", "write codex /d"])
        XCTAssertEqual(try openLedger(dir).scanState(providerId: "codex"), second)
        XCTAssertEqual(try ledger.scanState(providerId: "claude-code").files.count, 1)

        try database.execute("DELETE FROM changes")
        try ledger.saveScanState(second, replacing: second, providerId: "codex")
        XCTAssertEqual(try database.value("SELECT count(*) FROM changes"), 0)

        // All or nothing.
        try database.execute("CREATE TRIGGER f BEFORE DELETE ON marks BEGIN SELECT RAISE(ABORT, 'injected'); END")
        XCTAssertThrows { try ledger.saveScanState(ScanState(files: ["/z": FileScanMark(offset: 9, size: 9)]), replacing: second, providerId: "codex") }
        XCTAssertEqual(try ledger.scanState(providerId: "codex"), second)
    }

    // (u)
    func testAggregationsMatchAPlainComputation() throws {
        struct Random: RandomNumberGenerator {   // SplitMix64: the same events in every run
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        var random = Random(state: 20_261_223)
        let models: [(String, [String?])] = [("codex", ["gpt-5", "gpt-5-codex", nil, "unknown"]), ("claude-code", ["claude-opus-4-6", "claude-sonnet-4-5", nil]),
                                             ("grok-code", [nil, "no-price"]), ("opencode", ["claude-opus-4-6", ""])]
        let projects: [(String?, String?)] = [("/w/alpha", "alpha"), ("/w/beta", "beta"), ("/other/alpha", "alpha"), (nil, nil), ("/w/noname", nil)]
        let from = date("2026-02-01T00:00:00Z").timeIntervalSince1970   // across the start of daylight saving time in New York
        var events: [UsageEvent] = []
        for i in 0..<2000 {
            let (provider, names) = models.randomElement(using: &random)!
            let project = projects.randomElement(using: &random)!
            var seconds = Double.random(in: 0..<(100 * 86400), using: &random)
            if i % 3 == 0 { seconds.round() }
            if i % 20 == 1 { seconds = events[i - 1].timestamp.timeIntervalSince1970 - from }   // equal times
            func tokens(_ n: Int) -> Int { Int.random(in: 0...n, using: &random) }
            events.append(UsageEvent(id: "e\(i)", providerId: provider, projectId: project.0, projectName: project.1,
                                     modelId: names.randomElement(using: &random)!, timestamp: Date(timeIntervalSince1970: from + seconds),
                                     tokens: TokenBreakdown(input: tokens(90_000), output: tokens(9_000), cacheRead: tokens(900_000), cacheWrite5m: tokens(5_000),
                                                            cacheWrite1h: tokens(3_000), cacheWriteUnknown: tokens(50)),
                                     sourceKind: "s", providerCostUSD: provider == "opencode" ? Double.random(in: 0.001...2, using: &random) : nil,
                                     speed: [nil, nil, "fast", "turbo"].randomElement(using: &random)!))
        }
        events = events.map { var e = $0; e.timestamp = Date(timeIntervalSince1970: e.timestamp.timeIntervalSince1970.rounded(.down)); return e }
        let dir = makeTempDir()
        var rest = events[...]
        while !rest.isEmpty {
            let n = Int.random(in: 1...150, using: &random)
            openLedger(dir).add(Array(rest.prefix(n)) + Array(events.prefix(n)))   // each batch also repeats known events
            rest = rest.dropFirst(n)
        }
        let ledger = openLedger(dir)
        let pricing = PricingRegistry(entries: PricingRegistry.builtInDefaults)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let sorted = events.enumerated().sorted { ($0.element.timestamp, $0.offset) < ($1.element.timestamp, $1.offset) }.map(\.element)
        XCTAssertEqual(ledger.allEvents, sorted)

        func sum(_ events: [UsageEvent]) -> TokenBreakdown { events.reduce(.zero) { $0 + $1.tokens } }
        func sameCost(_ a: CostResult, _ b: CostResult, _ label: String) {
            XCTAssertEqual(a.knownUSD, b.knownUSD, accuracy: 1e-6, label)
            XCTAssertEqual(a.providerReportedUSD, b.providerReportedUSD, accuracy: 1e-6, label)
            XCTAssertEqual(a.unknownModelTokens, b.unknownModelTokens, label)
            XCTAssertEqual(a.isEstimated, b.isEstimated, label)
        }
        func totals<K: Hashable>(_ events: [UsageEvent], _ key: (UsageEvent) -> K?) -> [K: Int] {
            var result: [K: Int] = [:]
            for e in events { if let k = key(e) { result[k, default: 0] += e.tokens.total } }
            return result
        }
        func top(_ totals: [String: Int]) -> String? { totals.max { $0.value < $1.value }?.key }

        let whole = DateInterval(start: Date(timeIntervalSince1970: from), duration: 100 * 86400)
        let part = DateInterval(start: sorted[300].timestamp, end: sorted[1500].timestamp)   // edges exactly on events
        for interval in [whole, part] {
            let inside = sorted.filter { $0.timestamp >= interval.start && $0.timestamp < interval.end }
            XCTAssertGreaterThan(inside.count, 1000)
            XCTAssertEqual(ledger.totals(in: interval), sum(inside))
            for (provider, _) in models {
                XCTAssertEqual(ledger.totals(in: interval, providerId: provider), sum(inside.filter { $0.providerId == provider }), provider)
            }

            let days = ledger.dailyBuckets(in: interval, calendar: calendar, pricing: pricing)
            let byDay = Dictionary(grouping: inside) { calendar.startOfDay(for: $0.timestamp) }
            XCTAssertEqual(days.map(\.day), byDay.keys.sorted())
            for day in days {
                let events = byDay[day.day]!
                XCTAssertEqual(day.tokens, sum(events).total)
                XCTAssertEqual(day.byProvider, totals(events) { $0.providerId })
                XCTAssertEqual(day.topProject, top(totals(events) { $0.projectName ?? "(unknown)" }))
                XCTAssertEqual(day.topModel, top(totals(events) { $0.modelId }))
                sameCost(day.cost, pricing.cost(of: events), "day \(day.day)")
            }

            let hours = ledger.hourlyBuckets(in: interval, calendar: calendar)
            let byHour = Dictionary(grouping: inside) { Date(timeIntervalSince1970: ($0.timestamp.timeIntervalSince1970 / 3600).rounded(.down) * 3600) }
            XCTAssertEqual(hours.map(\.start), byHour.keys.sorted())
            for hour in hours {
                let events = byHour[hour.start]!
                XCTAssertEqual(hour.breakdown, sum(events))
                XCTAssertEqual(hour.tokens, sum(events).total)
                XCTAssertEqual(hour.byProvider, totals(events) { $0.providerId })
                XCTAssertEqual(hour.topProject, top(totals(events) { $0.projectName ?? "(unknown)" }))
            }

            func checkModels(_ rows: [ModelUsageSummary], _ events: [UsageEvent], _ label: String) {
                let expected = Dictionary(grouping: events) { "\($0.providerId)|\($0.modelId.map { "=" + $0 } ?? "none")" }
                XCTAssertEqual(rows.map { "\($0.providerId)|\($0.modelId.map { "=" + $0 } ?? "none")" }.sorted(), expected.keys.sorted(), label)
                for row in rows {
                    let events = expected["\(row.providerId)|\(row.modelId.map { "=" + $0 } ?? "none")"] ?? []
                    XCTAssertEqual(row.tokens, sum(events), label)
                    sameCost(row.cost, pricing.cost(of: events), label)
                }
            }
            checkModels(ledger.modelSummaries(in: interval, pricing: pricing), inside, "models")

            let (projectRows, projectModels) = ledger.projectSummariesWithModels(in: interval, pricing: pricing)
            let byProject = Dictionary(grouping: inside) { $0.projectId ?? "(unknown project)" }
            XCTAssertEqual(projectRows.map(\.projectId), byProject.keys.sorted { sum(byProject[$0]!).total > sum(byProject[$1]!).total })
            XCTAssertEqual(Set(projectModels.keys), Set(byProject.keys))
            for row in projectRows {
                let events = byProject[row.projectId]!
                XCTAssertEqual(row.tokens, sum(events), row.projectId)
                XCTAssertEqual(row.providers, Set(events.map(\.providerId)).sorted(), row.projectId)
                XCTAssertEqual(row.topModel, top(totals(events) { $0.modelId }), row.projectId)
                XCTAssertEqual(row.lastActive, events.map(\.timestamp).max(), row.projectId)
                XCTAssertEqual(row.shareOfPeriod, Double(sum(events).total) / Double(sum(inside).total), accuracy: 1e-12, row.projectId)
                sameCost(row.cost, pricing.cost(of: events), row.projectId)
                checkModels(projectModels[row.projectId] ?? [], events, row.projectId)
            }
        }
    }

    // Another process (app or CLI) stores an event while the page is being built: all its numbers are from before.
    func testAPageShowsOneStateOfTheDatabase() throws {
        for report in [false, true] {
            let dir = makeTempDir()
            let now = max(Date(), Calendar.current.startOfDay(for: Date()).addingTimeInterval(60))
            func use(_ id: String, _ input: Int) -> UsageEvent {
                UsageEvent(id: id, providerId: "codex", projectId: "/p", modelId: "m", timestamp: now.addingTimeInterval(-5),
                           tokens: TokenBreakdown(input: input), sourceKind: "test")
            }
            openLedger(dir).add([use("a", 100)])
            let adapter = InterruptingAdapter { openLedger(dir).add([use("b", 50)]) }
            let coordinator = UsageCoordinator(dataDir: dir, settings: CoreSettings(enabledProviders: ["codex"]), adapters: [adapter])
            let done = DispatchSemaphore(value: 0)
            var numbers: [[Int]] = []
            Task {
                for _ in 0..<2 {
                    if report {
                        let r = await coordinator.reportData(kind: .today, now: now)
                        numbers.append([r.totals.total, r.projects.first?.tokens.total ?? 0, r.models.first?.tokens.total ?? 0])
                    } else {
                        let d = await coordinator.dashboard(now: now)
                        numbers.append([d.todayTotals.total, d.topProjects.first?.tokens.total ?? 0, d.models.first?.tokens.total ?? 0,
                                        d.hourly.reduce(0) { $0 + $1.tokens }, Int(d.burnRateTokensPerHour)])
                    }
                }
                done.signal()
            }
            done.wait()
            XCTAssertEqual(numbers, [100, 150].map { [Int](repeating: $0, count: report ? 3 : 5) }, "report: \(report)")
        }
    }
}

/// Runs `action` once when it is first asked whether its logs exist, which happens in the middle of building a page.
private final class InterruptingAdapter: ProviderAdapter, @unchecked Sendable {
    private var action: (() -> Void)?
    init(_ action: @escaping () -> Void) { self.action = action }
    let providerId = "codex", displayName = "Codex"
    let roots: [URL] = []
    let reportedLimitCapability = ReportedLimitCapability.notProvided
    func detectAvailability() -> ProviderAvailability {
        action?()
        action = nil
        return ProviderAvailability(available: true, detail: "test")
    }
    func refreshUsage(state: ScanState) throws -> (AdapterRefreshResult, ScanState) { (AdapterRefreshResult(), state) }
    func explainDataSources() -> String { "" }
    func explainRequiredPermissions() -> String { "" }
}
