import Darwin
import Foundation
@testable import UsageCore

/// T2-1 (Claude Code + Grok): same contract as `CodexListingCacheTests`. The cache skips re-walking an
/// unchanged tree, and every refresh ingests exactly what the uncached `JSONLScanner.listFiles` path does.
final class ClaudeGrokListingCacheTests: XCTestCase {
    private typealias Refresh = (ScanState) throws -> (AdapterRefreshResult, ScanState)

    private func cache(_ include: @escaping (URL) -> Bool) -> FileListingCache {
        FileListingCache(pathExtension: "jsonl", includeHiddenFiles: false, include: include, coarseMtimeWindow: 0)
    }

    /// A nil enumerator forces the cache onto its fallback: exactly the old `JSONLScanner.listFiles` call.
    private func scannerCache(_ include: @escaping (URL) -> Bool) -> FileListingCache {
        FileListingCache(pathExtension: "jsonl", includeHiddenFiles: false, include: include,
                         makeEnumerator: { _, _, _ in nil })
    }

    private func write(_ text: String, to url: URL, atomic: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text + "\n").data(using: .utf8)!.write(to: url, options: atomic ? .atomic : [])
    }

    private func append(_ line: String, to url: URL) throws {
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: (line + "\n").data(using: .utf8)!)
        try h.close()
    }

    // MARK: fixtures

    private func claudeLine(_ id: String, input: Int) -> String {
        #"{"type":"assistant","timestamp":"2026-12-18T00:00:01Z","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":\#(input),"output_tokens":5}}}"#
    }

    private func grokLine(session: String, ts: Int, total: Int, eventId: String) -> String {
        "{\"timestamp\":\(ts),\"method\":\"session/update\",\"params\":{\"sessionId\":\"\(session)\","
            + "\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"x\"}},"
            + "\"_meta\":{\"totalTokens\":\(total),\"eventId\":\"\(eventId)\"}}}"
    }

    private func claudeAdapter(_ roots: [URL], _ c: FileListingCache) -> ClaudeCodeAdapter {
        ClaudeCodeAdapter(roots: roots, statuslineFiles: [], planConfigFiles: [], listingCache: c)
    }

    private func grokAdapter(_ roots: [URL], _ c: FileListingCache) -> GrokCodeAdapter {
        GrokCodeAdapter(roots: roots, billingLogFiles: [], listingCache: c)
    }

    // MARK: quiet second refresh

    func testClaudeQuietSecondRefreshSkipsWalk() throws {
        let root = makeTempDir()
        try write(claudeLine("m1", input: 10), to: root.appendingPathComponent("-proj-a/s1.jsonl"))
        let c = cache { _ in true }
        let a = claudeAdapter([root], c)
        let (first, s1) = try a.refreshUsage(state: ScanState())
        XCTAssertEqual(first.events.count, 1)
        let (second, s2) = try a.refreshUsage(state: s1)
        XCTAssertTrue(second.events.isEmpty)
        XCTAssertEqual(s2.files, s1.files)
        XCTAssertEqual(c.fullWalks, 1, "unchanged tree: the second refresh must not re-walk")
    }

    func testGrokQuietSecondRefreshSkipsWalk() throws {
        let root = makeTempDir()
        let u = root.appendingPathComponent("%2Ftmp%2Fg/11111111-1111-1111-1111-111111111111/updates.jsonl")
        try write(grokLine(session: "11111111-1111-1111-1111-111111111111", ts: 1_766_000_000, total: 100, eventId: "e1"), to: u)
        try write("{}", to: u.deletingLastPathComponent().appendingPathComponent("events.jsonl"))
        let c = cache(GrokCodeAdapter.isUpdatesLog)
        let a = grokAdapter([root], c)
        let (_, s1) = try a.refreshUsage(state: ScanState())
        XCTAssertEqual(Array(s1.files.keys).map { URL(fileURLWithPath: $0).lastPathComponent }, ["updates.jsonl"],
                       "only updates.jsonl is tracked")
        let (second, s2) = try a.refreshUsage(state: s1)
        XCTAssertTrue(second.events.isEmpty)
        XCTAssertEqual(s2.files, s1.files)
        XCTAssertEqual(c.fullWalks, 1, "unchanged tree: the second refresh must not re-walk")
    }

    // MARK: parity with the uncached scanner

    private func assertParity(roots: [URL], include: @escaping (URL) -> Bool,
                              cached: Refresh, scanner: Refresh, cachedCache: FileListingCache,
                              scannerCache: FileListingCache,
                              steps: [(String, () throws -> Void)], file: StaticString = #filePath, line: UInt = #line) throws {
        var cs = ScanState(), ss = ScanState(), n = 0
        func listing(_ root: URL) -> [String] {
            JSONLScanner.listFiles(root: root, pathExtension: "jsonl").files
                .filter { include($0.url) }.map { "\($0.url.path)|\($0.size)" }.sorted()
        }
        for (label, mutate) in [("initial", {})] + steps {
            try mutate()
            let (cr, cn) = try cached(cs)
            let (sr, sn) = try scanner(ss)
            XCTAssertEqual(cr.events.sorted { $0.id < $1.id }, sr.events.sorted { $0.id < $1.id }, "\(label): same events")
            XCTAssertEqual(cr.completeness, sr.completeness, "\(label): same completeness")
            XCTAssertEqual(cn.files, sn.files, "\(label): same scan state")
            for root in roots {
                let got = cachedCache.lookup(root: root).files.map { "\($0.url.path)|\($0.size)" }.sorted()
                XCTAssertEqual(got, listing(root), "\(label): cached listing equals JSONLScanner (\(root.lastPathComponent))")
            }
            if n == 0 { XCTAssertFalse(cn.files.isEmpty, "control: the fixture was ingested") }
            cs = cn; ss = sn; n += 1
        }
        XCTAssertEqual(scannerCache.fullWalks, n * roots.count, "control: the scanner listed every time")
        XCTAssertTrue(cachedCache.fullWalks < scannerCache.fullWalks, "the cached adapter skipped walks")
    }

    func testClaudeRefreshSequenceMatchesScannerListing() throws {
        let base = makeTempDir()
        let r1 = base.appendingPathComponent("projects", isDirectory: true)
        let r2 = base.appendingPathComponent("config-projects", isDirectory: true)
        try FileManager.default.createDirectory(at: r2, withIntermediateDirectories: true)
        let s1 = r1.appendingPathComponent("-proj-a/s1.jsonl")
        try write(claudeLine("m1", input: 10), to: s1)
        try write("{}", to: r1.appendingPathComponent("-proj-a/notes.txt"))
        try write(claudeLine("dot", input: 1), to: r1.appendingPathComponent(".cache/x.jsonl"))
        let include: (URL) -> Bool = { _ in true }
        let cc = cache(include), sc = scannerCache(include)
        let cached = claudeAdapter([r1, r2], cc), scanner = claudeAdapter([r1, r2], sc)
        let sub = r1.appendingPathComponent("-proj-a/s1/subagents/agent-1.jsonl")
        let hidden = r1.appendingPathComponent("-proj-b/h.jsonl")
        defer { _ = chflags(hidden.path, 0) }
        try assertParity(roots: [r1, r2], include: include,
                         cached: cached.refreshUsage, scanner: scanner.refreshUsage,
                         cachedCache: cc, scannerCache: sc, steps: [
            ("quiet", {}),
            ("append", { try self.append(self.claudeLine("m2", input: 20), to: s1) }),
            ("new project dir", { try self.write(self.claudeLine("m3", input: 30), to: r1.appendingPathComponent("-proj-c/s3.jsonl")) }),
            ("nested subagent file", { try self.write(self.claudeLine("m4", input: 40), to: sub) }),
            ("move to second root", { try FileManager.default.moveItem(at: s1, to: r2.appendingPathComponent("s1.jsonl")) }),
            ("in-place replace", { try self.write(self.claudeLine("m5", input: 50), to: sub, atomic: true) }),
            ("UF_HIDDEN file", {
                try self.write(self.claudeLine("m6", input: 60), to: hidden)
                XCTAssertEqual(chflags(hidden.path, UInt32(UF_HIDDEN)), 0)
            }),
        ])
    }

    func testGrokRefreshSequenceMatchesScannerListing() throws {
        let root = makeTempDir()
        let sid = "22222222-2222-2222-2222-222222222222"
        let dir = root.appendingPathComponent("%2Ftmp%2Fg/\(sid)")
        let u = dir.appendingPathComponent("updates.jsonl")
        try write(grokLine(session: sid, ts: 1_766_000_000, total: 100, eventId: "e1"), to: u)
        try write("{}", to: dir.appendingPathComponent("events.jsonl"))
        let include = GrokCodeAdapter.isUpdatesLog
        let cc = cache(include), sc = scannerCache(include)
        let cached = grokAdapter([root], cc), scanner = grokAdapter([root], sc)
        let sid2 = "33333333-3333-3333-3333-333333333333"
        let u2 = root.appendingPathComponent("%2Ftmp%2Fh/\(sid2)/updates.jsonl")
        try assertParity(roots: [root], include: include,
                         cached: cached.refreshUsage, scanner: scanner.refreshUsage,
                         cachedCache: cc, scannerCache: sc, steps: [
            ("quiet", {}),
            ("append growth", { try self.append(self.grokLine(session: sid, ts: 1_766_000_060, total: 250, eventId: "e2"), to: u) }),
            ("lifecycle file grows", { try self.append("{}", to: dir.appendingPathComponent("events.jsonl")) }),
            ("new session", { try self.write(self.grokLine(session: sid2, ts: 1_766_000_100, total: 40, eventId: "f1"), to: u2) }),
            ("in-place replace", { try self.write(self.grokLine(session: sid2, ts: 1_766_000_200, total: 90, eventId: "f2"), to: u2, atomic: true) }),
        ])
    }
}
