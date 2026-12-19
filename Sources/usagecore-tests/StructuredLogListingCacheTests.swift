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

    private func makeAdapter(_ root: URL, cache: FileListingCache = FileListingCache(pathExtension: "log", includeHiddenFiles: false, include: CursorIdeAdapter.isStructuredLog, coarseMtimeWindow: -1)) -> (CursorIdeAdapter, FileListingCache) {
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
        let cache = FileListingCache(pathExtension: "log", includeHiddenFiles: false, include: CursorIdeAdapter.isStructuredLog, coarseMtimeWindow: -1)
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
        let (_, defaultCache) = makeAdapter(freshRoot, cache: FileListingCache(pathExtension: "log", includeHiddenFiles: false, include: CursorIdeAdapter.isStructuredLog))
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

    func testListingFallbacksAndUnreadableWalks() throws {
        let root = makeTempDir(); _ = try tree(root)
        var successfulListings = 0
        let successful = FileListingCache(pathExtension: "log", includeHiddenFiles: false,
                                          include: CursorIdeAdapter.isStructuredLog,
                                          coarseMtimeWindow: -1) { root in
            successfulListings += 1
            return JSONLScanner.listFiles(root: root, pathExtension: "log")
        }
        _ = successful.lookup(root: root)
        XCTAssertEqual(successfulListings, 0)

        let hidden = root.appendingPathComponent("visible-hidden.log")
        try Data("hidden".utf8).write(to: hidden)
        XCTAssertEqual(chflags(hidden.path, UInt32(UF_HIDDEN)), 0)
        defer { _ = chflags(hidden.path, 0) }
        let sentinel = root.appendingPathComponent("sentinel.log")
        var fallbackListings = 0
        let fallback = FileListingCache(pathExtension: "log", includeHiddenFiles: false,
                                        include: { $0 == sentinel }, coarseMtimeWindow: -1) { _ in
            fallbackListings += 1
            return ([(url: sentinel, size: 123)], false)
        }
        let fallbackResult = fallback.lookup(root: root)
        XCTAssertEqual(fallbackListings, 1)
        XCTAssertEqual(fallbackResult.files.map { $0.url.path }, [sentinel.path])
        XCTAssertEqual(fallbackResult.files.map { $0.size }, [123])
        XCTAssertFalse(fallbackResult.complete)

        for includeHiddenFiles in [false, true] {
            let unreadableRoot = makeTempDir(); let fixture = try tree(unreadableRoot)
            chmod(fixture.dir.path, 0)
            defer { chmod(fixture.dir.path, 0o755) }
            var listings = 0
            let cache = FileListingCache(pathExtension: "log", includeHiddenFiles: includeHiddenFiles,
                                         include: CursorIdeAdapter.isStructuredLog) { _ in
                listings += 1
                return ([], true)
            }
            let actual = cache.lookup(root: unreadableRoot)
            let expected = JSONLScanner.listFiles(root: unreadableRoot, pathExtension: "log",
                                                  includeHiddenFiles: includeHiddenFiles)
                .files.filter { CursorIdeAdapter.isStructuredLog($0.url) }
            XCTAssertEqual(listings, 0)
            XCTAssertFalse(actual.complete)
            XCTAssertEqual(actual.files.map { $0.url.path }, expected.map { $0.url.path })
            XCTAssertEqual(actual.files.map { $0.size }, expected.map { $0.size })
            _ = cache.lookup(root: unreadableRoot)
            XCTAssertEqual(cache.fullWalks, 2)
        }
    }

    // Failure path 1: the root is not a real directory (a regular file, or a symlink to a directory, which lstat does not
    // follow). The cache must hand back the injected listing (include-filtered, `complete` passed through) and store nothing.
    func testNonDirectoryRootUsesListingFallbackAndNeverCaches() throws {
        let base = makeTempDir()
        let fileRoot = base.appendingPathComponent("not-a-dir.log")
        try Data("x".utf8).write(to: fileRoot)
        let realDir = makeTempDir(); _ = try tree(realDir)
        let linkRoot = base.appendingPathComponent("link-to-dir")
        try FileManager.default.createSymbolicLink(at: linkRoot, withDestinationURL: realDir)
        let sentinel = base.appendingPathComponent("sentinel.log")
        let other = base.appendingPathComponent("other.log")
        for root in [fileRoot, linkRoot] {
            for reported in [false, true] {
                var listings = 0, enumerators = 0
                let cache = FileListingCache(pathExtension: "log", includeHiddenFiles: false,
                                             include: { $0 == sentinel }, coarseMtimeWindow: -1,
                                             listing: { _ in
                                                 listings += 1
                                                 return ([(url: sentinel, size: 7), (url: other, size: 9)], reported)
                                             },
                                             makeEnumerator: { _, _, _ in enumerators += 1; return nil })
                let first = cache.lookup(root: root)
                XCTAssertEqual(first.files.map { $0.url.path }, [sentinel.path], "\(root.lastPathComponent)")
                XCTAssertEqual(first.files.map { $0.size }, [7])
                XCTAssertEqual(first.complete, reported, "complete passes through for \(root.lastPathComponent)")
                _ = cache.lookup(root: root)
                XCTAssertEqual(listings, 2, "second lookup must list again (nothing cached)")
                XCTAssertEqual(cache.fullWalks, 2)
                XCTAssertEqual(enumerators, 0, "a non-directory root never reaches the enumerator")
            }
        }
    }

    // Failure path 2: the root is a directory but the enumerator cannot be created. Same contract as the other fallbacks:
    // the injected listing's files (include-filtered) and its own `complete`, and nothing stored.
    func testEnumeratorFailureUsesListingFallbackAndNeverCaches() throws {
        let root = makeTempDir(); _ = try tree(root)
        let sentinel = root.appendingPathComponent("sentinel.log")
        let other = root.appendingPathComponent("other.log")
        for reported in [false, true] {
            var listings = 0, enumerators = 0
            let cache = FileListingCache(pathExtension: "log", includeHiddenFiles: false,
                                         include: { $0 == sentinel }, coarseMtimeWindow: -1,
                                         listing: { _ in
                                             listings += 1
                                             return ([(url: sentinel, size: 7), (url: other, size: 9)], reported)
                                         },
                                         makeEnumerator: { _, _, _ in enumerators += 1; return nil })
            let first = cache.lookup(root: root)
            XCTAssertEqual(enumerators, 1)
            XCTAssertEqual(listings, 1)
            XCTAssertEqual(first.files.map { $0.url.path }, [sentinel.path])
            XCTAssertEqual(first.files.map { $0.size }, [7])
            XCTAssertEqual(first.complete, reported, "complete passes through from the listing")
            _ = cache.lookup(root: root)
            XCTAssertEqual(listings, 2, "second lookup must list again (nothing cached)")
            XCTAssertEqual(enumerators, 2)
            XCTAssertEqual(cache.fullWalks, 2)
        }
    }

    func testFileCreatedDuringWalkIsNeverServedStale() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        let created = root.appendingPathComponent("S1/window1/exthost/anysphere.cursor-always-local/Cursor Structured Logs.new.log")
        var didCreate = false
        let cache = FileListingCache(pathExtension: "log", includeHiddenFiles: false,
                                     include: { url in
            if !didCreate {
                didCreate = true
                try? Data("new".utf8).write(to: created)
            }
            return CursorIdeAdapter.isStructuredLog(url)
        }, coarseMtimeWindow: -1)
        _ = cache.lookup(root: root)
        let second = cache.lookup(root: root)
        XCTAssertEqual(cache.fullWalks, 2)
        assertFresh(second.files, root, "file created during the first walk must appear")
        XCTAssertEqual(Set(second.files.map { $0.url.lastPathComponent }),
                       [created.lastPathComponent, fixture.log.lastPathComponent])
    }

    func testDerivedListingMatchesFreshListingInNonHiddenMode() throws {
        let root = makeTempDir(); let fixture = try tree(root)
        let nested = fixture.dir.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("nested".utf8).write(to: nested.appendingPathComponent("Cursor Structured Logs.n.log"))
        try Data("decoy".utf8).write(to: root.appendingPathComponent("decoy.txt"))
        try Data("plain".utf8).write(to: root.appendingPathComponent("x.log"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("dir-link"), withDestinationURL: nested)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("file-link.log"), withDestinationURL: fixture.log)
        let dot = root.appendingPathComponent(".dot/nested/Cursor Structured Logs.dot.log")
        try FileManager.default.createDirectory(at: dot.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("dot".utf8).write(to: dot)
        let cache = makeAdapter(root).1
        let actual = cache.lookup(root: root)
        let expected = JSONLScanner.listFiles(root: root, pathExtension: "log", includeHiddenFiles: false).files
            .filter { CursorIdeAdapter.isStructuredLog($0.url) }
        XCTAssertEqual(actual.files.map { $0.url.path }, expected.map { $0.url.path })
        XCTAssertEqual(actual.files.map { $0.size }, expected.map { $0.size })
        XCTAssertEqual(actual.complete, true)
        XCTAssertFalse(expected.isEmpty)
        let all = FileListingCache(pathExtension: "log", includeHiddenFiles: false, include: { _ in true }, coarseMtimeWindow: -1)
        let allActual = all.lookup(root: root)
        let allExpected = JSONLScanner.listFiles(root: root, pathExtension: "log", includeHiddenFiles: false)
        XCTAssertEqual(allActual.files.map { $0.url.path }, allExpected.files.map { $0.url.path })
        XCTAssertEqual(allActual.files.map { $0.size }, allExpected.files.map { $0.size })
        XCTAssertEqual(allActual.complete, allExpected.complete)
        XCTAssertTrue(allExpected.files.count >= 3)
    }
}
