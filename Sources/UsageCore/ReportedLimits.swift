import Foundation

// MARK: - Provider-reported limits(usage ≠ limits split,M1)
//
// 「Provider-reported limits」與「Local observed usage」是兩個獨立資料域:前者只來自 provider 自己回報的
// 官方讀值(Claude `/usage` / Codex rollout `rate_limits`),後者來自本機 log。這裡定義 provider-reported
// 這一側的四態欄位、推導規則(單一 precedence contract)、GUI / CLI 共用的封閉文案投影,以及掛在
// `DashboardState.reportedLimits` 上的載體。設計契約:docs/USAGE_LIMITS_SPLIT.internal.md §2。
//
// 不變量(normative):
// - 只有 `.provided` 帶百分比;任何合成 / 估算值(post-reset 0%)永不進 provider-reported %。
// - `.notProvidedBySource` 的唯一來源是 adapter 的 capability 宣告;reading 缺欄位 / source 不健康
//   永遠是 `.temporarilyUnavailable`。
// - 投影本身不讀 `Date()`:所有相對時間文字由呼叫端注入的 `now` 決定(同一次 dashboard / CLI snapshot 共用)。

/// provider-reported limit 的窗口種類(與 `ProviderLimitState.fiveHour / weekly` 對應)。
public enum LimitWindowKind: Hashable, Sendable {
    case fiveHour
    case weekly
}

/// adapter 對「本 provider 是否有官方 limit 來源」的靜態宣告(adapter 契約的一部分,不是執行期推論)。
/// `.provides(windows:)` 的集合不得為空 —— 「提供但零窗」與 `.notProvided` 不是同一件事的兩種拼法。
public enum ReportedLimitCapability: Equatable, Sendable {
    case provides(windows: Set<LimitWindowKind>)
    case notProvided
}

/// 引擎仲裁後、逐窗口的官方 reading 狀態(`LimitEngine.limitState` 蓋章,與最終回傳哪個 presentation 分支無關):
/// persisted && useOfficial → `.usable`;persisted && !useOfficial → `.expiredUnusable`;!persisted → `.absent`。
/// reading-backed provider(codex)沒有 useOfficial 概念:slot 在 → `.usable`(即使已過期、合成 0%),slot 空 → `.absent`。
public enum OfficialWindowStatus: String, Codable, Sendable {
    case usable
    case expiredUnusable
    case absent
}

/// `.temporarilyUnavailable` 的原因(封閉集合;順序 = precedence 4 → 7)。
public enum ReportedLimitUnavailableReason: String, Codable, Sendable {
    case sourceUnhealthy
    case awaitingFreshReading
    case noReadingYet
}

/// provider-reported limit 的四態。`derive` 是唯一的建構路徑(GUI / CLI 不得自行判斷)。
public enum ReportedLimitField: Equatable, Sendable {
    case provided(percent: Double, resetsAt: Date?, confidence: Confidence, corrected: Bool)
    case notProvidedBySource
    case temporarilyUnavailable(ReportedLimitUnavailableReason)
    case unknownCapability

    /// 單一 precedence contract(first match;§2.2 表)。只讀 `window` 的 usedPercent / resetAt / confidence / corrected。
    ///
    /// 1. capability nil → `.unknownCapability`
    /// 2. `.notProvided` ∨ kind ∉ windows → `.notProvidedBySource`
    /// 3. official == .usable ∧ confidence ∈ {.high, .stale} ∧ usedPercent != nil → `.provided`
    /// 4. sourceHealth != nil ∧ != .ok → `.sourceUnhealthy`
    /// 5. official == .expiredUnusable ∨ (official == .usable ∧ confidence == .estimated) → `.awaitingFreshReading`
    /// 6. otherwise → `.noReadingYet`
    public static func derive(capability: ReportedLimitCapability?, kind: LimitWindowKind, window: LimitWindowState,
                              official: OfficialWindowStatus, sourceHealth: SourceHealth?) -> ReportedLimitField {
        guard let capability else { return .unknownCapability }                                        // 1
        switch capability {
        case .notProvided:
            return .notProvidedBySource                                                                // 2
        case .provides(let windows):
            if !windows.contains(kind) { return .notProvidedBySource }                                 // 2
        }
        if official == .usable, window.confidence == .high || window.confidence == .stale,
           let percent = window.usedPercent {
            return .provided(percent: percent, resetsAt: window.resetAt,
                             confidence: window.confidence, corrected: window.corrected)                // 3
        }
        if let health = sourceHealth, health != .ok { return .temporarilyUnavailable(.sourceUnhealthy) } // 4
        if official == .expiredUnusable || (official == .usable && window.confidence == .estimated) {
            return .temporarilyUnavailable(.awaitingFreshReading)                                      // 5
        }
        return .temporarilyUnavailable(.noReadingYet)                                                  // 6
    }

