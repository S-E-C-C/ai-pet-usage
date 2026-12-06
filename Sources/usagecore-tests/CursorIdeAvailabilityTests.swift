import Foundation
@testable import UsageCore

final class CursorIdeAvailabilityTests: XCTestCase {
    private func writeFile(_ url: URL) {
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data("x".utf8).write(to: url)
    }

    private func structuredURL(_ root: URL, _ name: String = "Cursor Structured Logs.log") -> URL {
        root.appendingPathComponent("logs/anysphere.cursor-always-local/\(name)")
    }

    private func listAnswer(_ root: URL, includeHiddenFiles: Bool, match: (URL) -> Bool) -> Bool {
        JSONLScanner.listFiles(root: root, pathExtension: "log", includeHiddenFiles: includeHiddenFiles)
            .files.contains { match($0.url) }
    }

    private func assertAvailability(_ actual: ProviderAvailability, available: Bool, detail: String,
                                     disclosure: RootDisclosure, _ message: String = "") {
        XCTAssertEqual(actual.available, available, message)
        XCTAssertEqual(actual.detail, detail, message)
        XCTAssertEqual(actual.disclosure, disclosure, message)
    }

    func testContainsFileBoundaryCases() {
        let missing = makeTempDir().appendingPathComponent("missing")
        XCTAssertFalse(JSONLScanner.containsFile(root: missing, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog))

        let empty = makeTempDir()
        XCTAssertFalse(JSONLScanner.containsFile(root: empty, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog))

        let hiddenRoot = makeTempDir()
        writeFile(hiddenRoot.appendingPathComponent(".x/anysphere.cursor-always-local/Cursor Structured Logs.log"))
        XCTAssertFalse(JSONLScanner.containsFile(root: hiddenRoot, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog))

        let directoryRoot = makeTempDir()
        try! FileManager.default.createDirectory(at: structuredURL(directoryRoot), withIntermediateDirectories: true)
        XCTAssertFalse(JSONLScanner.containsFile(root: directoryRoot, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog))

        let namesRoot = makeTempDir()
        writeFile(structuredURL(namesRoot, "Cursor Structured Logs.txt"))
        writeFile(namesRoot.appendingPathComponent("logs/not-structured/Cursor Structured Logs.log"))
        writeFile(namesRoot.appendingPathComponent("logs/anysphere.cursor-always-local/a.LOG"))
        writeFile(namesRoot.appendingPathComponent("logs/anysphere.cursor-always-local/.log"))
        XCTAssertFalse(JSONLScanner.containsFile(root: namesRoot, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog))

        let deepRoot = makeTempDir()
        writeFile(deepRoot.appendingPathComponent("first/non-match.log"))
        writeFile(structuredURL(deepRoot))
        XCTAssertTrue(JSONLScanner.containsFile(root: deepRoot, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog))

        let symlinkRoot = makeTempDir()
        let target = symlinkRoot.appendingPathComponent("target.log")
        writeFile(target)
        let link = structuredURL(symlinkRoot)
        try! FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let expected = listAnswer(symlinkRoot, includeHiddenFiles: false, match: CursorIdeAdapter.isStructuredLog)
        XCTAssertEqual(JSONLScanner.containsFile(root: symlinkRoot, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog), expected)
    }

    func testContainsFileEquivalentAcrossTreesAndHiddenModes() {
        let roots: [URL] = [
            makeTempDir(),
            makeTempDir(),
            makeTempDir(),
            makeTempDir(),
        ]
        writeFile(roots[0].appendingPathComponent("a.LOG"))
        writeFile(roots[0].appendingPathComponent(".log"))
        writeFile(roots[0].appendingPathComponent(".hidden/anysphere.cursor-always-local/Cursor Structured Logs.log"))
        writeFile(structuredURL(roots[1]))
        writeFile(roots[2].appendingPathComponent("plain.log"))
        let symlinkDir = roots[3].appendingPathComponent("linked")
        try! FileManager.default.createDirectory(at: symlinkDir, withIntermediateDirectories: true)
        writeFile(symlinkDir.appendingPathComponent("anysphere.cursor-always-local/Cursor Structured Logs.log"))
        let symlinkTarget = roots[3].appendingPathComponent("linked")
        let symlink = roots[3].appendingPathComponent("symlinked")
        try! FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: symlinkTarget)

