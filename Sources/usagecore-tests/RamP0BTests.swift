import Foundation
@testable import UsageCore

// Which lines of an old ledger.jsonl are events: exactly those whose timestamp the strict ISO 8601 parser accepts.
final class ClassifierUnificationTests: XCTestCase {

    /// r4 probe 八類(過期樣式,2000 年;Foundation .iso8601 收、strict 拒)。
    static let gapTimestamps: [String] = [
        "2000-01-01T00:00:00+15:00",   // offset 超上界(strict ≤ +14:00)
        "2000-01-01T00:00:00-13:00",   // offset 超下界(strict ≥ −12:00)
        "2000-01-01T00:00:00+08:60",   // tzMin > 59
        "2000-01-01T23:59:60Z",        // leap second(反解不相等)
        "2000-01-01T24:00:00Z",        // 24 時 roll-over
        "2000-02-30T00:00:00Z",        // invalid day normalize
        "2000-01-01T00:00:00Zgarbage", // 垃圾後綴(整串消耗拒)
        "0000-01-01T00:00:00Z",        // 年 0000(反解不相等)
    ]

    private func makeLine(id: String, provider: String = "claude-code", ts: String) throws -> String {
        let e = UsageEvent(id: id, providerId: provider, timestamp: Date(timeIntervalSince1970: 0),
                           tokens: TokenBreakdown(input: 1), sourceKind: "test")
        let data = try AtomicJSON.encoder().encode(e)
        var s = String(decoding: data, as: UTF8.self)
        // encoder .iso8601 對 epoch 0 輸出固定 "1970-01-01T00:00:00Z" —— 替換為目標 timestamp。
        guard s.contains("1970-01-01T00:00:00Z") else { throw JSONCodecError.notADictionary }
        s = s.replacingOccurrences(of: "1970-01-01T00:00:00Z", with: ts)
        return s
    }

    private func writeLedger(lines: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ram-p0b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("ledger.jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return dir
    }

    /// v3.3 §2:strict-rejected 行不得成為 typed event(= raw-only);membership 經
    /// containsEvent 保留(id 在 reservedRawIDs)。
    func testGapTimestampLinesAreRawOnlyNotTyped() throws {
        var lines: [String] = [try makeLine(id: "ok-1", ts: ISO8601.format(Date()))]
        for (i, ts) in Self.gapTimestamps.enumerated() {
            lines.append(try makeLine(id: "gap-\(i)", ts: ts))
        }
        let ledger = openLedger(try writeLedger(lines: lines))
        XCTAssertNil(ledger.loadError, "mixed file must load (typed row present)")
        XCTAssertEqual(ledger.allEvents.count, 1,
                       "strict-rejected lines must NOT enter typed events (got \(ledger.allEvents.map(\.id)))")
        XCTAssertEqual(ledger.allEvents.first?.id, "ok-1")
        for i in 0..<Self.gapTimestamps.count {
            XCTAssertFalse(ledger.allEvents.contains { $0.id == "gap-\(i)" },
                           "gap-\(i) must not be typed")
            XCTAssertTrue(ledger.containsEvent(id: "gap-\(i)"), "gap-\(i) is reserved by the ledger")
        }
    }

    /// v3.3 fail-closed:僅 strict-rejected 行的非空檔 = 解不出任何有效事件 → poisoned
    func testAllGapFileFailsClosedAsPoisoned() throws {
        let lines = try Self.gapTimestamps.enumerated().map { try makeLine(id: "gap-\($0.0)", ts: $0.1) }
        let ledger = openLedger(try writeLedger(lines: lines))
        XCTAssertTrue(ledger.loadError != nil,
                      "a non-empty file with zero classifier-accepted events must be poisoned (fail closed)")
        XCTAssertThrows { try ledger.deleteExpired(retentionDays: 92) }
        XCTAssertTrue(ledger.allEvents.isEmpty)
    }

    /// converse 分類 discriminator:fractional = classifier 接受 → typed(Foundation 亦收,
    /// 兩態同);小寫 t/z = classifier 接受 → typed(Foundation 拒 → unification 前為 raw-only,
    /// 本斷言紅;unification 後綠)。torn/非 JSON 斷尾不在本測試(既有 torn-tail 容忍)。
    func testConverseAndFractionalClassificationPinned() throws {
        let lines: [String] = [
            try makeLine(id: "frac", ts: "2000-01-01T00:00:00.123Z"),
            try makeLine(id: "lower", ts: "2000-01-01t00:00:00z"),
        ]
        let ledger = openLedger(try writeLedger(lines: lines))
        XCTAssertNil(ledger.loadError)
        XCTAssertTrue(ledger.allEvents.contains { $0.id == "frac" },
                      "fractional timestamp is classifier-accepted → typed event")
        XCTAssertTrue(ledger.allEvents.contains { $0.id == "lower" },
                      "lowercase t/z is classifier-accepted → typed event")
    }

    /// v3.3 §1b O4 raw-only arm:classifier-rejected 行的 provider 保留 full-physical
    /// 在場證據(typed 集縮小不得使 O4 證據提前消失 = non-regression)。
    func testRawOnlyProviderEvidencePreserved() throws {
        let lines = [
            try makeLine(id: "ok-1", ts: ISO8601.format(Date())),
            try makeLine(id: "gap-0", provider: "ghost", ts: "2000-01-01T00:00:00+15:00"),
        ]
        let dir = try writeLedger(lines: lines)
        let ledger = openLedger(dir)
        XCTAssertNil(ledger.loadError)
        XCTAssertTrue(ledger.hasUnreadableLines(providerId: "ghost"),
                      "raw-only line's provider must retain full-physical evidence (O4 arm)")
        XCTAssertFalse(ledger.hasUnreadableLines(providerId: "claude-code"),
                       "typed-only provider has no raw-only evidence")
        XCTAssertFalse(ledger.allEvents.contains { $0.providerId == "ghost" },
                       "ghost's only line is raw-only, never typed")
        XCTAssertTrue(openLedger(dir).hasUnreadableLines(providerId: "ghost"),
                      "evidence is stored")
    }

    /// 健康自寫帳本零行為變化(encoder .iso8601 輸出恆 classifier-accepted)。
    func testSelfWrittenRoundTripAllTyped() throws {
        let dir = makeTempDir()
        let events = (0..<5).map { i in
            UsageEvent(id: "self-\(i)", providerId: "claude-code",
                       timestamp: Date().addingTimeInterval(Double(-i) * 3600),
                       tokens: TokenBreakdown(input: 1), sourceKind: "test")
        }
        try ledgerLines(events).write(to: dir.appendingPathComponent("ledger.jsonl"))
        let reloaded = openLedger(dir)
        XCTAssertNil(reloaded.loadError)
        XCTAssertEqual(reloaded.allEvents.count, 5, "self-written lines are always classifier-accepted")
    }
}

// v3.3 §7 red-first:邊界三點四方一致 + 可見性 non-regression(design §1/§1a/§1b)。
final class RetentionVisibilityTests: XCTestCase {

