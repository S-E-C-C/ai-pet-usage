import Foundation
@testable import UsageCore

// Codex helper 的異常不得外溢:helper 的任何輸出或退出時機,只能讓**這一次**抓取失敗,不能終止呼叫它的行程。
// 失敗訊號:行程真的被終止時,整個 runner 會以 signal 結束(SIGPIPE / SIGABRT),而且沒有終端標記。
// 假 helper 全是測試自己寫的 /bin/sh 腳本;需要停住時一律 `exec sleep`,被終止的就是 helper 本身,不留子孫行程。
// SIGPIPE 案例沿用 firaen22 在 PR #167(7132ee8)的測試構想:讀取端已關閉的 pipe,以及一啟動就退出的 helper。

final class CodexHelperContainmentTests: XCTestCase {
    private typealias Limits = CodexAppServerLimits

    // MARK: - helpers

    /// 寫出一個假 helper。`$0` 是腳本自己的路徑,腳本用它在旁邊留下紀錄(`.pid`、`.in`)或讀取回覆(`.reply`)。
    private func makeHelper(_ body: String, reply: String? = nil) throws -> URL {
        let url = makeTempDir().appendingPathComponent("helper")
        if let reply { try Data(reply.utf8).write(to: URL(fileURLWithPath: url.path + ".reply")) }
        try Data("#!/bin/sh\necho $$ > \"$0.pid\"\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// 等到 id 2 的請求才輸出 `reply` 的 helper。`after`:輸出之後做什麼(預設直接退出 → 我方讀到 EOF)。
    private func makeReplyingHelper(_ reply: String, after: String = "exit 0") throws -> URL {
        try makeHelper("""
        while IFS= read -r line; do
          case "$line" in *'"id":2'*) cat "$0.reply"; \(after);; esac
        done
        """, reply: reply)
    }

    private func fetch(_ transport: Limits.ProcessTransport, timeout: TimeInterval = 10) -> Result<Data, Limits.TransportError> {
        do { return .success(try transport.fetchRateLimitsResult(timeout: timeout)) }
        catch let error as Limits.TransportError { return .failure(error) }
        catch { XCTAssertTrue(false, "unexpected error type: \(error)"); return .failure(.launchFailed) }
    }

    private func fetch(reply line: String, after: String = "exit 0") throws -> Result<Data, Limits.TransportError> {
        fetch(Limits.ProcessTransport(binary: try makeReplyingHelper(line + "\n", after: after)))
    }

    /// 抓取返回之後,helper 行程必須已經結束並回收。
    private func assertHelperGone(_ helper: URL, _ message: String, line: UInt = #line) throws {
        let text = try String(contentsOfFile: helper.path + ".pid", encoding: .utf8)
        let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        XCTAssertGreaterThan(pid, 0, "helper pid recorded — \(message)", line: line)
        let alive = pid > 0 && kill(pid, 0) == 0
        XCTAssertFalse(alive, "helper must be reaped before the fetch returns — \(message)", line: line)
    }

    /// SIGPIPE 明確設為預設動作(終止行程),結束後還原。不論 runner 從外面繼承了什麼設定,沒有防護的寫入都一定會
    /// 終止 runner,所以下面的案例不會因為環境恰好忽略 SIGPIPE 而空過。
    private func withDefaultSIGPIPE<T>(_ body: () throws -> T) rethrows -> T {
        let previous = signal(SIGPIPE, SIG_DFL)
        defer { signal(SIGPIPE, previous) }
        return try body()
    }

    private func parsed(_ json: String) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]) ?? [:]
    }

    private func nested(_ core: String, depth: Int) -> String {
        String(repeating: "[", count: depth) + core + String(repeating: "]", count: depth)
    }

    private func openDescriptorCount() -> Int {
        (0..<4096).reduce(0) { $0 + (fcntl(Int32($1), F_GETFD) == -1 ? 0 : 1) }
    }

    /// 超過 pipe 容量的 clientName:第一行寫不完,寫入會停在 kernel,直到 helper 讀取、退出或關閉 stdin。
    /// 於是「寫入時讀取端已消失」每次必然發生,不靠時序。
    private let oversizedName = String(repeating: "x", count: 256 * 1024)

    // MARK: - 正常 helper:握手、結果 bytes、收尾都不變

    func testHealthyHelperHandshakeResultAndTeardown() throws {
        let helper = try makeHelper("""
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> "$0.in"
          case "$line" in *'"id":2'*) cat "$0.reply"; exec cat > /dev/null;; esac
        done
        """, reply: """
        {"id":1,"result":{}}
        {"method":"some/notification","params":{}}
        this line is not JSON
        {"jsonrpc":"2.0","id":2,"result":{"rateLimits":{"planType":"plus"}}}

        """)
        let transport = Limits.ProcessTransport(binary: helper, clientName: "ai-\"pet\"", clientVersion: "1.2.3")
        XCTAssertEqual(fetch(transport), .success(Data(#"{"rateLimits":{"planType":"plus"}}"#.utf8)))
        let sent = try String(contentsOfFile: helper.path + ".in", encoding: .utf8)
        XCTAssertEqual(sent, #"""
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"ai-\"pet\"","version":"1.2.3"}}}
        {"jsonrpc":"2.0","method":"initialized"}
        {"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":{}}

        """#, "the three handshake lines, byte for byte")
        try assertHelperGone(helper, "healthy")
        for _ in 0..<10 {
            XCTAssertEqual(try fetch(reply: #"{"id":2,"result":{"rateLimits":{}}}"#), .success(Data(#"{"rateLimits":{}}"#.utf8)))
        }
    }

    // MARK: - 退出時機:stdin 的讀取端先消失

    func testStdinPipeReportsErrorAfterReaderIsGone() throws {
        try withDefaultSIGPIPE {
            let pipe = try Limits.ProcessTransport(binary: URL(fileURLWithPath: "/nonexistent")).makeStdinPipe()
            try pipe.fileHandleForReading.close()
            var threw = false
            do { try pipe.fileHandleForWriting.write(contentsOf: Data("x\n".utf8)) } catch { threw = true }
            XCTAssertTrue(threw, "a write with no reader must surface as an error, not as SIGPIPE")
        }
    }

    func testHelperThatStopsReadingFailsOnlyThisFetch() throws {
        try withDefaultSIGPIPE {
            for (label, body) in [("exits at once", "exit 0"),
                                  ("exits with an error at once", "exit 127"),
                                  ("reads part of a line, then exits", "exec head -c 100 > /dev/null")] {
                let helper = try makeHelper(body)
                XCTAssertEqual(fetch(Limits.ProcessTransport(binary: helper, clientName: oversizedName)),
                               .failure(.timeoutOrNoResult), label)
                try assertHelperGone(helper, label)
            }
            // 正常大小的握手:同樣的 helper 反覆抓取,每次都只是失敗。
            let exits = Limits.ProcessTransport(binary: try makeHelper("exit 0"))
            for _ in 0..<20 { XCTAssertEqual(fetch(exits), .failure(.timeoutOrNoResult)) }
            let readsOneLine = Limits.ProcessTransport(binary: try makeHelper("read -r line; exit 0"))
            for _ in 0..<5 { XCTAssertEqual(fetch(readsOneLine), .failure(.timeoutOrNoResult)) }
        }
    }

    func testHelperThatClosesStdinButStaysAliveTimesOut() throws {
        try withDefaultSIGPIPE {
            let helper = try makeHelper("exec 0<&-; exec sleep 30")
            let started = ProcessInfo.processInfo.systemUptime
            XCTAssertEqual(fetch(Limits.ProcessTransport(binary: helper, clientName: oversizedName), timeout: 0.5),
                           .failure(.timeoutOrNoResult))
            XCTAssertTrue(ProcessInfo.processInfo.systemUptime - started < 10, "bounded by the timeout, not by the helper")
            try assertHelperGone(helper, "closed stdin, still running")
        }
    }

    // MARK: - 防護設定失敗:明確失敗,而且沒有啟動任何東西

    func testStdinProtectionFailureStartsNoHelperAndLeaksNothing() throws {
        let helper = try makeReplyingHelper(#"{"id":2,"result":{"rateLimits":{}}}"# + "\n")
        var transport = Limits.ProcessTransport(binary: helper)
        transport.protectStdin = { _ in false }
        XCTAssertEqual(fetch(transport), .failure(.stdinUnprotected))
        let before = openDescriptorCount()
        for _ in 0..<50 { XCTAssertEqual(fetch(transport), .failure(.stdinUnprotected)) }
        XCTAssertTrue(openDescriptorCount() - before < 20, "50 failed fetches must not keep their pipes open")
        XCTAssertTrue(Limits.fetchReadings(transport: transport, timeout: 1).isEmpty, "no reading")
        // 對照:防護正常的另一個 helper 走完整輪(啟動、回覆、收尾)。它比上面的抓取都晚,所以等它完成再檢查:
        // 上面五十多次只要有一次真的啟動過 helper,紀錄早已寫下。
        let control = try makeReplyingHelper(#"{"id":2,"result":{"rateLimits":{}}}"# + "\n")
        XCTAssertEqual(fetch(Limits.ProcessTransport(binary: control)), .success(Data(#"{"rateLimits":{}}"#.utf8)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: control.path + ".pid"), "control: a started helper leaves its record")
        XCTAssertFalse(FileManager.default.fileExists(atPath: helper.path + ".pid"), "the helper was never started")
    }

    func testProtectionIsLimitedToTheStdinPipe() throws {
        try withDefaultSIGPIPE {
            XCTAssertEqual(try fetch(reply: #"{"id":2,"result":{}}"#), .success(Data("{}".utf8)))
            var action = sigaction()
            XCTAssertEqual(sigaction(SIGPIPE, nil, &action), 0)
            XCTAssertTrue(action.__sigaction_u.__sa_handler == nil, "process-wide SIGPIPE handling is still the default")
        }
        let stdinPipe = try Limits.ProcessTransport(binary: URL(fileURLWithPath: "/nonexistent")).makeStdinPipe(), other = Pipe()
        withExtendedLifetime((stdinPipe, other)) {
            XCTAssertEqual(fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_GETNOSIGPIPE), 1)
            XCTAssertEqual(fcntl(other.fileHandleForWriting.fileDescriptor, F_GETNOSIGPIPE), 0, "other pipes keep the default")
        }
    }

    // MARK: - 輸出內容:讀不懂的回覆只能是明確的失敗

    func testUnusableOutputIsAnExplicitFailure() throws {
        let cases: [(String, String, Limits.TransportError)] = [
            ("no output", "", .timeoutOrNoResult),
            ("newlines only", String(repeating: "\n", count: 2000), .timeoutOrNoResult),
            ("half a line", #"{"id":2,"result":{"rateLimits":{"#, .timeoutOrNoResult),
            ("complete JSON without its newline", #"{"id":2,"result":{"rateLimits":{}}}"#, .timeoutOrNoResult),
            ("more than 1 MiB", String(repeating: "x", count: Limits.maxResponseBytes + 1), .responseTooLarge),
        ]
        for (label, reply, expected) in cases {
            let helper = try makeReplyingHelper(reply)
            XCTAssertEqual(fetch(Limits.ProcessTransport(binary: helper)), .failure(expected), label)
            try assertHelperGone(helper, label)
        }
    }

    func testEnvelopeEdgeCases() {
        func classify(_ json: String) -> Limits.LineOutcome { Limits.classifyLine(parsed(json)) }
        XCTAssertEqual(classify(#"{"id":2}"#), .rpcError, "no result")
        XCTAssertEqual(classify(#"{"id":2,"error":null}"#), .rpcError, "null error, no result")
        XCTAssertEqual(classify(#"{"id":2,"error":null,"result":{"a":[1]}}"#), .result(Data(#"{"a":[1]}"#.utf8)), "null error counts as no error")
        XCTAssertEqual(classify(#"{"id":2,"error":{"code":1},"result":{}}"#), .rpcError, "error wins over result")
        XCTAssertEqual(classify(#"{"id":2,"error":{"code":1},"result":null}"#), .rpcError)
        XCTAssertEqual(classify(#"{"id":1,"result":null}"#), .ignore, "another request's reply is not ours to judge")
        // 空容器是合法 JSON:照舊視為結果,由解碼階段判為無法辨識(不產生讀值)。
        XCTAssertEqual(classify(#"{"id":2,"result":{}}"#), .result(Data("{}".utf8)))
        XCTAssertEqual(classify(#"{"id":2,"result":[]}"#), .result(Data("[]".utf8)))
        for empty in ["{}", "[]"] {
            XCTAssertEqual(Limits.decode(resultJSON: Data(empty.utf8), observedAt: Date()), .malformed)
        }
        // 有限的極端數值仍是合法結果,不得誤擋。
        for number in ["1.7976931348623157e308", "-1.7976931348623157e308", "1e-400", "18446744073709551616", "-123456789012345678901234567890"] {
            if case .result = classify(#"{"id":2,"result":{"x":\#(number)}}"#) {} else { XCTAssertTrue(false, "finite \(number) must stay valid") }
        }
    }

    func testUnserializableResultIsAnExplicitFailure() throws {
        // 解析得過、但不能再序列化的 result → rpcError。helper 仍活著,所以失敗來自判斷本身,不是等到 EOF。
        let invalid = ["null", "5", "-0.5", #""text""#, "\"\"", "true", "false",
                       #"{"x":-1e309}"#, "[-1e309]", #"{"x":-1.7976931348623159e308}"#,
                       #"{"a":[{"b":[1,{"c":-1E+400}]}]}"#, nested("-1e309", depth: 400)]
        for result in invalid {
            let line = #"{"id":2,"result":\#(result)}"#, label = String(result.prefix(60))
            XCTAssertFalse(parsed(line).isEmpty, "control: the line itself parses — \(label)")
            XCTAssertEqual(Limits.classifyLine(parsed(line)), .rpcError, label)
            let helper = try makeReplyingHelper(line + "\n", after: "exec sleep 30")
            XCTAssertEqual(fetch(Limits.ProcessTransport(binary: helper)), .failure(.rpcError), label)
            try assertHelperGone(helper, label)
        }
        // 整行解析不過(正向溢位、非 JSON 常值)→ 該行不算回覆;helper 結束後以「沒有結果」失敗。
        for result in [#"{"x":1e309}"#, nested("1e309", depth: 400), #"{"x":NaN}"#, "-Infinity"] {
            XCTAssertEqual(try fetch(reply: #"{"id":2,"result":\#(result)}"#), .failure(.timeoutOrNoResult), String(result.prefix(60)))
        }
        let bad = try makeReplyingHelper(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":-1e309,"windowDurationMins":300}}}}"# + "\n")
        XCTAssertTrue(Limits.fetchReadings(transport: Limits.ProcessTransport(binary: bad), timeout: 10).isEmpty, "never a reading")
    }

    func testDeeplyNestedResultNeverEndsTheProcess() throws {
        // 走真正的讀取緒(dispatch 執行緒的 stack 比主執行緒小)。解析器自己的深度上限以內是合法結果;超過則整行解析不過。
        for depth in [1, 100, 500] {
            let value = nested("1", depth: depth)
            XCTAssertEqual(try fetch(reply: #"{"id":2,"result":\#(value)}"#), .success(Data(value.utf8)), "depth \(depth)")
        }
        for depth in [600, 100_000] {
            XCTAssertEqual(try fetch(reply: #"{"id":2,"result":\#(nested("1", depth: depth))}"#), .failure(.timeoutOrNoResult), "depth \(depth)")
        }
        let deepWindow = #"{"id":2,"result":{"rateLimits":{"primary":\#(nested("1", depth: 500))}}}"#
        let helper = try makeReplyingHelper(deepWindow + "\n")
        XCTAssertTrue(Limits.fetchReadings(transport: Limits.ProcessTransport(binary: helper), timeout: 10).isEmpty)
        // Unicode 正規等價的兩個鍵:Swift 字串視為相同,NSDictionary 視為不同。橋接時不得中止。
        XCTAssertEqual(try fetch(reply: "{\"id\":2,\"\u{e9}\":1,\"e\u{301}\":2,\"result\":{\"\u{e9}\":1}}"), .success(Data("{\"\u{e9}\":1}".utf8)))
    }
}
