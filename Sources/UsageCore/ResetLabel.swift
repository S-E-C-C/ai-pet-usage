import Foundation

/// 限額重置倒數的顯示格式(純函式;menu 浮動面板與 dashboard 共用,可單元測試 —— 純函式放
/// UsageCore 讓 usagecore-tests 能直接 import 驗證,避免邏輯困在無法測試的 app 執行檔目標)。
public enum ResetLabel {

    /// 倒數字串:`—`(nil)、`now`(已到/過期)、`59m`、`4h 59m`、`6d 3h`(>48h 進位到「日 時」)。
    public static func countdown(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let s = date.timeIntervalSince(now)
        if s <= 0 { return "now" }
        let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
        if h > 48 { return "\(h / 24)d \(h % 24)h" }
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    /// menu 面板 reset 欄的**壓縮**標籤:5h 有重置 → 純倒數;否則 weekly → `wk ` + 倒數;皆無 → `—`。
    /// 刻意去掉「resets / wk resets」冗字,讓最壞情況(weekly `6d 3h`)在固定窄欄不被截斷;
    /// 完整語意保留在 `accessibility(...)`。5h 優先(較短窗、較常是當前約束)。
    public static func compact(fiveHourResetAt: Date?, weeklyResetAt: Date?, now: Date = Date()) -> String {
        if let r = fiveHourResetAt { return countdown(to: r, now: now) }
        if let r = weeklyResetAt { return "wk " + countdown(to: r, now: now) }
        return "—"
    }

    /// wk/mo 計量列尾端的重置「日」標籤(menu 面板):weekly → 本地化短週名 + 24h 時間(`Mon 09:00`);
    /// monthly、或 weekly 但超過 7 天後(週名會含糊)→ 本地化短月日(`Jan 1`);已到/過期 → `now`;nil → nil(不顯示)。
    /// 剛重置的 weekly 窗(resetAt = now + 7d)仍走週名,不會在 7 天邊界上月日/週名來回跳。
    public static func day(_ date: Date?, monthly: Bool, now: Date = Date(),
                           locale: Locale = .current, timeZone: TimeZone = .current) -> String? {
        guard let date else { return nil }
        let s = date.timeIntervalSince(now)
        if s <= 0 { return "now" }
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.setLocalizedDateFormatFromTemplate(monthly || s > 7 * 86400 ? "MMMd" : "EEEHHmm")
        return f.string(from: date)
    }

    /// 時窗已經過比例(pro-rata 進度,0...1):`1 − (resetAt − now) / 窗長`。menu wk/mo 進度條上的
    /// 細直線畫在此位置;用量填色超過它 = 用得比均速快。resetAt 缺、窗長 ≤ 0、已過重置、
    /// 或剩餘時間 > 窗長(資料不一致)→ nil(不畫,不造假)。
    public static func elapsedFraction(resetAt: Date?, windowMinutes: Int, now: Date = Date()) -> Double? {
        guard let resetAt, windowMinutes > 0 else { return nil }
        let window = Double(windowMinutes) * 60
        let remaining = resetAt.timeIntervalSince(now)
        guard remaining > 0, remaining <= window else { return nil }
        return 1 - remaining / window
    }

    /// a11y 完整句(視覺壓縮時朗讀仍完整):例「5-hour limit resets in 4h 59m」。
    public static func accessibility(fiveHourResetAt: Date?, weeklyResetAt: Date?, now: Date = Date()) -> String {
        if let r = fiveHourResetAt { return "5-hour limit resets in \(countdown(to: r, now: now))" }
        if let r = weeklyResetAt { return "weekly limit resets in \(countdown(to: r, now: now))" }
        return "no reset scheduled"
    }
}
