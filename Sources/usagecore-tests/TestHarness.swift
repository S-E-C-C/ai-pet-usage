import CryptoKit
import Foundation

// 極簡測試骨架:此機器的 CommandLineTools 未附 XCTest / swift-testing,
// 故以介面對齊 XCTest 的方式自建,未來安裝完整工具鏈後可直接遷回 swift test。

// ── Required-test accounting ledger(驗證 gate 用;見 docs/verification/VERIFICATION-GATE.md)─────────────
// 只在 AIPET_TEST_RESULTS 有設定時啟用(gate 同時設 AIPET_TEST_NONCE);未設定 → 不建檔、輸出與行為不變。
// 每行一個 JSON 物件(record v=2):start → 每個測試 begin/result → end。
// 結果檔以 O_EXCL 建立(已存在即 fail closed);寫入失敗即 trap(gate 會看到缺少 end 而判非 PASS)。
// 不保證:同行程內的偽造(受測碼讀得到 nonce 與結果檔路徑);以恆真 assertion 空跑的測試(只有 0 assertion 會被抓到)。

/// XCTest 形狀的明示 skip:`throw XCTSkip("原因")` → 記為 skip(非 failure、非 pass)。
/// skip 不是已執行的 oracle:gate 對 required 測試的 skip 判非 PASS,只有 policy 列名的 conditional 測試可 skip。
struct XCTSkip: Error {
    let message: String
    init(_ message: String = "") { self.message = message }
}

enum TestLedger {
    static let recordVersion = 2
    private static var fd: Int32 = -1
    private static var nonce = ""
    private static var seq = 0
    private static var opened = false
    static var results = 0

    static func openIfRequested() {
        guard !opened else { return }
        opened = true
        let env = ProcessInfo.processInfo.environment
        guard let path = env["AIPET_TEST_RESULTS"] else { return }
        guard let n = env["AIPET_TEST_NONCE"], !n.isEmpty else { fatalError("AIPET_TEST_RESULTS without AIPET_TEST_NONCE") }
        let d = open(path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND, 0o600)
        guard d >= 0 else { fatalError("results file must not pre-exist / cannot create (errno \(errno)): \(path)") }
        fd = d
        nonce = n
        // 自報身分只作交叉比對:gate 以自己選定並雜湊的執行檔、自己觀察到的子行程 pid 為準。
        let exe = Bundle.main.executableURL?.resolvingSymlinksInPath()
        let digest = exe.flatMap { try? Data(contentsOf: $0) }.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
        emit(["kind": "start", "pid": Int(getpid()), "ppid": Int(getppid()), "exe": exe?.path ?? "",
              "exe_sha256": digest ?? "", "bench_env": env["AIPET_P2_BENCH"] != nil])
    }

    static func emit(_ fields: [String: Any]) {
        guard fd >= 0 else { return }
        var obj = fields
        obj["v"] = recordVersion
        obj["nonce"] = nonce
        obj["seq"] = seq
        seq += 1
        guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            fatalError("results record not serializable")
        }
        data.append(0x0A)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var off = 0
            while off < raw.count {
                let w = write(fd, raw.baseAddress! + off, raw.count - off)
                if w <= 0 { fatalError("results write failed (errno \(errno))") }
                off += w
            }
        }
    }
}

final class TestRun {
    static var failures = 0
    static var assertions = 0
    static var currentTest = ""

    static func fail(_ message: String, file: StaticString, line: UInt) {
        failures += 1
        print("  ✗ \(currentTest) — \(message)  (\(file):\(line))")
    }
}

class XCTestCase {
    required init() {}
}

func XCTAssertTrue(_ value: Bool, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    TestRun.assertions += 1
    if !value { TestRun.fail(message.isEmpty ? "expected true" : message, file: file, line: line) }
}

func XCTAssertFalse(_ value: Bool, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    XCTAssertTrue(!value, message.isEmpty ? "expected false" : message, file: file, line: line)
}

func XCTAssertEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    TestRun.assertions += 1
    if a != b { TestRun.fail("\(a) != \(b)\(message.isEmpty ? "" : " — \(message)")", file: file, line: line) }
}

func XCTAssertEqual(_ a: Double, _ b: Double, accuracy: Double, _ message: String = "",
                    file: StaticString = #file, line: UInt = #line) {
    TestRun.assertions += 1
    if abs(a - b) > accuracy { TestRun.fail("\(a) != \(b) ±\(accuracy)\(message.isEmpty ? "" : " — \(message)")", file: file, line: line) }
}

func XCTAssertNil(_ value: Any?, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    TestRun.assertions += 1
    if value != nil { TestRun.fail("expected nil, got \(value!)\(message.isEmpty ? "" : " — \(message)")", file: file, line: line) }
}

func XCTAssertNotNil(_ value: Any?, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    TestRun.assertions += 1
    if value == nil { TestRun.fail(message.isEmpty ? "unexpected nil" : message, file: file, line: line) }
}

func XCTAssertGreaterThan<T: Comparable>(_ a: T, _ b: T, _ message: String = "",
                                         file: StaticString = #file, line: UInt = #line) {
    TestRun.assertions += 1
    if !(a > b) { TestRun.fail("\(a) is not > \(b)\(message.isEmpty ? "" : " — \(message)")", file: file, line: line) }
}

/// `AIPET_TEST_SHARD=i/n` runs only every n-th test, starting at i (0-based), so `Scripts/run-tests.sh` can run
/// the independent tests in parallel processes. Unset or malformed = run everything.
private let testShard: (index: Int, count: Int)? = {
    let value = ProcessInfo.processInfo.environment["AIPET_TEST_SHARD"] ?? ""
    guard value.range(of: "^(0|[1-9][0-9]?)/[1-9][0-9]?$", options: .regularExpression) != nil else { return nil }
    let parts = value.components(separatedBy: "/").map { Int($0) }
    guard parts.count == 2, let index = parts[0], let count = parts[1], count > 0, (0..<count).contains(index) else { return nil }
    return (index, count)
}()
private var testIndex = -1

func runSuite(_ name: String, _ tests: [(String, () throws -> Void)]) {
    TestLedger.openIfRequested()
    print("▸ \(name)")
    for (testName, body) in tests {
        testIndex += 1
        if let shard = testShard, testIndex % shard.count != shard.index { continue }
        TestRun.currentTest = testName
        let before = TestRun.failures
        let assertionsBefore = TestRun.assertions
        var skipReason: String?
        TestLedger.emit(["kind": "begin", "suite": name, "test": testName])
        do {
            try body()
        } catch let skip as XCTSkip {
            skipReason = skip.message
        } catch {
            TestRun.fail("threw \(error)", file: #file, line: #line)
        }
        let failed = TestRun.failures - before
        if failed == 0, let reason = skipReason {
            print("  ⤼ \(testName) — skipped: \(reason)")
        } else if failed == 0 {
            print("  ✓ \(testName)")
        }
        var record: [String: Any] = ["kind": "result", "suite": name, "test": testName,
                                     "status": failed > 0 ? "fail" : (skipReason != nil ? "skip" : "pass"),
                                     "assertions": TestRun.assertions - assertionsBefore, "failures": failed]
        if failed == 0, let reason = skipReason { record["skip_reason"] = reason }
        TestLedger.emit(record)
        TestLedger.results += 1
    }
}

func finishTestRun() -> Never {
    TestLedger.openIfRequested()
    TestLedger.emit(["kind": "end", "tests": TestLedger.results, "assertions": TestRun.assertions,
                     "failures": TestRun.failures, "verdict": TestRun.failures == 0 ? "PASS" : "FAIL"])
    print(String(repeating: "─", count: 48))
    if TestRun.failures == 0 {
        print("PASS — \(TestRun.assertions) assertions")
        exit(0)
    } else {
        print("FAIL — \(TestRun.failures) failure(s) across \(TestRun.assertions) assertions")
        exit(1)
    }
}