    private func makeLedger() -> (UsageLedger, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ram-p0b-vis-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = ledgerFile(dir)
        return (UsageLedger(fileURL: url), url)
    }

    private func ev(_ id: String, _ ts: Date, provider: String = "claude-code") -> UsageEvent {
        UsageEvent(id: id, providerId: provider, timestamp: ts,
                   tokens: TokenBreakdown(input: 1), sourceKind: "test")
    }

    /// §7 邊界(#1 predicate):cutoff−1s expired / cutoff KEPT / cutoff+1s retained,
    /// 四方一致:predicate ≡ compact drop ≡ product(newestRetainedEvent)≡ retained interval。
    func testBoundaryThreePointsFourWayAgreement() throws {
        // A whole second: the database keeps times as seconds since 1970, which can move a fraction by 0.0000002 s.
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let days = 92
        let cutoff = UsageLedger.retentionCutoff(retentionDays: days, now: now)
        let (ledger, _) = makeLedger()
        _ = ledger.add([
            ev("below", cutoff.addingTimeInterval(-1), provider: "p-below"),
            ev("at",    cutoff,                        provider: "p-at"),
            ev("above", cutoff.addingTimeInterval(1),  provider: "p-above"),
        ])
        // 1) predicate
        XCTAssertTrue(UsageLedger.isExpired(cutoff.addingTimeInterval(-1), retentionDays: days, now: now))
        XCTAssertFalse(UsageLedger.isExpired(cutoff, retentionDays: days, now: now), "== cutoff 屬 KEPT")
        XCTAssertFalse(UsageLedger.isExpired(cutoff.addingTimeInterval(1), retentionDays: days, now: now))
        // 2) product newestRetainedEvent(per-provider)
        XCTAssertNil(ledger.newestRetainedEvent(providerId: "p-below", retentionDays: days, now: now))
        XCTAssertEqual(ledger.newestRetainedEvent(providerId: "p-at", retentionDays: days, now: now)?.id, "at")
        XCTAssertEqual(ledger.newestRetainedEvent(providerId: "p-above", retentionDays: days, now: now)?.id, "above")
        // 3) retained interval 事件集(clamp 起點 = cutoff;含 == cutoff)
        let retained = UsageLedger.retainedInterval(retentionDays: days, now: now)
        var seen: [String] = []
        ledger.forEachEvent(in: retained) { seen.append($0.id) }
        XCTAssertEqual(Set(seen), ["at", "above"], "interval [cutoff, now) 含 == cutoff、排除 < cutoff")
        // 4) compact drop(同一 predicate;物理刪除唯 below)
        try ledger.deleteExpired(retentionDays: days, now: now)
        XCTAssertEqual(Set(ledger.allEvents.map(\.id)), ["at", "above"])
    }