    /// provided 列的附帶提示;非 provided 列不渲染 cue。
    public static func cue(sourceHealth: SourceHealth?) -> ReportedLimitCue {
        if let health = sourceHealth, health != .ok { return .sourceUnhealthy }
        return .none
    }
}

/// provided 列的附帶提示(值仍可信,但來源有狀況)。
public enum ReportedLimitCue: Equatable, Sendable {
    case none
    case sourceUnhealthy
}

/// 每個 provider 一筆,與 `DashboardState.limitStates` 平行(同 providerId 鍵)。
public struct ProviderReportedLimits: Equatable, Sendable, Identifiable {
    public let providerId: String
    public let fiveHour: ReportedLimitField
    public let weekly: ReportedLimitField
    public let cue: ReportedLimitCue
    public var id: String { providerId }

    public init(providerId: String, fiveHour: ReportedLimitField, weekly: ReportedLimitField, cue: ReportedLimitCue) {
        self.providerId = providerId
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.cue = cue
    }

    /// 由引擎輸出 + adapter capability + presence / F17 健康度推導(coordinator 的唯一組裝路徑)。
    public init(capability: ReportedLimitCapability?, limit: ProviderLimitState, sourceHealth: SourceHealth?) {
        self.init(
            providerId: limit.providerId,
            fiveHour: ReportedLimitField.derive(capability: capability, kind: .fiveHour, window: limit.fiveHour,
                                                official: limit.fiveHourOfficial, sourceHealth: sourceHealth),
            weekly: ReportedLimitField.derive(capability: capability, kind: .weekly, window: limit.weekly,
                                              official: limit.weeklyOfficial, sourceHealth: sourceHealth),
            cue: ReportedLimitField.cue(sourceHealth: sourceHealth))
    }
}

/// provider-reported 欄位的封閉文案表(GUI / CLI 共用;純函數)。
public enum ReportedLimitText {
    public typealias Rendered = (main: String, secondary: String, gaugePercent: Double?)

    /// `now` 由呼叫端注入(同一次 snapshot 共用);本函數不讀系統時鐘。
    public static func render(field: ReportedLimitField, cue: ReportedLimitCue, now: Date) -> Rendered {
        switch field {
        case .provided(let percent, let resetsAt, let confidence, _):
            var fragments: [String] = []
            if let resetsAt {
                fragments.append("resets in " + ResetLabel.countdown(to: resetsAt, now: now))
            }
            if confidence == .stale { fragments.append("reading is stale") }
            switch cue {
            case .none: break
            case .sourceUnhealthy: fragments.append("source unhealthy")
            }
            return (String(format: "%.1f%%", percent), fragments.joined(separator: " · "), percent)
        case .notProvidedBySource:
            return ("Not provided by this source", "", nil)
        case .temporarilyUnavailable(let reason):
            let secondary: String
            switch reason {
            case .sourceUnhealthy: secondary = "Source unhealthy — see Settings → Data Health"
            case .awaitingFreshReading: secondary = "Awaiting fresh provider reading"
            case .noReadingYet: secondary = "No reading yet"
            }
            return ("Temporarily unavailable", secondary, nil)
        case .unknownCapability:
            return ("—", "", nil)
        }
    }

    /// 區塊標題(封閉表;Claude 的 account-level 措辭是 owner-locked)。
    public static func header(providerId: String) -> String {
        switch providerId {
        case "claude-code": return "Provider-reported limits · Account-level · Reported by Claude Code"
        case "codex": return "Provider-reported limits · Reported by Codex"
        case "grok-code": return "Provider-reported limits · Grok source"
        case "opencode": return "Provider-reported limits · Reported by OpenCode"
        default: return "Provider-reported limits"
        }
    }

    /// CLI `reported limits:` 行的來源欄(`account-level` 只出現在 claude-code 行)。
    public static func cliSourceLabel(providerId: String) -> String {
        switch providerId {
        case "claude-code": return "account-level · Claude Code"
        case "codex": return "Codex"
        case "grok-code": return "Grok source"
        case "opencode": return "OpenCode"
        default: return providerId
        }
    }
}
