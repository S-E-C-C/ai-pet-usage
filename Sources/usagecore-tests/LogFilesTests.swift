import Darwin
import Foundation
@testable import UsageCore

/// Which files `LogFiles` finds, and which of them each provider reads.
final class LogFilesTests: XCTestCase {
    @discardableResult
    private func write(_ text: String, _ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Paths below `root`, sorted, with sizes.
    private func names(_ root: URL, _ ext: String = "jsonl", hidden: Bool = false) -> [String] {
        LogFiles.list(root: root, pathExtension: ext, includeHidden: hidden).map { file in
            XCTAssertTrue(file.url.path.hasPrefix(root.path + "/"), "paths start with the given root: \(file.url.path)")
            return "\(file.url.path.dropFirst(root.path.count + 1)):\(file.size)"
        }.sorted()
    }

    func testHiddenNamesAndFinderHiddenItems() throws {
        let root = makeTempDir()
        try write("1", root.appendingPathComponent("plain.jsonl"))
        try write("22", root.appendingPathComponent(".dot.jsonl"))
        try write("333", root.appendingPathComponent(".dir/inside.jsonl"))
        let flagged = try write("4444", root.appendingPathComponent("flagged.jsonl"))
        let folder = try write("55555", root.appendingPathComponent("folder/inside.jsonl")).deletingLastPathComponent()
        XCTAssertEqual(chflags(flagged.path, UInt32(UF_HIDDEN)), 0)
        XCTAssertEqual(chflags(folder.path, UInt32(UF_HIDDEN)), 0)
        XCTAssertEqual(names(root), ["plain.jsonl:1"])
        XCTAssertEqual(names(root, hidden: true),
                       [".dir/inside.jsonl:3", ".dot.jsonl:2", "flagged.jsonl:4", "folder/inside.jsonl:5", "plain.jsonl:1"])
        // A hidden root was named on purpose (`~/.codex/sessions`).
        let dotRoot = makeTempDir().appendingPathComponent(".sessions")
        try write("1", dotRoot.appendingPathComponent("a.jsonl"))
        XCTAssertEqual(chflags(dotRoot.path, UInt32(UF_HIDDEN)), 0)
        XCTAssertEqual(names(dotRoot), ["a.jsonl:1"])
    }

    func testLinksInsideAreNotFollowedButALinkedRootIs() throws {
        let base = makeTempDir()
        let root = base.appendingPathComponent("root"), outside = base.appendingPathComponent("outside")
        try write("1", root.appendingPathComponent("sub/a.jsonl"))
        try write("22", outside.appendingPathComponent("b.jsonl"))
        let fm = FileManager.default
        try fm.createSymbolicLink(at: root.appendingPathComponent("file-link.jsonl"), withDestinationURL: outside.appendingPathComponent("b.jsonl"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("folder-link"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        try fm.createSymbolicLink(at: root.appendingPathComponent("broken.jsonl"), withDestinationURL: base.appendingPathComponent("gone"))
        XCTAssertEqual(names(root), ["sub/a.jsonl:1"])
        let linkedRoot = base.appendingPathComponent("linked-root")
        try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
        XCTAssertEqual(names(linkedRoot), ["sub/a.jsonl:1"])
        XCTAssertTrue(LogFiles.contains(root: linkedRoot, pathExtension: "jsonl") { _ in true })
    }

    func testUnreadableSubfolderIsSkippedAndTheRestIsFound() throws {
        let root = makeTempDir()
        try write("1", root.appendingPathComponent("a/one.jsonl"))
        let locked = try write("22", root.appendingPathComponent("m/two.jsonl")).deletingLastPathComponent()
        try write("333", root.appendingPathComponent("z/three.jsonl"))
        XCTAssertEqual(chmod(locked.path, 0), 0)
        defer { chmod(locked.path, 0o755) }
        guard (try? FileManager.default.contentsOfDirectory(atPath: locked.path)) == nil else { return }   // running as root
        XCTAssertEqual(names(root), ["a/one.jsonl:1", "z/three.jsonl:3"])
    }

    func testFolderNamedLikeALog() throws {
        let root = makeTempDir()
        try write("1", root.appendingPathComponent("x.jsonl/inner.jsonl"))
        try write("22", root.appendingPathComponent("y.jsonl/notes.txt"))
        XCTAssertEqual(names(root), ["x.jsonl/inner.jsonl:1"])
    }

    func testUnusualNames() throws {
        let root = makeTempDir()
        let wanted = ["with space.jsonl", "S%201.jsonl", "日本語 é😀.jsonl", "new\nline.jsonl", "two.dots.jsonl", "-dash.jsonl"]
        for name in wanted { try write("1", root.appendingPathComponent("d ü/\(name)")) }
        for name in ["a.JSONL", "jsonl", "a.jsonl.bak", "ajsonl", ".jsonl"] { try write("1", root.appendingPathComponent(name)) }
        XCTAssertEqual(names(root), wanted.map { "d ü/\($0):1" }.sorted())
        XCTAssertEqual(names(root, hidden: true), wanted.map { "d ü/\($0):1" }.sorted(), "`.jsonl` is a name without extension")
        for file in LogFiles.list(root: root, pathExtension: "jsonl") {
            XCTAssertEqual(try Data(contentsOf: file.url), Data("1".utf8), "the URL opens the file")
        }
    }

    func testMissingEmptyAndFileRoots() throws {
        let base = makeTempDir()
        XCTAssertEqual(names(base.appendingPathComponent("missing")), [])
        XCTAssertFalse(LogFiles.contains(root: base.appendingPathComponent("missing"), pathExtension: "jsonl") { _ in true })
        XCTAssertEqual(names(base), [])
        let file = try write("1", base.appendingPathComponent("file.jsonl"))
        XCTAssertEqual(LogFiles.list(root: file, pathExtension: "jsonl").count, 0)
    }

    func testContainsStopsAtTheFirstMatch() throws {
        let root = makeTempDir()
        for i in 0..<20 { try write("1", root.appendingPathComponent("d\(i)/f.jsonl")) }
        var asked = 0
        XCTAssertTrue(LogFiles.contains(root: root, pathExtension: "jsonl") { _ in asked += 1; return asked == 3 })
        XCTAssertEqual(asked, 3)
        asked = 0
        XCTAssertFalse(LogFiles.contains(root: root, pathExtension: "jsonl") { _ in asked += 1; return false })
        XCTAssertEqual(asked, 20)
    }

    // MARK: - what each provider reads

    private typealias Refresh = (ScanState) throws -> (AdapterRefreshResult, ScanState)

    /// Runs the steps with one continuing scan state and checks the input tokens of the new events after each.
    private func check(_ refresh: Refresh, _ steps: [(label: String, change: () throws -> Void, input: [Int])]) throws -> ScanState {
        var state = ScanState()
        for step in steps {
            try step.change()
            let (result, next) = try refresh(state)
            XCTAssertEqual(result.events.map(\.tokens.input).sorted(), step.input, step.label)
            XCTAssertEqual(result.parseErrors, 0, step.label)
            state = next
        }
        return state
    }

    private func append(_ text: String, _ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func claude(_ id: String, _ input: Int) -> String {
        #"{"type":"assistant","timestamp":"2026-12-18T00:00:01Z","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":\#(input),"output_tokens":5}}}"# + "\n"
    }

    func testClaudeReadsNewMovedNestedButNotHiddenLogs() throws {
        let base = makeTempDir()
        let first = base.appendingPathComponent("projects"), second = base.appendingPathComponent("config-projects")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let log = try write(claude("m1", 10), first.appendingPathComponent("-proj-a/s1.jsonl"))
        try write("{}", first.appendingPathComponent("-proj-a/notes.txt"))
        try write(claude("dot", 1), first.appendingPathComponent(".cache/x.jsonl"))
        let nested = first.appendingPathComponent("-proj-a/s1/subagents/agent-1.jsonl")
        let adapter = ClaudeCodeAdapter(roots: [first, second], statuslineFiles: [], planConfigFiles: [])
        let state = try check(adapter.refreshUsage, [
            ("first", {}, [10]),
            ("quiet", {}, []),
            ("append", { try self.append(self.claude("m2", 20), log) }, [20]),
            ("new project", { try self.write(self.claude("m3", 30), first.appendingPathComponent("-proj-c/s3.jsonl")) }, [30]),
            ("nested", { try self.write(self.claude("m4", 40), nested) }, [40]),
            // Read again from its new place: same ids, so the ledger adds nothing.
            ("moved to the second root", { try FileManager.default.moveItem(at: log, to: second.appendingPathComponent("s1.jsonl")) }, [10, 20]),
            ("Finder-hidden", {
                let hidden = try self.write(self.claude("m6", 60), first.appendingPathComponent("-proj-b/h.jsonl"))
                XCTAssertEqual(chflags(hidden.path, UInt32(UF_HIDDEN)), 0)
            }, []),
        ])
        XCTAssertFalse(state.files.keys.contains { $0.contains(".cache") || $0.contains("-proj-b") })
    }

    private func codex(_ session: String, _ totals: [Int]) -> String {
        #"{"timestamp":"2026-12-18T08:00:00Z","type":"session_meta","payload":{"id":"\#(session)","cwd":"/tmp/proj"}}"# + "\n"
            + totals.map(codexTokens).joined()
    }
    private func codexTokens(_ total: Int) -> String {
        #"{"timestamp":"2026-12-18T08:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(total),"cached_input_tokens":0,"output_tokens":10,"total_tokens":\#(total + 10)}}}}"# + "\n"
    }

    func testCodexReadsRolloutsOfBothFoldersOnly() throws {
        let base = makeTempDir()
        let sessions = base.appendingPathComponent("sessions"), archived = base.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        let a = try write(codex("a", [100]), sessions.appendingPathComponent("2026/12/18/rollout-a.jsonl"))
        try write(codexTokens(7), sessions.appendingPathComponent("2026/12/18/notes.jsonl"))
        try write(codexTokens(8), sessions.appendingPathComponent(".tmp/rollout-dot.jsonl"))
        let adapter = CodexAdapter(roots: [sessions, archived])
        let ledger = UsageLedger(fileURL: nil)
        var state = ScanState()
        func refresh() throws -> [Int] {
            let (result, next) = try adapter.refreshUsage(state: state)
            state = next
            ledger.add(result.events)
            return result.events.map(\.tokens.input).sorted()
        }
        XCTAssertEqual(try refresh(), [100])
        XCTAssertEqual(try refresh(), [])
        try append(codexTokens(160), a)
        XCTAssertEqual(try refresh(), [60], "totals are cumulative")
        try write(codex("b", [50]), sessions.appendingPathComponent("2026/12/19/rollout-b.jsonl"))
        XCTAssertEqual(try refresh(), [50])
        try FileManager.default.moveItem(at: a, to: archived.appendingPathComponent(a.lastPathComponent))
        XCTAssertEqual(try refresh(), [60, 100], "an archived session is read again…")
        XCTAssertEqual(ledger.allEvents.map(\.tokens.input).reduce(0, +), 210, "…and counted once")
    }

    func testGrokReadsOnlyUpdatesLogs() throws {
        let root = makeTempDir()
        func line(_ session: String, _ total: Int, _ id: String) -> String {
            #"{"timestamp":1766000000,"method":"session/update","params":{"sessionId":"\#(session)","update":{"sessionUpdate":"agent_message_chunk"},"_meta":{"totalTokens":\#(total),"eventId":"\#(id)"}}}"# + "\n"
        }
        let log = try write(line("s1", 100, "e1"), root.appendingPathComponent("%2Ftmp%2Fg/s1/updates.jsonl"))
        let lifecycle = try write(line("s1", 900, "x"), root.appendingPathComponent("%2Ftmp%2Fg/s1/events.jsonl"))
        let state = try check(GrokCodeAdapter(roots: [root], billingLogFiles: []).refreshUsage, [
            ("first", {}, [100]),
            ("growth", { try self.append(line("s1", 250, "e2"), log) }, [150]),
            ("lifecycle file", { try self.append("{}\n", lifecycle) }, []),
            ("new session", { try self.write(line("s2", 40, "f1"), root.appendingPathComponent("%2Ftmp%2Fh/s2/updates.jsonl")) }, [40]),
        ])
        XCTAssertEqual(state.files.count, 2)
    }

    func testAntigravityReadsTranscriptsInHiddenFolders() throws {
        let brain = makeTempDir().appendingPathComponent("brain")
        func line(_ step: Int, _ input: Int) -> String {
            #"{"step_index":\#(step),"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-10T08:53:14Z","input_tokens":\#(input),"cache_read_tokens":0,"output_tokens":1,"model":"m"}"# + "\n"
        }
        let log = try write(line(1, 10), brain.appendingPathComponent("one/.system_generated/logs/transcript.jsonl"))
        try write(line(2, 99), brain.appendingPathComponent("one/.system_generated/logs/chunks/transcript/x.jsonl"))
        try write(line(3, 98), brain.appendingPathComponent("one/transcript.jsonl"))
        let adapter = AgyAdapter(brainRoots: [brain], conversationMetadataURLs: [], quotaFetcher: { nil })
        let state = try check(adapter.refreshUsage, [
            ("first", {}, [10]),
            ("append", { try self.append(line(4, 20), log) }, [20]),
            ("Finder-hidden transcript", {
                let hidden = try self.write(line(1, 30), brain.appendingPathComponent("two/.system_generated/logs/transcript.jsonl"))
                XCTAssertEqual(chflags(hidden.path, UInt32(UF_HIDDEN)), 0)
            }, [30]),
        ])
        XCTAssertEqual(state.files.count, 2)
    }

    func testCursorListsStructuredLogsOnly() throws {
        let root = makeTempDir()
        func log(_ session: String, _ name: String = "Cursor Structured Logs.a.log") -> URL {
            root.appendingPathComponent("\(session)/window1/exthost/anysphere.cursor-always-local/\(name)")
        }
        try write("one", log("S 1"))
        try write("e", log("S%201"))
        try write("x", log("S 1", "other.log"))
        try write("x", root.appendingPathComponent("S 1/window1/exthost/Cursor Structured Logs.b.log"))
        try write("x", log(".hidden"))
        try write("x", log("S 1", "renamed.txt"))
        try FileManager.default.createSymbolicLink(at: log("S 1", "Cursor Structured Logs.link.log"), withDestinationURL: log("S%201"))
        try FileManager.default.createDirectory(at: log("S 1", "Cursor Structured Logs.dir.log"), withIntermediateDirectories: false)
        let adapter = CursorIdeAdapter(logRoots: [root], includeDefaultAgentHostLog: false)
        func found() -> [String] { adapter.structuredLogFiles(under: root).map { "\($0.url.path.dropFirst(root.path.count + 1).prefix { $0 != "/" }):\($0.size)" }.sorted() }
        XCTAssertEqual(found(), ["S 1:3", "S%201:1"])
        try write("grown", log("S 1"))
        XCTAssertEqual(found(), ["S 1:5", "S%201:1"])
    }
}
