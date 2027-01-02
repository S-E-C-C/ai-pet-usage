import Foundation
@testable import UsageCore

// Found by the 2027-01-02 bug hunt. Each expected value is written from the contract, not read from the code:
// a log line whose token counts are negative or beyond 1e15 is malformed and is skipped (never a trap, never a
// negative count); the baseline it would have moved stays put; a retention of 0 or below deletes nothing recent.

final class MalformedCountTests: XCTestCase {
    private let huge = "9223372036854775807"   // Int.max

    func testClaudeSkipsLinesWithOutOfRangeCounts() throws {
        for usage in [#""input_tokens":\#(huge),"output_tokens":1"#,
                      #""input_tokens":-1000,"output_tokens":1"#,
                      #""input_tokens":1,"cache_creation":{"ephemeral_5m_input_tokens":\#(huge),"ephemeral_1h_input_tokens":\#(huge)}"#] {
            let l = #"{"type":"assistant","timestamp":"2026-12-01T00:00:00Z","uuid":"u","message":{"id":"m","model":"claude-x","usage":{\#(usage)}}}"#
            let rec = try JSONDecoder().decode(ClaudeCodeAdapter.ClaudeAssistantLine.self, from: Data(l.utf8))
            XCTAssertNil(ClaudeCodeAdapter.parseAssistantLine(rec, sourcePath: "/c"), "claude skips {\(usage)}")
        }
        let ok = #"{"type":"assistant","timestamp":"2026-12-01T00:00:00Z","uuid":"u","message":{"id":"m","model":"claude-x","usage":{"input_tokens":1000000000000000,"output_tokens":2}}}"#
        let rec = try JSONDecoder().decode(ClaudeCodeAdapter.ClaudeAssistantLine.self, from: Data(ok.utf8))
        XCTAssertEqual(ClaudeCodeAdapter.parseAssistantLine(rec, sourcePath: "/c")?.tokens.input, 1_000_000_000_000_000,
                       "claude keeps a count at the cap")
    }

