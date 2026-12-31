import Foundation

/// 只在 app 內作用的數值設定 `refreshIntervalSeconds` 實際採用的值(移植自 main 的 #174,寵物大小已隨寵物移除)。
///
/// 設定檔可以被手改成任何數字。極端值(例如 1e19)直接轉整數或換算奈秒會讓 app 中止,
/// 所以讀取時一律夾回設定頁滑桿的範圍;每個版本的滑桿都是這個範圍,任何版本寫出的值都不受影響。
/// 只在讀取時夾,不在解碼時夾:檔案裡的數字原樣保留,不會因為下一次存檔被默默改寫,直到使用者在設定頁改它。
/// 不是有限數字(JSON 寫不出來,只可能來自程式)時用預設值。
public enum DisplaySettingLimits {
    /// 備援輪詢間隔(秒)的滑桿範圍。
    public static let refreshIntervalRange: ClosedRange<Double> = 15...300

    public static func refreshIntervalSeconds(_ stored: Double) -> Double {
        guard stored.isFinite else { return 45 }
        return min(refreshIntervalRange.upperBound, max(refreshIntervalRange.lowerBound, stored))
    }
}