        for root in roots {
            for includeHidden in [false, true] {
                for match in [CursorIdeAdapter.isStructuredLog, { _ in false }, { _ in true }] {
                    let expected = listAnswer(root, includeHiddenFiles: includeHidden, match: match)
                    let actual = JSONLScanner.containsFile(root: root, pathExtension: "log",
                                                           includeHiddenFiles: includeHidden, where: match)
                    XCTAssertEqual(actual, expected, "root=\(root.lastPathComponent) hidden=\(includeHidden)")
                }
            }
        }

        let rootFile = makeTempDir().appendingPathComponent("anysphere.cursor-always-local/Cursor Structured Logs.log")
        writeFile(rootFile)
        let expected = listAnswer(rootFile, includeHiddenFiles: false, match: CursorIdeAdapter.isStructuredLog)
        XCTAssertEqual(JSONLScanner.containsFile(root: rootFile, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog), expected)
    }

    func testDetectAvailabilityPreservesOldOutputs() {
        let structuredRoot = makeTempDir()
        writeFile(structuredURL(structuredRoot))
        let host = makeTempDir().appendingPathComponent("daemon.log")
        writeFile(host)
        let neither = makeTempDir()

        let structured = CursorIdeAdapter(logRoots: [structuredRoot], agentHostLogFile: nil, includeDefaultAgentHostLog: false)
            .detectAvailability()
        assertAvailability(structured, available: true, detail: "found structured Cursor logs", disclosure: .custom)

        let agent = CursorIdeAdapter(logRoots: [neither], agentHostLogFile: host)
            .detectAvailability()
        assertAvailability(agent, available: true, detail: "found Molten agent-host log", disclosure: .custom)

        let both = CursorIdeAdapter(logRoots: [structuredRoot], agentHostLogFile: host)
            .detectAvailability()
        assertAvailability(both, available: true, detail: "found structured Cursor logs and Molten agent-host log", disclosure: .custom)

        let noSource = CursorIdeAdapter(logRoots: [neither], agentHostLogFile: nil, includeDefaultAgentHostLog: false)
            .detectAvailability()
        assertAvailability(noSource, available: false, detail: "no Cursor structured logs or agent-host daemon log found", disclosure: .custom)

        let noRoots = CursorIdeAdapter(logRoots: [], agentHostLogFile: nil, includeDefaultAgentHostLog: false)
            .detectAvailability()
        assertAvailability(noRoots, available: false, detail: "Cursor logs directory not found",
                           disclosure: .builtin(label: "~/Library/Application Support/Cursor/logs"))

        let first = makeTempDir()
        let second = makeTempDir()
        writeFile(structuredURL(second))
        for hostURL in [URL?.none, host] {
            let result = CursorIdeAdapter(logRoots: [first, second], agentHostLogFile: hostURL,
                                          includeDefaultAgentHostLog: hostURL != nil).detectAvailability()
            let expectedDetail = hostURL == nil
                ? "found structured Cursor logs"
                : "found structured Cursor logs and Molten agent-host log"
            assertAvailability(result, available: true, detail: expectedDetail, disclosure: .custom)
        }

        let builtinAgentRoot = CursorIdeAdapter.builtinRoots().last!.url
        if FileManager.default.fileExists(atPath: builtinAgentRoot.path) {
            let withoutHost = CursorIdeAdapter(logRoots: [builtinAgentRoot, second],
                                                agentHostLogFile: nil,
                                                includeDefaultAgentHostLog: false).detectAvailability()
            assertAvailability(withoutHost, available: true, detail: "found structured Cursor logs",
                               disclosure: .builtin(label: "~/.grok/agent-host-daemon/daemon.log"))

            let withHost = CursorIdeAdapter(logRoots: [builtinAgentRoot, second], agentHostLogFile: host)
                .detectAvailability()
            assertAvailability(withHost, available: true,
                               detail: "found structured Cursor logs and Molten agent-host log",
                               disclosure: .builtin(label: "~/.grok/agent-host-daemon/daemon.log"))
        }
    }

    func testUnreadableSiblingDoesNotStopSearch() {
        let root = makeTempDir()
        writeFile(root.appendingPathComponent("readable/anysphere.cursor-always-local/Cursor Structured Logs.log"))
        let unreadable = root.appendingPathComponent("unreadable")
        try! FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
        try! FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unreadable.path) }
        XCTAssertEqual(JSONLScanner.containsFile(root: root, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog),
                       listAnswer(root, includeHiddenFiles: false, match: CursorIdeAdapter.isStructuredLog))
        XCTAssertTrue(JSONLScanner.containsFile(root: root, pathExtension: "log", where: CursorIdeAdapter.isStructuredLog))
    }
}