    func testAgySkipsLinesWithOutOfRangeCountsAndKeepsItsBaseline() {
        var ctx = AgyAdapter.FileContext(from: nil), events: [UsageEvent] = [], errors = 0
        func feed(_ fields: String, _ offset: Int64) {
            let l = #"{"step_index":1,"created_at":"2026-12-01T00:00:00Z",\#(fields)}"#
            AgyAdapter.parseLine(Data(l.utf8), decoder: JSONDecoder(), conversationId: "c", byteOffset: offset,
                                 sourcePath: "/t", ctx: &ctx, events: &events, parseErrors: &errors)
        }
        feed(#""input_tokens":10,"output_tokens":1,"cache_read_tokens":500"#, 0)
        feed(#""input_tokens":\#(huge),"output_tokens":1"#, 1)
        feed(#""input_tokens":-100,"output_tokens":200"#, 2)
        feed(#""input_tokens":1,"output_tokens":1,"cache_read_tokens":\#(huge)"#, 3)
        XCTAssertEqual(events.count, 1, "agy: only the well-formed line is an event")
        XCTAssertEqual(errors, 3, "agy: each malformed line is a parse error")
        XCTAssertEqual(ctx.lastCacheRead, 500, "agy: a skipped line leaves the cache-read baseline alone")
        XCTAssertFalse(events.contains { $0.tokens.input < 0 }, "agy: no negative count")
    }

    func testGrokSkipsOutOfRangeTotalsAndKeepsItsBaseline() {
        var ctx = GrokCodeAdapter.FileContext(from: nil), events: [UsageEvent] = [], errors = 0
        for (i, v) in ["100", "1e20", "-9223372036854775808", huge, "1e400", "150"].enumerated() {
            let l = #"{"timestamp":\#(1800000000 + i),"params":{"_meta":{"totalTokens":\#(v)}}}"#
            GrokCodeAdapter.parseLine(Data(l.utf8), decoder: JSONDecoder(), ctx: &ctx, sessionId: "s", byteOffset: Int64(i),
                                      sourcePath: "/g", events: &events, parseErrors: &errors)
        }
        XCTAssertEqual(events.map(\.tokens.input), [100, 50], "grok: 100, then 150 measured from the kept baseline")
        XCTAssertEqual(errors, 4, "grok: every malformed total is a parse error")
        // A null or missing total is a line that carries no count: skipped, not an error, baseline untouched.
        for l in [#"{"timestamp":1800000100,"params":{"_meta":{"totalTokens":null}}}"#,
                  #"{"timestamp":1800000101,"params":{"_meta":{"eventId":"x"}}}"#] {
            GrokCodeAdapter.parseLine(Data(l.utf8), decoder: JSONDecoder(), ctx: &ctx, sessionId: "s", byteOffset: 9,
                                      sourcePath: "/g", events: &events, parseErrors: &errors)
        }
        XCTAssertEqual(errors, 4, "grok: null or missing total is not an error")
        XCTAssertEqual(ctx.cumulativeTokens, 150, "grok: baseline untouched by lines without a count")
    }

    func testCodexSkipsOutOfRangeTotalsAndKeepsItsBaseline() throws {
        var ctx = CodexAdapter.FileContext(from: nil), events: [UsageEvent] = [], readings: [RateLimitReading] = []
        for (i, v) in ["100", "-1", huge, "-9223372036854775808", "130"].enumerated() {
            let json = #"{"type":"event_msg","timestamp":"2026-12-01T00:00:0\#(i)Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(v),"cached_input_tokens":0,"output_tokens":0}}}}"#
            CodexAdapter.parseLine(try JSONDecoder().decode(CodexAdapter.CodexLine.self, from: Data(json.utf8)),
                                   ctx: &ctx, fileStem: "f", byteOffset: Int64(i), sourcePath: "/r",
                                   events: &events, readings: &readings)
        }
        XCTAssertEqual(events.map(\.tokens.input), [100, 30], "codex: 100, then 130 measured from the kept baseline")
    }

    func testRetentionOfZeroOrBelowKeepsRecentHistory() throws {
        for days in [0, -1, Int.min] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ret-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let ledger = UsageLedger(fileURL: dir.appendingPathComponent("ledger.jsonl"))
            let now = Date()
            _ = try ledger.append([
                UsageEvent(id: "hour", providerId: "codex", timestamp: now.addingTimeInterval(-3600), tokens: TokenBreakdown(input: 5), sourceKind: "t"),
                UsageEvent(id: "10d", providerId: "codex", timestamp: now.addingTimeInterval(-10 * 86400), tokens: TokenBreakdown(input: 5), sourceKind: "t"),
                UsageEvent(id: "200d", providerId: "codex", timestamp: now.addingTimeInterval(-200 * 86400), tokens: TokenBreakdown(input: 5), sourceKind: "t"),
            ])
            try ledger.deleteExpired(retentionDays: days, now: now)
            XCTAssertEqual(Set(ledger.allEvents.map(\.id)), ["hour", "10d"], "retentionDays \(days) is read as the default 92")
        }
        let now = Date()
        XCTAssertEqual(UsageLedger.retentionCutoff(retentionDays: 1, now: now), now.addingTimeInterval(-86400), "1 day is kept as is")
        XCTAssertEqual([0, -1, Int.min, 1, 400].map(UsageLedger.effectiveRetentionDays), [92, 92, 92, 1, 400],
                       "the report command reads retention the same way")
    }

    func testAntigravitySummaryClampsAHandEditedPercent() {
        let reset = Date().addingTimeInterval(3600)
        for (stored, shown) in [(1e20, "100% left"), (-1e20, "0% left"), (42.4, "42% left")] {
            let b = AntigravityQuotaBucket(id: "b", label: "L", windowMinutes: 300, usedPercent: 0,
                                           remainingPercent: stored, resetsAt: reset)
            let s = AntigravityQuotaDisplay.bucketSummary(b, fetchedAt: Date(), now: Date())
            XCTAssertTrue(s.hasPrefix(shown), "remainingPercent \(stored) → \(s)")
        }
    }
}
