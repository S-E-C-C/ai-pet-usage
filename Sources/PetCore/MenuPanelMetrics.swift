import AppKit

/// menu 下拉面板 provider 列的欄寬(單一事實來源;view 與測試共用)。
///
/// 欄寬 = **實測** worst-case 內容寬(實際系統字體)+ 呼吸邊距。背景:5h/wk 欄原本寫死 50pt,
/// 兩位數百分比放得下,但 weekly/5h 到 **100%(三位數)** 時 "wk 100%" 超過 50pt →
/// SwiftUI 在固定 frame 內壓縮子 Text,文字被截/折行(2026-07-16 使用者回報)。
/// 實測值隨系統字體版本自適應;測試釘住「欄寬 ≥ 各 worst-case 內容」的不變量。
public enum MenuPanelMetrics {

    /// 窗欄(5h/wk)單一 cell 的內容寬:label(caption2)+ 2pt spacing + value(callout
    /// semibold monospacedDigit)。與 MenuBarPanel.windowText 的字體規格一一對應 ——
    /// 這裡改字體,view 也要同步(測試只能釘住這份規格)。
    public static func measuredWindowCellWidth(label: String, value: String) -> CGFloat {
        let labelFont = NSFont.preferredFont(forTextStyle: .caption2)
        let valueSize = NSFont.preferredFont(forTextStyle: .callout).pointSize
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: valueSize, weight: .semibold)
        let l = (label as NSString).size(withAttributes: [.font: labelFont]).width
        let v = (value as NSString).size(withAttributes: [.font: valueFont]).width
        return l + 2 + v
    }

    /// worst-case 內容組合:label 取較寬者、value 取 "100%"(三位數)與 "idle"。
    /// 值域註:usedPercent 在模型層 clamp 0...100(Models.swift),故 "100%" 就是真實顯示上限;
    /// "idle" 是最寬的非數字值。static let:系統字體在行程生命期不變,量一次即可。
    public static let worstWindowCellWidth: CGFloat =
        [("5h", "100%"), ("wk", "100%"), ("5h", "idle"), ("wk", "idle")]
            .map { measuredWindowCellWidth(label: $0.0, value: $0.1) }
            .max() ?? 0

    /// 5h/wk 欄寬:實測 worst-case + 2pt(ceil 去次像素)。
    public static let windowColumnWidth: CGFloat = ceil(worstWindowCellWidth) + 2

    /// reset 欄寬(compact 標籤 ≤ 9 字元,見 ResetLabelTests.testCompactWorstCaseFitsBudget)。
    public static let resetColumnWidth: CGFloat = 64

    /// OpenBot-style meter row: label + progress bar + % (see `UsageQuotaMeterRow`).
    public static let quotaBarWidth: CGFloat = 72
    public static let quotaValueColumnWidth: CGFloat = 38
    /// 計量列尾端 reset 日欄(`Wed 23:46` / `Jan 18`)。en_US 最寬週名實測 ~53pt、pt_BR ~56pt;
    /// 更長的語系(vi ~63pt)靠 view 的 minimumScaleFactor(0.8) 縮字。見 testMeterResetColumnFitsEnglish。
    public static let meterResetColumnWidth: CGFloat = 58

    /// reset 日欄內容寬:caption2 monospacedDigit(與 UsageQuotaMeterRow 的 reset Text 字體規格一致)。
    public static func measuredMeterResetWidth(_ text: String) -> CGFloat {
        let size = NSFont.preferredFont(forTextStyle: .caption2).pointSize
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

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

    /// 面板總寬 = max(360, dot + 名稱 + bar + % + reset + padding)。進度條版取代純文字雙欄後略增。
    public static let panelWidth: CGFloat =
        max(360, ceil(8 + 120 + quotaBarWidth + quotaValueColumnWidth + resetColumnWidth + 4 * 8 + 16 + 12))
}
