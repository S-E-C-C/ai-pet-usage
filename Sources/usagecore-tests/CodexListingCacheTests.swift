import Darwin
import Foundation
@testable import UsageCore

/// T2-1 (Codex only): the adapter's listing cache must skip re-walking unchanged session trees and
/// must never change what the adapter ingests compared with a fresh listing.
final class CodexListingCacheTests: XCTestCase {
    private func cache(_ window: TimeInterval = 0) -> FileListingCache {
        FileListingCache(pathExtension: "jsonl", includeHiddenFiles: false,
                         include: CodexAdapter.isRolloutLog, coarseMtimeWindow: window)
    }

    private func tokenLine(input: Int, ago: TimeInterval) -> String {
        let t = ISO8601.format(Date().addingTimeInterval(-ago))
        return #"{"timestamp":"\#(t)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":0,"output_tokens":10,"total_tokens":\#(input + 10)}},"rate_limits":{"primary":{"used_percent":10.0,"window_minutes":300,"resets_at":1768475700},"secondary":null,"plan_type":"plus"}}}"#
    }

    private func writeRollout(in root: URL, day: String, name: String, input: Int) throws -> URL {
        let dir = root.appendingPathComponent(day, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meta = #"{"timestamp":"\#(ISO8601.format(Date().addingTimeInterval(-3600)))","type":"session_meta","payload":{"id":"\#(name)","cwd":"/tmp/codex-cache/proj"}}"#
        let url = dir.appendingPathComponent("rollout-2026-12-18T08-00-00-\(name).jsonl")
        try (meta + "\n" + tokenLine(input: input, ago: 3000) + "\n").data(using: .utf8)!.write(to: url)
        return url
    }

    private func append(_ line: String, to url: URL) throws {
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: (line + "\n").data(using: .utf8)!)
        try h.close()
    }

    func testQuietSecondRefreshSkipsWalkAndIngestsNothing() throws {
        let root = makeTempDir()
        _ = try writeRollout(in: root, day: "2026/12/18", name: "a", input: 100)
        let c = cache()
        let adapter = CodexAdapter(roots: [root], listingCache: c)
        let (first, state1) = try adapter.refreshUsage(state: ScanState())
        XCTAssertEqual(first.events.count, 1)
        XCTAssertEqual(c.fullWalks, 1)
        let (second, state2) = try adapter.refreshUsage(state: state1)
        XCTAssertTrue(second.events.isEmpty, "unchanged tree: nothing new to ingest")
        XCTAssertEqual(c.fullWalks, 1, "unchanged tree: the second refresh must not re-walk")
        XCTAssertEqual(state2.files, state1.files)
        XCTAssertEqual(second.completeness, first.completeness)
    }

    func testAppendIsIngestedWithoutRewalk() throws {
        let root = makeTempDir()
        let url = try writeRollout(in: root, day: "2026/12/18", name: "a", input: 100)
        let c = cache()
        let adapter = CodexAdapter(roots: [root], listingCache: c)
        let (_, state1) = try adapter.refreshUsage(state: ScanState())
        try append(tokenLine(input: 160, ago: 60), to: url)
        let (second, _) = try adapter.refreshUsage(state: state1)
        XCTAssertEqual(second.events.map { $0.tokens.input }, [60], "cumulative 100 → 160 yields one 60-token event")
        XCTAssertEqual(c.fullWalks, 1, "an append changes no directory, so the cached listing is reused with the live size")
    }

    func testNewSessionDayMissesAndIsIngested() throws {
        let root = makeTempDir()
        _ = try writeRollout(in: root, day: "2026/12/18", name: "a", input: 100)
        let c = cache()
        let adapter = CodexAdapter(roots: [root], listingCache: c)
        let (_, state1) = try adapter.refreshUsage(state: ScanState())
        _ = try writeRollout(in: root, day: "2026/12/19", name: "b", input: 50)
        let (second, _) = try adapter.refreshUsage(state: state1)
        XCTAssertEqual(second.events.map { $0.tokens.input }, [50])
        XCTAssertEqual(c.fullWalks, 2, "a new day directory must invalidate the cached listing")
    }

