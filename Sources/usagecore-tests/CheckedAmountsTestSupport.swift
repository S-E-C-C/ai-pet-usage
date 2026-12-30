import Foundation
@testable import UsageCore

// Checked arithmetic:讓既有測試的原始碼不必改寫斷言就能驗證受檢型別(有效輸入的結果必須與改動前相同)。
// 這裡只有型別轉接,沒有任何放寬:無效值一律使斷言失敗。

func XCTAssertEqual(_ a: CheckedDouble, _ b: CheckedDouble, accuracy: Double, _ message: String = "",
                    file: StaticString = #file, line: UInt = #line) {
    guard let x = a.value, let y = b.value else {
        TestRun.assertions += 1
        return TestRun.fail("\(a) / \(b): invalid amount\(message.isEmpty ? "" : " — \(message)")", file: file, line: line)
    }
    XCTAssertEqual(x, y, accuracy: accuracy, message, file: file, line: line)
}

func XCTAssertEqual(_ a: Double?, _ b: Double, accuracy: Double, _ message: String = "",
                    file: StaticString = #file, line: UInt = #line) {
    guard let x = a else {
        TestRun.assertions += 1
        return TestRun.fail("nil != \(b)\(message.isEmpty ? "" : " — \(message)")", file: file, line: line)
    }
    XCTAssertEqual(x, b, accuracy: accuracy, message, file: file, line: line)
}

// 受檢型別的排序把無效值排在所有合法值之後(`invalid > 0` 為真),泛型的 `XCTAssertGreaterThan` 因此會
// 讓無效值通過,連 `x ?? -1` 這種「缺席就失敗」的寫法也會失效。這兩個多載讓任一邊無效的比較一律失敗;
// 兩邊都合法時與比較原始數值完全相同。
func XCTAssertGreaterThan(_ a: CheckedInt, _ b: CheckedInt, _ message: String = "",
                          file: StaticString = #file, line: UInt = #line) {
    guard let x = a.value, let y = b.value else {
        TestRun.assertions += 1
        return TestRun.fail("\(a) / \(b): invalid count\(message.isEmpty ? "" : " — \(message)")", file: file, line: line)
    }
    XCTAssertGreaterThan(x, y, message, file: file, line: line)
}

func XCTAssertGreaterThan(_ a: CheckedDouble, _ b: CheckedDouble, _ message: String = "",
                          file: StaticString = #file, line: UInt = #line) {
    guard let x = a.value, let y = b.value else {
        TestRun.assertions += 1
        return TestRun.fail("\(a) / \(b): invalid amount\(message.isEmpty ? "" : " — \(message)")", file: file, line: line)
    }
    XCTAssertGreaterThan(x, y, message, file: file, line: line)
}

extension LimitWindowState {
    init(usedPercent: Double? = nil, usedTokens: Int?, budgetTokens: Int? = nil, resetAt: Date? = nil,
         windowMinutes: Int, confidence: Confidence, idle: Bool = false, corrected: Bool = false) {
        self.init(usedPercent: usedPercent, usedTokens: usedTokens.map { CheckedInt($0) }, budgetTokens: budgetTokens,
                  resetAt: resetAt, windowMinutes: windowMinutes, confidence: confidence, idle: idle, corrected: corrected)
    }
}
