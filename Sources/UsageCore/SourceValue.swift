import Foundation

/// provider 來源數值在進入帳本、掃描狀態或限額狀態之前的合法範圍(邊界驗證)。
/// 範圍外 = 無效紀錄或無效讀值:不截斷、不飽和、不以 0 取代,也不推進累計基準。
enum SourceValue {
    /// 單一 token 計數的上界:2^53,JSON 數字可精確表示的整數範圍。
    /// 同一行最多六個計數,相加仍遠小於 Int.max,所以驗證過的值做加減不會溢位。
    static let maxCount = 1 << 53

    /// 紀錄層級的無效:由 adapter 計為被拒紀錄(parse error),不產生事件。
    struct InvalidRecord: Error {}

    static func isValidCount(_ n: Int) -> Bool { n >= 0 && n <= maxCount }

    /// 來源時刻的合法範圍:[1970-01-01, 10000-01-01) UTC。範圍外的時刻存進限額狀態檔後
    /// ISO-8601 讀不回來,倒數顯示也無法換算。
    static let latestSecondsSince1970: Double = 253_402_300_800

    static func date(secondsSince1970 s: Double) -> Date? {
        (s.isFinite && s >= 0 && s < latestSecondsSince1970) ? Date(timeIntervalSince1970: s) : nil
    }

    static func isInDomain(_ d: Date) -> Bool {
        date(secondsSince1970: d.timeIntervalSince1970) != nil
    }

    /// JSONSerialization 解出的值 → 數字。JSON 布林(CFBoolean)不是數字:`false` 不得讀成 0、`true` 不得讀成 1。
    static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    /// 被拒紀錄數在檔案掃描標記 context 裡的鍵。只在數量大於 0 時寫入,所以沒有被拒紀錄的檔案
    /// 序列化結果與先前完全相同。被拒紀錄留在來源檔裡,之後每次刷新都要再回報(不是只在第一次讀到時)。
    static let rejectedRecordsKey = "rejected"

    /// 存下的被拒紀錄數上限:真實的 log 檔不可能有這麼多被拒的行,而且多個檔案相加也不會溢位。
    static let maxStoredRejected = Int(Int32.max)

    /// 掃描狀態檔是本 app 寫的,但仍可能受損。鍵只在數量大於 0 時寫入,所以鍵存在、值卻讀不懂或超出上限時,
    /// 可確定的只有「至少 1 筆」:以 1 回報(維持不完整),不得讀成 0,也不得拿超大值去加總。
    static func storedRejected(_ context: [String: String]?) -> Int {
        guard let raw = context?[rejectedRecordsKey] else { return 0 }
        if let v = Int(raw), v >= 1, v <= maxStoredRejected { return v }
        return 1
    }
}
