import Darwin
import Foundation
@testable import UsageCore

final class StructuredLogListingCacheTests: XCTestCase {
    private func tree(_ root: URL, session: String = "S1") throws -> (dir: URL, log: URL) {
        let dir = root.appendingPathComponent("\(session)/window1/exthost/anysphere.cursor-always-local", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = dir.appendingPathComponent("Cursor Structured Logs.a.log")
        try Data("one".utf8).write(to: log)
        return (dir, log)
    }

    private func makeAdapter(_ root: URL, cache: StructuredLogListingCache = StructuredLogListingCache(coarseMtimeWindow: -1)) -> (CursorIdeAdapter, StructuredLogListingCache) {
        (CursorIdeAdapter(logRoots: [root], includeDefaultAgentHostLog: false, listingCache: cache), cache)
    }

    private func fresh(_ root: URL) -> [(String, Int64)] {
        JSONLScanner.listFiles(root: root, pathExtension: "log").files
            .filter { CursorIdeAdapter.isStructuredLog($0.url) }
            .map { ($0.url.path, $0.size) }
    }

    private func paths(_ files: [(url: URL, size: Int64)]) -> [(String, Int64)] {
        files.map { ($0.url.path, $0.size) }
    }

    private func assertFresh(_ actual: [(url: URL, size: Int64)], _ root: URL, _ message: String = "") {
        XCTAssertEqual(paths(actual).map { $0.0 }, fresh(root).map { $0.0 }, message)
        XCTAssertEqual(paths(actual).map { $0.1 }, fresh(root).map { $0.1 }, message)
    }

    func testFirstCallMissThenUnchangedHit() throws {
        let root = makeTempDir(); _ = try tree(root)
        let (adapter, cache) = makeAdapter(root)
        assertFresh(adapter.structuredLogFiles(under: root), root)
        XCTAssertEqual(cache.fullWalks, 1)
        assertFresh(adapter.structuredLogFiles(under: root), root)
        XCTAssertEqual(cache.fullWalks, 1)
    }

    func testFileGrowthAndTruncationAreHitsWithFreshSizes() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        let (adapter, cache) = makeAdapter(root)
        _ = adapter.structuredLogFiles(under: root)
        try Data("one-more".utf8).write(to: fixture.log)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 1)
        try Data().write(to: fixture.log)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 1)
    }

    func testDirectoryAndFileMutationsMiss() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        let (adapter, cache) = makeAdapter(root); _ = adapter.structuredLogFiles(under: root)
        let second = fixture.dir.appendingPathComponent("Cursor Structured Logs.b.log")
        try Data("two".utf8).write(to: second)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 2)
        try FileManager.default.removeItem(at: fixture.log)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 3)
        try FileManager.default.removeItem(at: fixture.dir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 4)
    }

    func testNamesReplacementHiddenAndNonLogChangesMatchFreshListing() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        let (adapter, cache) = makeAdapter(root); _ = adapter.structuredLogFiles(under: root)
        let renamed = fixture.dir.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: fixture.log, to: renamed)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 2)

        let hidden = root.appendingPathComponent(".h/anysphere.cursor-always-local/Cursor Structured Logs.h.log")
        try FileManager.default.createDirectory(at: hidden.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("hidden".utf8).write(to: hidden)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 3, "new dot-dir changes the root mtime: conservative miss")
        try Data("other".utf8).write(to: root.appendingPathComponent("S1/window1/exthost/noise.txt"))
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 4)
    }

    func testReplacementBySymlinkAndDirectoryCannotHit() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        let (adapter, cache) = makeAdapter(root); _ = adapter.structuredLogFiles(under: root)
        let target = root.appendingPathComponent("target.log"); try Data("target".utf8).write(to: target)
        try FileManager.default.removeItem(at: fixture.log)
        try FileManager.default.createSymbolicLink(at: fixture.log, withDestinationURL: target)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 2)
        try FileManager.default.removeItem(at: fixture.log)
        try FileManager.default.createDirectory(at: fixture.log, withIntermediateDirectories: false)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 3)
    }

    func testNewSessionTreeAndTwoRootsAreIndependent() throws {
        let rootA = makeTempDir(); let rootB = makeTempDir(); _ = try tree(rootA); _ = try tree(rootB)
        let cache = StructuredLogListingCache(coarseMtimeWindow: -1)
        let (a, _) = makeAdapter(rootA, cache: cache); let (b, _) = makeAdapter(rootB, cache: cache)
        _ = a.structuredLogFiles(under: rootA); _ = b.structuredLogFiles(under: rootB)
        _ = try tree(rootB, session: "S2")
        assertFresh(a.structuredLogFiles(under: rootA), rootA); XCTAssertEqual(cache.fullWalks, 2)
        assertFresh(b.structuredLogFiles(under: rootB), rootB); XCTAssertEqual(cache.fullWalks, 3)
    }

    func testRootDeletionAndDefaultWindowDoNotKeepEntries() throws {
        let root = makeTempDir(); _ = try tree(root)
        let (adapter, cache) = makeAdapter(root); _ = adapter.structuredLogFiles(under: root)
        try FileManager.default.removeItem(at: root)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 2)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); _ = try tree(root)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 3)

        let freshRoot = makeTempDir(); _ = try tree(freshRoot)
        let (_, defaultCache) = makeAdapter(freshRoot, cache: StructuredLogListingCache())
        let defaultAdapter = CursorIdeAdapter(logRoots: [freshRoot], includeDefaultAgentHostLog: false, listingCache: defaultCache)
        _ = defaultAdapter.structuredLogFiles(under: freshRoot); _ = defaultAdapter.structuredLogFiles(under: freshRoot)
        XCTAssertEqual(defaultCache.fullWalks, 2)
    }

    func testCtimeIdentityAndHiddenFlagChangesMiss() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        let (adapter, cache) = makeAdapter(root); _ = adapter.structuredLogFiles(under: root)
        chmod(fixture.dir.path, 0o111)
        defer { chmod(fixture.dir.path, 0o755) }
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 2)
        chmod(fixture.dir.path, 0o755)
        _ = adapter.structuredLogFiles(under: root)
        var values = URLResourceValues(); values.isHidden = true
        var target = fixture.log; try target.setResourceValues(values)
        assertFresh(adapter.structuredLogFiles(under: root), root); XCTAssertEqual(cache.fullWalks, 4)
    }

    func testPercentEscapedSiblingNamesUseFileSystemRepresentations() throws {
        let root = makeTempDir()
        let spaced = try tree(root, session: "S 1")
        let escaped = try tree(root, session: "S%201")
        try Data("spaced-session".utf8).write(to: spaced.log)
        try Data("e".utf8).write(to: escaped.log)
        let (adapter, cache) = makeAdapter(root)
        _ = adapter.structuredLogFiles(under: root)
        try Data("spaced-session-grew".utf8).write(to: spaced.log)
        assertFresh(adapter.structuredLogFiles(under: root), root, "hit sizes follow each file's own path")
        XCTAssertEqual(cache.fullWalks, 1)
    }

    func testFutureMtimeAndUnreadableDirectoryNeverCache() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: fixture.dir.path)
        let (futureAdapter, futureCache) = makeAdapter(root)
        _ = futureAdapter.structuredLogFiles(under: root); _ = futureAdapter.structuredLogFiles(under: root)
        XCTAssertEqual(futureCache.fullWalks, 2)

        let unreadableRoot = makeTempDir(); let unreadable = try tree(unreadableRoot)
        chmod(unreadable.dir.path, 0)
        defer { chmod(unreadable.dir.path, 0o755) }
        let (unreadableAdapter, unreadableCache) = makeAdapter(unreadableRoot)
        _ = unreadableAdapter.structuredLogFiles(under: unreadableRoot)
        _ = unreadableAdapter.structuredLogFiles(under: unreadableRoot)
        XCTAssertEqual(unreadableCache.fullWalks, 2)
    }

    func testExistingHiddenNonDotDirectoryNeverCaches() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        var values = URLResourceValues(); values.isHidden = true
        var target = fixture.dir; try target.setResourceValues(values)
        let (adapter, cache) = makeAdapter(root)
        assertFresh(adapter.structuredLogFiles(under: root), root)
        assertFresh(adapter.structuredLogFiles(under: root), root)
        XCTAssertEqual(cache.fullWalks, 2)
    }

    func testFileHiddenBetweenCaptureAndListingIsNeverCached() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        let cache = StructuredLogListingCache(coarseMtimeWindow: -1)
        let first = cache.lookup(root: root) { root in
            var values = URLResourceValues(); values.isHidden = true
            var target = fixture.log; try? target.setResourceValues(values)
            return JSONLScanner.listFiles(root: root, pathExtension: "log")
        }
        XCTAssertEqual(first.count, 0, "listing ran after the file was hidden")
        var values = URLResourceValues(); values.isHidden = false
        var target = fixture.log; try target.setResourceValues(values)
        let second = cache.lookup(root: root) { JSONLScanner.listFiles(root: $0, pathExtension: "log") }
        assertFresh(second, root, "un-hidden file must reappear")
        XCTAssertEqual(cache.fullWalks, 2, "inconsistent capture must not be cached")
    }
}
