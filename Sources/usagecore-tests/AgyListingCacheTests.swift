import Darwin
import Foundation
@testable import UsageCore

final class AgyListingCacheTests: XCTestCase {
    private struct Fixture {
        let brain: URL
        let transcript: URL
    }

    private func fixture(_ name: String = "one", contents: String = "one") throws -> Fixture {
        let root = makeTempDir()
        let brain = root.appendingPathComponent("brain", isDirectory: true)
        let transcript = brain.appendingPathComponent("\(name)/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: transcript)
        let decoy = brain.appendingPathComponent("\(name)/.system_generated/logs/chunks/transcript/x.jsonl")
        try FileManager.default.createDirectory(at: decoy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("decoy".utf8).write(to: decoy)
        return Fixture(brain: brain, transcript: transcript)
    }

    private func cache(_ window: TimeInterval = 0) -> FileListingCache {
        FileListingCache(pathExtension: "jsonl", includeHiddenFiles: true,
                         include: AgyAdapter.isTranscriptLog, coarseMtimeWindow: window)
    }

    private func fresh(_ root: URL) -> [String] {
        JSONLScanner.listFiles(root: root, pathExtension: "jsonl", includeHiddenFiles: true).files
            .filter { AgyAdapter.isTranscriptLog($0.url) }
            .map { "\($0.url.path)|\($0.size)" }
    }

    private func paths(_ files: [(url: URL, size: Int64)]) -> [String] {
        files.map { "\($0.url.path)|\($0.size)" }
    }

    private func tokenLine(_ step: Int, input: Int) -> String {
        "{\"step_index\":\(step),\"source\":\"MODEL\",\"type\":\"PLANNER_RESPONSE\",\"status\":\"DONE\",\"created_at\":\"2026-11-10T08:53:14Z\",\"input_tokens\":\(input),\"cache_read_tokens\":0,\"output_tokens\":1,\"content\":\"synthetic\",\"model\":\"m\"}"
    }

    func testHitMatchesFreshListingAndKeepsWalkCount() throws {
        let f = try fixture()
        let c = cache()
        let first = c.lookup(root: f.brain)
        XCTAssertEqual(paths(first.files), fresh(f.brain))
        let second = c.lookup(root: f.brain)
        XCTAssertEqual(paths(second.files), fresh(f.brain))
        XCTAssertTrue(second.complete)
        XCTAssertEqual(c.fullWalks, 1)
    }

    func testAppendHitReturnsLiveSize() throws {
        let f = try fixture()
        let c = cache(); _ = c.lookup(root: f.brain)
        var data = try Data(contentsOf: f.transcript)
        data.append(contentsOf: Data("-more".utf8))
        try data.write(to: f.transcript)
        let result = c.lookup(root: f.brain)
        XCTAssertEqual(paths(result.files), fresh(f.brain))
        XCTAssertEqual(result.files[0].size, Int64(8))
        XCTAssertEqual(c.fullWalks, 1)
    }

    func testNewConversationAndDeletionMiss() throws {
        let f = try fixture(); let c = cache(); _ = c.lookup(root: f.brain)
        let second = f.brain.appendingPathComponent("two/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: second.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("two".utf8).write(to: second)
        XCTAssertEqual(c.lookup(root: f.brain).files.count, 2)
        XCTAssertEqual(c.fullWalks, 2)
        try FileManager.default.removeItem(at: f.transcript)
        XCTAssertEqual(c.lookup(root: f.brain).files.count, 1)
        XCTAssertEqual(c.fullWalks, 3)
    }

    func testReplacementRenameAndDeepAdditionMiss() throws {
        let f = try fixture(); let c = cache(); _ = c.lookup(root: f.brain)
        try FileManager.default.removeItem(at: f.transcript)
        try Data("replacement".utf8).write(to: f.transcript)
        _ = c.lookup(root: f.brain); XCTAssertEqual(c.fullWalks, 2)
        let moved = f.brain.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: f.brain.appendingPathComponent("one"), to: moved)
        _ = c.lookup(root: f.brain); XCTAssertEqual(c.fullWalks, 3)
        let deep = f.brain.appendingPathComponent("a/b/three/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: deep.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("deep".utf8).write(to: deep)
        let result = c.lookup(root: f.brain)
        XCTAssertTrue(result.files.contains { $0.url.resolvingSymlinksInPath().path == deep.resolvingSymlinksInPath().path })
        XCTAssertEqual(c.fullWalks, 4)
    }

    func testDotDirectoryAndHiddenFileAreCached() throws {
        let f = try fixture(); let hidden = f.brain.appendingPathComponent("hidden/.system_generated/logs/transcript.jsonl")
        try FileManager.default.createDirectory(at: hidden.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("hidden".utf8).write(to: hidden)
        XCTAssertEqual(chflags(hidden.path, UInt32(UF_HIDDEN)), 0)
        let c = cache(); let result = c.lookup(root: f.brain)
        XCTAssertTrue(result.files.contains { $0.url.resolvingSymlinksInPath().path == hidden.resolvingSymlinksInPath().path })
        _ = c.lookup(root: f.brain)
        XCTAssertEqual(c.fullWalks, 1)
        XCTAssertEqual(chflags(hidden.path, 0), 0)
    }

    func testDerivedListingMatchesFreshListingInHiddenMode() throws {
        let f = try fixture()
        let nested = f.brain.appendingPathComponent("nested/deep")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("nested".utf8).write(to: nested.appendingPathComponent("transcript.jsonl"))
        try Data("decoy".utf8).write(to: f.brain.appendingPathComponent("decoy.txt"))
        try FileManager.default.createDirectory(at: f.brain.appendingPathComponent("x.jsonl"), withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: f.brain.appendingPathComponent("x.log"), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: f.brain.appendingPathComponent("dir-link"), withDestinationURL: nested)
        try FileManager.default.createSymbolicLink(at: f.brain.appendingPathComponent("file-link.jsonl"), withDestinationURL: f.transcript)
        let cache = cache(-1)
        let actual = cache.lookup(root: f.brain)
        let expected = JSONLScanner.listFiles(root: f.brain, pathExtension: "jsonl", includeHiddenFiles: true).files
            .filter { AgyAdapter.isTranscriptLog($0.url) }
        XCTAssertEqual(actual.files.map { $0.url.path }, expected.map { $0.url.path })
        XCTAssertEqual(actual.files.map { $0.size }, expected.map { $0.size })
        XCTAssertEqual(actual.complete, true)
        XCTAssertFalse(expected.isEmpty)
        let all = FileListingCache(pathExtension: "jsonl", includeHiddenFiles: true, include: { _ in true }, coarseMtimeWindow: -1)
        let allActual = all.lookup(root: f.brain)
        let allExpected = JSONLScanner.listFiles(root: f.brain, pathExtension: "jsonl", includeHiddenFiles: true)
        XCTAssertEqual(allActual.files.map { $0.url.path }, allExpected.files.map { $0.url.path })
        XCTAssertEqual(allActual.files.map { $0.size }, allExpected.files.map { $0.size })
        XCTAssertEqual(allActual.complete, allExpected.complete)
        XCTAssertTrue(allExpected.files.count >= 3)
    }

    func testFreshDirectoryMetadataPreventsStore() throws {
        // Fixture metadata is ~0.6 s old against a 0.5 s window, so only the touched directory can block the store.
        let control = try fixture("control"); let stored = cache(0.5)
        let f = try fixture(); let c = cache(0.5)
        Thread.sleep(forTimeInterval: 0.6)
        _ = stored.lookup(root: control.brain); _ = stored.lookup(root: control.brain)
        XCTAssertEqual(stored.fullWalks, 1, "control: old metadata is stored")
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.transcript.deletingLastPathComponent().path)
        _ = c.lookup(root: f.brain); _ = c.lookup(root: f.brain)
        XCTAssertEqual(c.fullWalks, 2)
    }

    func testFreshCtimePreventsStoreDespiteOldMtime() throws {
        let control = try fixture("control"); let stored = cache(0.5)
        let f = try fixture(); let logs = f.transcript.deletingLastPathComponent()
        Thread.sleep(forTimeInterval: 0.6)
        _ = stored.lookup(root: control.brain); _ = stored.lookup(root: control.brain)
        XCTAssertEqual(stored.fullWalks, 1, "control: old metadata is stored")
        XCTAssertEqual(chmod(logs.path, 0o755), 0)   // ctime → now, mtime unchanged (still ~0.6 s old)
        let c = cache(0.5)
        _ = c.lookup(root: f.brain); _ = c.lookup(root: f.brain)
        XCTAssertEqual(c.fullWalks, 2)
    }

    func testUnreadableDirectoryIsIncompleteAndNotStored() throws {
        let f = try fixture(); let logs = f.transcript.deletingLastPathComponent()
        chmod(logs.path, 0)
        defer { chmod(logs.path, 0o755) }
        let c = cache()
        let first = c.lookup(root: f.brain)
        XCTAssertFalse(first.complete)
        _ = c.lookup(root: f.brain)
        XCTAssertEqual(c.fullWalks, 2)
        let adapter = AgyAdapter(brainRoots: [f.brain], conversationMetadataURLs: [], quotaFetcher: { nil }, listingCache: c)
        let (result, _) = try adapter.refreshUsage(state: ScanState())
        XCTAssertEqual(result.completeness, .incomplete("some sources unreadable or unparsable"))
    }

    func testMissingRootIsEmptyIncompleteAndNotStored() {
        let root = makeTempDir().appendingPathComponent("missing")
        let c = cache()
        let first = c.lookup(root: root)
        XCTAssertTrue(first.files.isEmpty)
        XCTAssertFalse(first.complete)
        _ = c.lookup(root: root)
        XCTAssertEqual(c.fullWalks, 2)
    }

    func testAgyCopiesShareCacheAndNewAdapterIsCold() throws {
        let f = try fixture(); let c = cache()
        let a = AgyAdapter(brainRoots: [f.brain], conversationMetadataURLs: [], quotaFetcher: { nil }, listingCache: c)
        let b = a
        _ = try a.refreshUsage(state: ScanState()); _ = try b.refreshUsage(state: ScanState())
        XCTAssertEqual(c.fullWalks, 1)
        let other = cache()
        let freshAdapter = AgyAdapter(brainRoots: [f.brain], conversationMetadataURLs: [], quotaFetcher: { nil }, listingCache: other)
        _ = try freshAdapter.refreshUsage(state: ScanState())
        XCTAssertEqual(other.fullWalks, 1)
    }

    func testRefreshSequenceMatchesFreshListingSequence() throws {
        let f = try fixture(contents: tokenLine(1, input: 10) + "\n")
        // The baseline never stores (cutoff = -inf), so every refresh lists the tree fresh.
        let cachedCache = cache(); let freshCache = cache(.infinity)
        let cached = AgyAdapter(brainRoots: [f.brain], conversationMetadataURLs: [], quotaFetcher: { nil }, listingCache: cachedCache)
        let fresh = AgyAdapter(brainRoots: [f.brain], conversationMetadataURLs: [], quotaFetcher: { nil }, listingCache: freshCache)
        let (cachedFirst, cachedState) = try cached.refreshUsage(state: ScanState())
        let (freshFirst, freshState) = try fresh.refreshUsage(state: ScanState())
        XCTAssertEqual(cachedFirst.events.map { $0.tokens.input }, freshFirst.events.map { $0.tokens.input })
        XCTAssertEqual(cachedFirst.events.map { $0.tokens.output }, freshFirst.events.map { $0.tokens.output })
        XCTAssertEqual(cachedFirst.events.map { $0.tokens.input }, [10])
        var data = try Data(contentsOf: f.transcript)
        data.append(contentsOf: Data((tokenLine(2, input: 20) + "\n").utf8))
        try data.write(to: f.transcript)
        let (cachedSecond, cachedFinal) = try cached.refreshUsage(state: cachedState)
        let (freshSecond, freshFinal) = try fresh.refreshUsage(state: freshState)
        XCTAssertEqual(cachedSecond.events.map { $0.tokens.input }, freshSecond.events.map { $0.tokens.input })
        XCTAssertEqual(cachedSecond.events.map { $0.tokens.output }, freshSecond.events.map { $0.tokens.output })
        XCTAssertEqual(cachedSecond.events.map { $0.tokens.input }, [20])
        XCTAssertEqual(cachedFinal.files.count, 1)
        XCTAssertEqual(Array(cachedFinal.files.keys), Array(freshFinal.files.keys))
        let key = cachedFinal.files.keys.first ?? ""
        XCTAssertTrue(key.hasSuffix("/brain/one/.system_generated/logs/transcript.jsonl"))
        XCTAssertEqual(cachedFinal.files[key]?.offset, freshFinal.files[key]?.offset)
        XCTAssertEqual(cachedFinal.files[key]?.size, freshFinal.files[key]?.size)
        XCTAssertEqual(cachedFinal.files[key]?.size, Int64(data.count))
        XCTAssertEqual(cachedCache.fullWalks, 1, "second cached refresh must be a hit")
        XCTAssertEqual(freshCache.fullWalks, 2, "baseline must list fresh both times")
    }
}
