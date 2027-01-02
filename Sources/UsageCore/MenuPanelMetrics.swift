import AppKit

/// menu 下拉面板 provider 列的欄寬(單一事實來源;view 與測試共用)。
///
/// 欄寬 = **實測** worst-case 內容寬(實際系統字體)+ 呼吸邊距。背景:5h/wk 欄原本寫死 50pt,
/// 兩位數百分比放得下,但 weekly/5h 到 **100%(三位數)** 時 "wk 100%" 超過 50pt →
/// SwiftUI 在固定 frame 內壓縮子 Text,文字被截/折行(2026-07-16 使用者回報)。
/// 實測值隨系統字體版本自適應;測試釘住「欄寬 ≥ 各 worst-case 內容」的不變量。
public enum MenuPanelMetrics {

    /// OpenBot-style meter row: label + progress bar + % (see `UsageQuotaMeterRow`).
    public static let quotaBarWidth: CGFloat = 72
    public static let quotaValueColumnWidth: CGFloat = 38
    /// 計量列尾端 reset 日欄(`Wed 23:46` / `Jan 18`)。en_US 最寬週名實測 ~53pt、pt_BR ~56pt;
    /// 更長的語系(vi ~63pt)靠 view 的 minimumScaleFactor(0.8) 縮字。見 testMeterResetColumnFitsEnglish。
    public static let meterResetColumnWidth: CGFloat = 58

    /// wk/mo pro-rata 標記線的 frame,吸附到整數裝置像素:1.5pt 線在 1x 螢幕若落在半像素會被抗鋸齒
    /// 攤成 2–3 個淡像素而顯得較細,隨位置每列不同。回傳 (x, width) 皆為 1/scale 的整數倍,且線寬固定
    /// (1x → 2px、2x → 3px)、不超出條寬。
    public static func paceMarkerFrame(barWidth: CGFloat, fraction: Double, scale: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let s = max(1, scale)
        let barPx = max(0, (barWidth * s).rounded(.down))
        let px = min(max(1, (1.5 * s).rounded()), barPx)   // 比線還窄的條(含 0 寬佈局)→ 線縮到條寬,不外溢
        let center = barWidth * s * CGFloat(min(1, max(0, fraction)))
        let left = min(max(0, (center - px / 2).rounded()), barPx - px)
        return (left / s, px / s)
    }

    /// 面板總寬 = max(360, dot + 名稱 + bar + % + reset + padding);目前欄位總和 356,由 360 下限決定。
    public static let panelWidth: CGFloat =
        max(360, ceil(8 + 120 + quotaBarWidth + quotaValueColumnWidth + meterResetColumnWidth + 4 * 8 + 16 + 12))
}
