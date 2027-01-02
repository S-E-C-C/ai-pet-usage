import Foundation
import SQLite3
@testable import UsageCore

/// Regressions found in the pre-merge review of #161.
final class ReviewFixTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Antigravity — a line that only mentions `input_tokens` must not reset the cumulative counter

    func testAgyLineWithoutCacheFieldKeepsBaseline() {
        var ctx = AgyAdapter.FileContext(from: nil), events: [UsageEvent] = [], errors = 0
        func feed(_ line: String, _ offset: Int64) {
            AgyAdapter.parseLine(Data(line.utf8), decoder: JSONDecoder(), conversationId: "c", byteOffset: offset,
                                 sourcePath: "/t", ctx: &ctx, events: &events, parseErrors: &errors)
        }
        feed(#"{"step_index":1,"created_at":"2026-12-01T00:00:00Z","input_tokens":1,"cache_read_tokens":50000}"#, 0)
        feed(#"{"step_index":2,"created_at":"2026-12-01T00:00:01Z","content":"grep input_tokens"}"#, 1)
        feed(#"{"step_index":3,"created_at":"2026-12-01T00:00:02Z","input_tokens":1,"cache_read_tokens":50100}"#, 2)
        // cache_read_tokens is that request's cached prefix, not a running total.
        // The delta behaviour expected [50_000, 100] then [50_000, 100, 0, 70] (50100 − 50000 = 100).
        // The same lines now report the counts they carry: 50000, 50100, 0, 70.
        XCTAssertEqual(events.map(\.tokens.cacheRead), [50_000, 50_100])
        XCTAssertEqual(errors, 0)
        feed(#"{"step_index":4,"created_at":"2026-12-01T00:00:03Z","input_tokens":1,"cache_read_tokens":0}"#, 3)
        feed(#"{"step_index":5,"created_at":"2026-12-01T00:00:04Z","input_tokens":1,"cache_read_tokens":70}"#, 4)
        XCTAssertEqual(events.map(\.tokens.cacheRead), [50_000, 50_100, 0, 70])
    }

    // MARK: Cursor — log rotation (`X.log` → `X.1.log`) neither repeats nor loses requests

    private func cursorLine(_ second: Int, input: Int) -> String {
        let ts = String(format: "2026-12-05 11:14:%02d.000", second)
        return ts + #" [info] {"message":"Setting token details for client token ring","metadata":{"modelName":"m","inputTokens":"\#(input)","outputTokens":"1","cacheReadTokens":"0","cacheWriteTokens":"0"}}"# + "\n"
    }

    func testCursorRotationKeepsEveryRequestOnce() throws {
        let root = makeTempDir()
        let dir = root.appendingPathComponent("S/anysphere.cursor-always-local", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let live = dir.appendingPathComponent("Cursor Structured Logs.w-a.log")
        let one = dir.appendingPathComponent("Cursor Structured Logs.w-a.1.log")
        let two = dir.appendingPathComponent("Cursor Structured Logs.w-a.2.log")
        let adapter = CursorIdeAdapter(logRoots: [root], includeDefaultAgentHostLog: false)
        var state = ScanState(), seen: [String: Int] = [:], projects = Set<String?>()
        let startup = #"2026-12-05 11:14:00.000 [info] {"message":"cursor_agent_exec.startup.workspace_paths","metadata":{"workspacePaths":"[\"/w/proj\"]"}}"# + "\n"
        func refresh() throws {
            let (result, next) = try adapter.refreshUsage(state: state)
            state = next
            projects.formUnion(result.events.map(\.projectName))
            for e in result.events { if seen[e.id] == nil { seen[e.id] = e.tokens.input } }
        }
        try Data((startup + cursorLine(1, input: 101) + cursorLine(2, input: 102)).utf8).write(to: live)
        try refresh()
        // Rotation 1: the new live file is already longer than the old one when it is first seen.
        try FileManager.default.moveItem(at: live, to: one)
        try Data((3...6).map { cursorLine($0, input: 100 + $0) }.joined().utf8).write(to: live)
        try refresh()
        XCTAssertEqual(seen.values.sorted(), [101, 102, 103, 104, 105, 106])
        // Rotation 2: `.1` becomes `.2`, and `.1` is now a different file.
        try FileManager.default.moveItem(at: one, to: two)
        try FileManager.default.moveItem(at: live, to: one)
        try Data(cursorLine(7, input: 107).utf8).write(to: live)
        try refresh()
        XCTAssertEqual(seen.values.sorted(), [101, 102, 103, 104, 105, 106, 107])
        let again = try adapter.refreshUsage(state: ScanState()).0.events
        XCTAssertEqual(Set(again.map(\.id)), Set(seen.keys), "a full re-read reproduces the same ids")
        XCTAssertEqual(projects, ["proj"], "the workspace is logged once, before the first rotation")
        XCTAssertEqual(Set(again.map(\.projectName)), ["proj"])
        // Rotation 3: the new live file has exactly the old one's size.
        try FileManager.default.moveItem(at: live, to: dir.appendingPathComponent("Cursor Structured Logs.w-a.0.log"))
        try Data(cursorLine(8, input: 108).utf8).write(to: live)
        try refresh()
        XCTAssertEqual(seen.values.sorted().last, 108)
        // Cursor deletes the oldest part (the only one with the workspace line), then rotates again.
        try FileManager.default.removeItem(at: two)
        try FileManager.default.moveItem(at: one, to: two)
        try FileManager.default.moveItem(at: live, to: one)
        try Data(cursorLine(9, input: 109).utf8).write(to: live)
        try refresh()
        XCTAssertEqual(seen.values.sorted().last, 109)
        XCTAssertEqual(projects, ["proj"], "the project survives losing the part that named it")
    }

    /// Cursor rotates after the inode is read and before the file is opened, so the scan reads another file.
    func testCursorRotationDuringScanLosesNothing() throws {
        let root = makeTempDir()
        let dir = root.appendingPathComponent("S/anysphere.cursor-always-local", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let live = dir.appendingPathComponent("Cursor Structured Logs.w-a.log")
        let host = root.appendingPathComponent("daemon.log")
        func hostLine(_ second: Int, input: Int) -> String {
            "2026-12-05T07:00:0\(second).000Z DEBUG Setting token details for client token ring meta={modelName: \"m\", inputTokens: \(input), outputTokens: 1}\n"
        }
        try Data((1...3).map { cursorLine($0, input: 100 + $0) }.joined().utf8).write(to: live)
        try Data((1...3).map { hostLine($0, input: 200 + $0) }.joined().utf8).write(to: host)
        let swapped = [live.lastPathComponent: cursorLine(4, input: 104), host.lastPathComponent: hostLine(4, input: 204) + hostLine(5, input: 205)]
        var adapter = CursorIdeAdapter(logRoots: [root], agentHostLogFile: host)
        var state = ScanState(), seen: [String: Int] = [:]
        func refresh() throws {
            let (result, next) = try adapter.refreshUsage(state: state)
            state = next
            for e in result.events { if seen[e.id] == nil { seen[e.id] = e.tokens.input } }
        }
        adapter.beforeScan = { url in
            guard let text = swapped[url.lastPathComponent] else { return }
            let old = url.deletingPathExtension().appendingPathExtension("1.log")
            guard !FileManager.default.fileExists(atPath: old.path) else { return }
            try? FileManager.default.moveItem(at: url, to: old)
            try? Data(text.utf8).write(to: url)
        }
        try refresh()
        try refresh()
        XCTAssertEqual(seen.values.filter { $0 < 200 }.sorted(), [101, 102, 103, 104], "both Cursor files are read in full")
        XCTAssertEqual(seen.values.filter { $0 > 200 }.sorted(), [204, 205], "the new daemon log is read once, from its start")
    }

    // MARK: Claude model-scoped — an ended window is not a live reading

    func testExpiredModelScopedLimitIsDropped() throws {
        let file = makeTempDir().appendingPathComponent("claude-statusline.json")
        let t = Int(now.timeIntervalSince1970)
        try Data("""
        {"captured_at":"2027-01-15T07:00:00Z","rate_limits":{"seven_day":{"used_percentage":4}},
         "model_scoped":[{"display_name":"Fable","used_percentage":97,"resets_at":\(t)},
                         {"display_name":"Live","used_percentage":5,"resets_at":\(t + 1)},
                         {"display_name":"NoReset","used_percentage":6}]}
        """.utf8).write(to: file)
        XCTAssertEqual(ClaudeCodeAdapter.readModelScopedLimits(from: [file], now: now).map(\.displayName), ["Live", "NoReset"])
    }

    // MARK: Grok — an ended billing period is not shown as current

    func testGrokEndedBillingPeriodIsUnknown() {
        func weekly(end: Date?) -> LimitWindowState {
            let q = GrokQuotaSnapshot(usedPercent: 97, periodStart: nil, periodEnd: end, planName: nil,
                                      fetchedAt: now.addingTimeInterval(-5 * 86400))
            let base = ProviderLimitState(providerId: "grok-code", fiveHour: LimitWindowState(windowMinutes: 300, confidence: .unknown),
                                          weekly: LimitWindowState(windowMinutes: 10080, confidence: .unknown))
            return GrokChromeDisplay.normalizeLimitState(base, officialQuota: q, now: now).weekly
        }
        XCTAssertNil(weekly(end: now).usedPercent)
        XCTAssertEqual(weekly(end: now.addingTimeInterval(1)).usedPercent, 97)
        XCTAssertEqual(weekly(end: nil).usedPercent, 97)
    }

    // MARK: Colab — absurd counts and a slow login shell

    func testColabHugeAssignmentCountIsBadReply() {
        for n in ["1e100", "9223372036854775808"] {
            let text = "Current balance: 1 compute units\nUsage rate: 0/hr\nActive assignments: \(n)\n"
            XCTAssertEqual(ColabCreditsEngine.parse(stdout: Data(text.utf8), now: now), .badReply)
        }
    }

    func testColabShellLookupIsBounded() throws {
        let dir = makeTempDir()
        func shell(_ name: String, _ body: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try Data("#!/bin/bash\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        XCTAssertEqual(ColabCreditsFetcher.whichViaLoginShell("colab", shell: try shell("ok", "echo /opt/x/colab"), timeout: 5)?.path,
                       "/opt/x/colab")
        let start = Date()
        XCTAssertNil(ColabCreditsFetcher.whichViaLoginShell("colab", shell: try shell("slow", "trap '' TERM; sleep 20.\(getpid()); echo /x"), timeout: 0.5))
        // Output larger than a pipe buffer must not deadlock; it is not a usable path.
        XCTAssertNil(ColabCreditsFetcher.whichViaLoginShell("colab", shell: try shell("noisy", "head -c 300000 /dev/zero | tr '\\0' x"), timeout: 5))
        XCTAssertTrue(Date().timeIntervalSince(start) < 8)
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-f", "sleep 20.\(getpid())"]
        pgrep.standardOutput = FileHandle.nullDevice
        try pgrep.run(); pgrep.waitUntilExit()
        XCTAssertEqual(pgrep.terminationStatus, 1, "the profile's own child is stopped too")
    }

    func testTimedOutHelperIsKilledWithDescendantIgnoringTerm() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        // The sleep inherits the ignored SIGTERM; bash itself goes back to the default and would exit on it.
        p.arguments = ["-c", "trap '' TERM; sleep 30 & trap - TERM; echo $!; wait"]
        let out = Pipe(); p.standardOutput = out
        try p.run()
        let line = String(data: out.fileHandleForReading.availableData, encoding: .utf8) ?? ""
        guard let child = pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            p.killTree()
            return XCTAssertTrue(false, "the helper printed no child pid")
        }
        XCTAssertEqual(kill(child, 0), 0, "the descendant is running")
        p.killTree()
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning || kill(child, 0) == 0, Date() < deadline { usleep(50_000) }
        XCTAssertFalse(p.isRunning)
        XCTAssertEqual(kill(child, 0), -1, "a descendant that ignores SIGTERM is stopped too")
        if kill(child, 0) == 0 { kill(child, SIGKILL) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) } else { XCTAssertEqual(p.terminationStatus, SIGKILL) }
    }

    func testKillTreeReachesDescendantAfterParentExited() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "trap '' TERM; sleep 30 >/dev/null & echo $!"]
        let out = Pipe(); p.standardOutput = out
        try p.run()
        let line = String(data: out.fileHandleForReading.availableData, encoding: .utf8) ?? ""
        p.waitUntilExit()
        guard let child = pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return XCTAssertTrue(false, "the helper printed no child pid")
        }
        XCTAssertEqual(kill(child, 0), 0, "the descendant outlives its parent")
        p.killTree()
        let deadline = Date().addingTimeInterval(5)
        while kill(child, 0) == 0, Date() < deadline { usleep(50_000) }
        XCTAssertEqual(kill(child, 0), -1)
        if kill(child, 0) == 0 { kill(child, SIGKILL) }
        Process().killTree()    // never launched: must not signal anything
    }

    // MARK: Cursor credentials — the database is copied only when it is locked

    func testCursorStateCopiedOnlyWhenLocked() throws {
        let db = makeTempDir().appendingPathComponent("state.vscdb").path
        func exec(_ h: OpaquePointer?, _ sql: String) { XCTAssertEqual(sqlite3_exec(h, sql, nil, nil, nil), SQLITE_OK) }
        var h: OpaquePointer?
        XCTAssertEqual(sqlite3_open(db, &h), SQLITE_OK)
        defer { sqlite3_close_v2(h) }
        exec(h, "CREATE TABLE ItemTable (key TEXT UNIQUE, value TEXT)")
        setenv("CURSOR_STATE_DB", db, 1)
        defer { unsetenv("CURSOR_STATE_DB") }
        var copies = 0
        func load() -> String? { CursorStateAuth.loadAccessToken(onCopy: { copies += 1 }) }
        XCTAssertNil(load())
        exec(h, "INSERT INTO ItemTable VALUES ('cursorAuth/accessToken','cursor-safe-storage:v1:YWJj')")
        XCTAssertNil(load())
        XCTAssertEqual(copies, 0, "signed out or encrypted: nothing to gain from a copy")
        exec(h, "UPDATE ItemTable SET value='eyJ-t'")
        exec(h, "BEGIN EXCLUSIVE")
        XCTAssertEqual(load(), "eyJ-t")
        XCTAssertEqual(copies, 1)
        exec(h, "COMMIT")
    }

    // MARK: Disclosure — an env override is a custom root, not a built-in label

    func testCursorAgentHostOverrideIsCustomRoot() {
        let custom = "/private/tmp/AcmeClient/daemon.log"
        setenv("CURSOR_AGENT_HOST_LOG", custom, 1)
        defer { unsetenv("CURSOR_AGENT_HOST_LOG") }
        let url = URL(fileURLWithPath: custom)
        XCTAssertEqual(RootDisclosure.classify(selectedRoot: url, candidates: [url], builtin: CursorIdeAdapter.builtinRoots()), .custom)
    }
}