    /// The control is the uncached production path: a nil enumerator forces `FileListingCache` onto its
    /// fallback, which is exactly the old `JSONLScanner.listFiles(root:, pathExtension: "jsonl")` call.
    func testCachedRefreshSequenceMatchesScannerListing() throws {
        let base = makeTempDir()
        let sessions = base.appendingPathComponent("sessions", isDirectory: true)
        let archived = base.appendingPathComponent("archived_sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        let a = try writeRollout(in: sessions, day: "2026/12/18", name: "a", input: 100)
        // Decoys the scanner also drops: a non-rollout file and a dot directory.
        try Data("{}\n".utf8).write(to: sessions.appendingPathComponent("2026/12/18/notes.jsonl"))
        let dot = sessions.appendingPathComponent(".tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: dot, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: dot.appendingPathComponent("rollout-dot.jsonl"))

        let cachedCache = cache()
        let scannerCache = FileListingCache(pathExtension: "jsonl", includeHiddenFiles: false,
                                            include: CodexAdapter.isRolloutLog,
                                            makeEnumerator: { _, _, _ in nil })
        let roots = [sessions, archived]
        let cached = CodexAdapter(roots: roots, listingCache: cachedCache)
        let scanner = CodexAdapter(roots: roots, listingCache: scannerCache)
        func scannerListing(_ root: URL) -> [String] {
            JSONLScanner.listFiles(root: root, pathExtension: "jsonl").files
                .filter { CodexAdapter.isRolloutLog($0.url) }.map { "\($0.url.path)|\($0.size)" }.sorted()
        }
        var cs = ScanState(), ss = ScanState()
        var steps = 0
        func step(_ label: String) throws {
            let (cr, cn) = try cached.refreshUsage(state: cs)
            let (sr, sn) = try scanner.refreshUsage(state: ss)
            XCTAssertEqual(cr.events.sorted { $0.id < $1.id }, sr.events.sorted { $0.id < $1.id }, "\(label): same events")
            XCTAssertEqual(cr.completeness, sr.completeness, "\(label): same completeness")
            XCTAssertEqual(cn.files, sn.files, "\(label): same scan state")
            for root in roots {
                let listed = cachedCache.lookup(root: root).files.map { "\($0.url.path)|\($0.size)" }.sorted()
                XCTAssertEqual(listed, scannerListing(root), "\(label): cached listing equals JSONLScanner for \(root.lastPathComponent)")
            }
            cs = cn; ss = sn; steps += 1
        }
        try step("initial")
        XCTAssertFalse(cs.files.isEmpty, "control: something was ingested")
        try step("quiet")
        try append(tokenLine(input: 140, ago: 30), to: a)
        try step("append")
        let b = try writeRollout(in: sessions, day: "2026/12/19", name: "b", input: 70)
        try step("new day")
        try FileManager.default.moveItem(at: a, to: archived.appendingPathComponent(a.lastPathComponent))
        try step("archive move")
        let meta = #"{"timestamp":"\#(ISO8601.format(Date().addingTimeInterval(-3600)))","type":"session_meta","payload":{"id":"b2","cwd":"/tmp/codex-cache/proj"}}"#
        try (meta + "\n" + tokenLine(input: 90, ago: 20) + "\n").data(using: .utf8)!.write(to: b, options: .atomic)
        try step("in-place replace")
        let hidden = try writeRollout(in: sessions, day: "2026/12/19", name: "h", input: 30)
        XCTAssertEqual(chflags(hidden.path, UInt32(UF_HIDDEN)), 0)
        defer { _ = chflags(hidden.path, 0) }
        try step("UF_HIDDEN file")
        XCTAssertEqual(scannerCache.fullWalks, steps * roots.count, "control: the scanner listed every time")
        XCTAssertTrue(cachedCache.fullWalks < scannerCache.fullWalks, "the cached adapter skipped walks")
    }
}
