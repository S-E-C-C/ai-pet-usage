import Foundation
import UsageCore

// 移植自 main 的 #174(擁有者草稿),只取備援輪詢間隔;寵物大小在這個分支已隨寵物移除。
// `refreshIntervalSeconds` 不在 `core`,設定檔可以手改成任何數字。極端值以前會讓 app 中止:
// 備援輪詢把秒數換算成 UInt64 奈秒(約 1.8e10 秒以上溢位),設定頁把它轉成 Int(約 9.2e18 以上溢位)。
// 預期值依契約手寫(每個版本的滑桿範圍 15–300 秒;不是有限數字時用預設 45),不是由實作推導。

final class DisplaySettingLimitsTests: XCTestCase {
    /// 被夾回範圍的值,換算成 app 實際做的兩種整數都不會中止。範圍外就不換算,讓失敗以斷言呈現而不是讓測試行程中止。
    private func checkUsable(_ value: Double, in range: ClosedRange<Double>, _ label: String) {
        XCTAssertTrue(value.isFinite && range.contains(value), "\(label): \(value) is inside \(range)")
        guard value.isFinite, range.contains(value) else { return }
        _ = Int(value)                       // 設定頁的標籤
        _ = UInt64(value * 1_000_000_000)    // 備援迴圈的 Task.sleep(nanoseconds:)
    }

    func testExtremeRefreshIntervalsAreClampedToTheSlider() {
        let cases: [(stored: Double, expected: Double)] = [
            (45, 45), (15, 15), (300, 300), (16.5, 16.5), (299.9, 299.9),
            (0, 15), (-1, 15), (14.999, 15), (-1e300, 15), (1e-300, 15), (-Double.greatestFiniteMagnitude, 15),
            (301, 300), (86_400, 300), (18_446_744_073, 300), (18_446_744_074, 300), (1e18, 300), (9.3e18, 300),
            (1e19, 300), (1e300, 300), (Double.greatestFiniteMagnitude, 300),
            (.nan, 45), (.infinity, 45), (-.infinity, 45),
        ]
        for (stored, expected) in cases {
            let used = DisplaySettingLimits.refreshIntervalSeconds(stored)
            XCTAssertEqual(used, expected, "refreshIntervalSeconds \(stored)")
            checkUsable(used, in: 15...300, "refreshIntervalSeconds \(stored)")
        }
        XCTAssertEqual(DisplaySettingLimits.refreshIntervalRange, 15...300, "the same range as every version's slider")
    }

    // MARK: 原始碼守則(app target 不在測試執行檔內;只鎖接線形狀,是弱證據)

    private var appFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AIPetUsage")
    }

    /// app target 全部原始碼(含子資料夾,去掉整行註解)中某段文字的出現次數。
    private func occurrences(_ needle: String) throws -> Int {
        let files = (FileManager.default.enumerator(at: appFolder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 5, "app sources found")
        return try files.reduce(0) { total, file in
            let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .filter { !$0.drop(while: { $0 == " " }).hasPrefix("//") }.joined(separator: "\n")
            return total + code.components(separatedBy: needle).count - 1
        }
    }

    func testTheAppReadsTheRefreshIntervalOnlyThroughTheLimit() throws {
        XCTAssertEqual(try occurrences("settings.refreshIntervalSeconds"), 0, "no raw read of the refresh interval")
        XCTAssertEqual(try occurrences("var effectiveRefreshIntervalSeconds: Double { DisplaySettingLimits.refreshIntervalSeconds(refreshIntervalSeconds) }"), 1)
        XCTAssertEqual(try occurrences("let poll = self?.settings.effectiveRefreshIntervalSeconds ?? 45"), 1, "the fallback loop")
        XCTAssertEqual(try occurrences("Text(\"Refresh every \\(Int(model.settings.effectiveRefreshIntervalSeconds))s\")"), 1)
        XCTAssertEqual(try occurrences("in: DisplaySettingLimits.refreshIntervalRange, step: 15"), 1, "slider and limit share one range")
        // 只有滑桿會寫這個值;寫入不經過夾值,使用者在設定頁選的就是存下的。
        XCTAssertEqual(try occurrences("$0.refreshIntervalSeconds = v"), 1)
    }
}
