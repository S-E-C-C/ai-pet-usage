import Foundation
import UsageCore

/// 選單列顯示模式(UIUX spec §6):Full 預設;Compact 只列 ≥warn 的 provider。
enum MenuBarDisplayMode: String, Codable, CaseIterable {
    case full
    case compact

    var displayName: String {
        switch self {
        case .full: return "Full (all providers)"
        case .compact: return "Compact (warnings only)"
        }
    }
}

struct AppSettings: Codable {
    var quietMode: Bool = false
    var refreshIntervalSeconds: Double = 45
    var notificationsEnabled: Bool = true
    var launchAtLogin: Bool = false
    /// 選單列徽章顯示模式(Full / Compact)。
    var menuBarDisplayMode: MenuBarDisplayMode = .full
    /// Snooze Alerts:此時刻前不發系統通知(追蹤照常);nil / 過期 = 未 snooze。
    var alertsSnoozedUntil: Date?
    /// 每日自動匯出 HTML 報告(由 launchd 排程跑 aipet report)。
    var dailyExportEnabled: Bool = false
    var dailyExportHour: Int = 9
    var dailyExportMinute: Int = 0
    var dailyExportRangeDays: Int = 30
    var dailyExportFolderPath: String?
    /// OpenRouter credits 監控(opt-in,**預設關**;boundary 變更見 docs/DATA_SOURCES.md)。
    /// GUI-only 設定,刻意不放 `core` —— CLI 維持零網路。
    var openRouterCreditsEnabled: Bool = false
    /// Colab compute-unit balance via `colab usage` (opt-in, default off).
    var colabCreditsEnabled: Bool = false
    var grokQuotaEnabled: Bool = false
    var grokQuotaKilledAtVersion: String? = nil
    /// Fetches Cursor models / Other models % from dashboard (opt-in; bearer JWT required).
    var cursorQuotaEnabled: Bool = false
    /// User approved network calls to api2.cursor.sh for plan usage (one-time per install).
    var cursorPlanQuotaNetworkConsentGiven: Bool = false
    /// First-launch privacy / local-only default explained.
    var usageMonitorWelcomeAcknowledged: Bool = false
    /// Optional JWT file for Cursor dashboard (app never uses Keychain). Default: `~/Library/Application Support/AIPetUsage/cursor-dashboard-bearer.txt`.
    var cursorQuotaBearerFilePath: String? = nil
    /// Spawns `agy -p "/usage"` on refresh when Antigravity is enabled (opt-in; may open agy OAuth).
    var antigravityQuotaEnabled: Bool = false
    /// Which providers / Antigravity quota buckets appear in the menu bar and dropdown.
    /// `nil` = all enabled providers (Antigravity splits into Gemini + Claude/GPT buckets when `agy /usage` is available).
    /// Non-empty = only these ids; empty set = hide all chrome limits.
    var chromeProviderSelection: Set<String>? = nil
    /// App 外觀偏好(Appearance V1):System / Light / Dark,經 `NSApp.appearance` 整 app 套用。
    /// GUI-only,刻意不放 `core`(CLI 無外觀);缺鍵 / 未知值 fail-soft → `.system`。
    var appearance: AppearancePreference = .system
    /// 儀表板 / 設定 / 趨勢頁字體設計(Theme.FontScale);選單列徽章固定系統字體。
    var fontDesign: FontDesignPreference = .system
    var fontSize: FontSizePreference = .standard
    var dashboardTextColor: DashboardTextColorPreference = .system
    /// RGB 0xRRGGBB when `dashboardTextColor == .custom`.
    var dashboardTextPrimaryHex: UInt32?
    var dashboardTextSecondaryHex: UInt32?
    var menuBarBadgeInk: MenuBarBadgeInkPreference = .automatic
    var menuBarBadgeInkHex: UInt32?
    var menuBarBadgeLabelStyle: MenuBarBadgeLabelStyle = .code
    /// Per `providerId` override shown on menu bar badges (e.g. `CC` → `Claude`).
    var chromeBadgeLabelOverrides: [String: String]? = nil
    var core = CoreSettings()

    /// 實際採用的備援輪詢間隔:讀取時夾回滑桿範圍,檔案裡的值不改(見 `DisplaySettingLimits`)。
    /// 讀這個設定一律經過這裡;直接讀原值的地方,極端值會讓 app 中止。
    var effectiveRefreshIntervalSeconds: Double { DisplaySettingLimits.refreshIntervalSeconds(refreshIntervalSeconds) }