    /// §7 可見性(#2 non-regression):過期事件物理在場 → product 不可見;
    /// **但** O4/full-physical 仍見(hasPriorEvidence 的 newestEvent 源)。
    func testExpiredPhysicalInvisibleToProductButVisibleToO4() {
        let now = Date()
        let days = 92
        let old = now.addingTimeInterval(-Double(days + 49) * 86400)   // 141d 前(過期)
        let (ledger, _) = makeLedger()
        _ = ledger.add([
            ev("a-old", old, provider: "A"),
            ev("a-old2", old.addingTimeInterval(86400), provider: "A"),  // 連續兩過期日(判別 streak 窗)
            ev("a-new", now.addingTimeInterval(-60), provider: "A"),
            ev("b-old", old.addingTimeInterval(1), provider: "B"),      // B 僅過期事件
        ])
        // product 面
        XCTAssertEqual(ledger.newestRetainedEvent(providerId: "A", retentionDays: days, now: now)?.id, "a-new")
        XCTAssertNil(ledger.newestRetainedEvent(providerId: "B", retentionDays: days, now: now),
                     "B 僅過期(未壓縮)事件 → product 空狀態")
        // streak retained 版不含過期日;full-history 版(既有語義)含
        let retained = UsageLedger.retainedInterval(retentionDays: days, now: now)
        let utc = Calendar.current
        let sRetained = ledger.usageStreak(in: retained, now: now, calendar: utc)
        let sFull = ledger.usageStreak(in: DateInterval(start: .distantPast, end: now), now: now, calendar: utc)
        XCTAssertEqual(sRetained.longest, 1, "retained 窗內僅今天一日(過期連續兩日不得計入)")
        XCTAssertEqual(sFull.longest, 2, "full-history 版(既有語義)仍見過期連續兩日")
        // O4/full-physical 面(§1b:typed 過期事件仍是 full-physical evidence)
        XCTAssertNotNil(ledger.newestEvent(providerId: "B"), "O4 全量 newestEvent 必須仍見過期事件")
        XCTAssertTrue(ledger.containsEvent(id: "b-old"))
        // 物理在場不變(未 compact)
        XCTAssertEqual(ledger.allEvents.count, 4)
    }

    /// clampToRetained:起點 clamp、end 不動、全過期 → 空區間。
    func testClampToRetainedGeometry() {
        let now = Date()
        let days = 92
        let cutoff = UsageLedger.retentionCutoff(retentionDays: days, now: now)
        let allTime = DateInterval(start: .distantPast, end: now)
        let clamped = UsageLedger.clampToRetained(allTime, retentionDays: days, now: now)
        XCTAssertEqual(clamped.start, cutoff)
        // DateInterval 以 start+duration 表示,distantPast 量級下 end 重算有 μs 級浮點捨入;
        // 事件時戳為秒級粒度,production 無實質影響 —— 容差斷言。
        XCTAssertTrue(abs(clamped.end.timeIntervalSince(now)) < 0.001)
        let inside = DateInterval(start: cutoff.addingTimeInterval(3600), end: now)
        XCTAssertEqual(UsageLedger.clampToRetained(inside, retentionDays: days, now: now), inside,
                       "窗內區間不動")
        let fullyExpired = DateInterval(start: .distantPast, end: cutoff.addingTimeInterval(-3600))
        let empty = UsageLedger.clampToRetained(fullyExpired, retentionDays: days, now: now)
        XCTAssertEqual(empty.start, empty.end, "全過期請求收斂為空區間(start == end == cutoff)")
        XCTAssertEqual(empty.start, cutoff)
    }
}