    init() {}

    // 對新增欄位寬容:逐鍵 decodeIfPresent + 預設值,舊 settings.json 缺鍵
    // 不會讓整份設定解碼失敗而被重置(synthesized Decodable 沒有這個保證)。
    private enum CodingKeys: String, CodingKey {
        case quietMode, refreshIntervalSeconds
        case notificationsEnabled, launchAtLogin
        case menuBarDisplayMode, alertsSnoozedUntil
        case dailyExportEnabled, dailyExportHour, dailyExportMinute, dailyExportRangeDays, dailyExportFolderPath
        case openRouterCreditsEnabled, colabCreditsEnabled
        case grokQuotaEnabled
        case grokQuotaKilledAtVersion
        case cursorQuotaEnabled, cursorPlanQuotaNetworkConsentGiven, usageMonitorWelcomeAcknowledged
        case cursorQuotaBearerFilePath
        case antigravityQuotaEnabled
        case chromeProviderSelection
        case appearance
        case fontDesign, fontSize
        case dashboardTextColor, dashboardTextPrimaryHex, dashboardTextSecondaryHex
        case menuBarBadgeInk, menuBarBadgeInkHex, menuBarBadgeLabelStyle, chromeBadgeLabelOverrides
        case core
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quietMode = (try? c.decodeIfPresent(Bool.self, forKey: .quietMode)) ?? false ?? false
        refreshIntervalSeconds = (try? c.decodeIfPresent(Double.self, forKey: .refreshIntervalSeconds)) ?? 45 ?? 45
        notificationsEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled)) ?? true ?? true
        launchAtLogin = (try? c.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? false ?? false
        menuBarDisplayMode = (try? c.decodeIfPresent(MenuBarDisplayMode.self, forKey: .menuBarDisplayMode)) ?? .full ?? .full
        alertsSnoozedUntil = (try? c.decodeIfPresent(Date.self, forKey: .alertsSnoozedUntil)) ?? nil
        dailyExportEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .dailyExportEnabled)) ?? false ?? false
        dailyExportHour = (try? c.decodeIfPresent(Int.self, forKey: .dailyExportHour)) ?? 9 ?? 9
        dailyExportMinute = (try? c.decodeIfPresent(Int.self, forKey: .dailyExportMinute)) ?? 0 ?? 0
        dailyExportRangeDays = (try? c.decodeIfPresent(Int.self, forKey: .dailyExportRangeDays)) ?? 30 ?? 30
        dailyExportFolderPath = (try? c.decodeIfPresent(String.self, forKey: .dailyExportFolderPath)) ?? nil
        openRouterCreditsEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .openRouterCreditsEnabled)) ?? false ?? false
        colabCreditsEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .colabCreditsEnabled)) ?? false ?? false
        grokQuotaEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .grokQuotaEnabled)) ?? false ?? false
        grokQuotaKilledAtVersion = (try? c.decodeIfPresent(String.self, forKey: .grokQuotaKilledAtVersion)) ?? nil ?? nil
        cursorQuotaEnabled = c.contains(.cursorQuotaEnabled)
            ? ((try? c.decode(Bool.self, forKey: .cursorQuotaEnabled)) ?? false)
            : false
        cursorPlanQuotaNetworkConsentGiven = c.contains(.cursorPlanQuotaNetworkConsentGiven)
            ? ((try? c.decode(Bool.self, forKey: .cursorPlanQuotaNetworkConsentGiven)) ?? false)
            : false
        usageMonitorWelcomeAcknowledged = c.contains(.usageMonitorWelcomeAcknowledged)
            ? ((try? c.decode(Bool.self, forKey: .usageMonitorWelcomeAcknowledged)) ?? false)
            : false
        cursorQuotaBearerFilePath = try? c.decodeIfPresent(String.self, forKey: .cursorQuotaBearerFilePath)
        antigravityQuotaEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .antigravityQuotaEnabled)) ?? false ?? false
        chromeProviderSelection = try? c.decodeIfPresent(Set<String>.self, forKey: .chromeProviderSelection)
        // 先讀 raw 字串再對映:未知值("ocean")→ .system,不拋、不毒化 sibling(UsageCore 可測)。
        appearance = AppearancePreference.decodeTolerant(from: c, forKey: .appearance)
        fontDesign = FontDesignPreference.decodeTolerant(from: c, forKey: .fontDesign)
        fontSize = FontSizePreference.decodeTolerant(from: c, forKey: .fontSize)
        dashboardTextColor = DashboardTextColorPreference.decodeTolerant(from: c, forKey: .dashboardTextColor)
        dashboardTextPrimaryHex = RGBHexValue.decodeTolerant(from: c, forKey: .dashboardTextPrimaryHex)
        dashboardTextSecondaryHex = RGBHexValue.decodeTolerant(from: c, forKey: .dashboardTextSecondaryHex)
        menuBarBadgeInk = MenuBarBadgeInkPreference.decodeTolerant(from: c, forKey: .menuBarBadgeInk)
        menuBarBadgeInkHex = RGBHexValue.decodeTolerant(from: c, forKey: .menuBarBadgeInkHex)
        menuBarBadgeLabelStyle = MenuBarBadgeLabelStyle.decodeTolerant(from: c, forKey: .menuBarBadgeLabelStyle)
        chromeBadgeLabelOverrides = try? c.decodeIfPresent([String: String].self,
                                                           forKey: .chromeBadgeLabelOverrides)
        core = (try? c.decodeIfPresent(CoreSettings.self, forKey: .core)) ?? CoreSettings() ?? CoreSettings()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(quietMode, forKey: .quietMode)
        try c.encode(refreshIntervalSeconds, forKey: .refreshIntervalSeconds)
        try c.encode(notificationsEnabled, forKey: .notificationsEnabled)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(menuBarDisplayMode, forKey: .menuBarDisplayMode)
        try c.encodeIfPresent(alertsSnoozedUntil, forKey: .alertsSnoozedUntil)
        try c.encode(dailyExportEnabled, forKey: .dailyExportEnabled)
        try c.encode(dailyExportHour, forKey: .dailyExportHour)
        try c.encode(dailyExportMinute, forKey: .dailyExportMinute)
        try c.encode(dailyExportRangeDays, forKey: .dailyExportRangeDays)
        try c.encodeIfPresent(dailyExportFolderPath, forKey: .dailyExportFolderPath)
        try c.encode(openRouterCreditsEnabled, forKey: .openRouterCreditsEnabled)
        try c.encode(colabCreditsEnabled, forKey: .colabCreditsEnabled)
        try c.encode(grokQuotaEnabled, forKey: .grokQuotaEnabled)
        try c.encodeIfPresent(grokQuotaKilledAtVersion, forKey: .grokQuotaKilledAtVersion)
        try c.encode(cursorQuotaEnabled, forKey: .cursorQuotaEnabled)
        try c.encode(cursorPlanQuotaNetworkConsentGiven, forKey: .cursorPlanQuotaNetworkConsentGiven)
        try c.encode(usageMonitorWelcomeAcknowledged, forKey: .usageMonitorWelcomeAcknowledged)
        try c.encodeIfPresent(cursorQuotaBearerFilePath, forKey: .cursorQuotaBearerFilePath)
        try c.encode(antigravityQuotaEnabled, forKey: .antigravityQuotaEnabled)
        try c.encodeIfPresent(chromeProviderSelection, forKey: .chromeProviderSelection)
        try c.encode(appearance, forKey: .appearance)
        try c.encode(fontDesign, forKey: .fontDesign)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(dashboardTextColor, forKey: .dashboardTextColor)
        try c.encodeIfPresent(dashboardTextPrimaryHex, forKey: .dashboardTextPrimaryHex)
        try c.encodeIfPresent(dashboardTextSecondaryHex, forKey: .dashboardTextSecondaryHex)
        try c.encode(menuBarBadgeInk, forKey: .menuBarBadgeInk)
        try c.encodeIfPresent(menuBarBadgeInkHex, forKey: .menuBarBadgeInkHex)
        try c.encode(menuBarBadgeLabelStyle, forKey: .menuBarBadgeLabelStyle)
        try c.encodeIfPresent(chromeBadgeLabelOverrides, forKey: .chromeBadgeLabelOverrides)
        try c.encode(core, forKey: .core)
    }
}

/// 崩潰安全的設定存放(原子寫入 JSON;UserDefaults 在非 bundle 執行下不可靠)。
final class SettingsStore {
    private let url: URL
    private(set) var settings: AppSettings

    init(dataDir: URL) {
        url = dataDir.appendingPathComponent("settings.json")
        settings = AtomicJSON.read(AppSettings.self, from: url) ?? AppSettings()
    }

    func update(_ mutate: (inout AppSettings) -> Void) {
        mutate(&settings)
        try? AtomicJSON.write(settings, to: url)
    }
}
