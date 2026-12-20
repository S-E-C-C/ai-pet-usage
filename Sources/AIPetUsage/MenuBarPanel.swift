import SwiftUI
import AppKit
import UsageCore
import PetCore

// MenuBarExtra(.window)自訂面板(UIUX spec §7–§9):
//   [狀態 header:寵物 + 各 provider 全名列 + 警示摘要]
//   Open Dashboard ⌘D / Refresh ⌘R / Export
//   Give Treat (N) ▸ / Show Pet / Snooze Alerts ▸
//   Settings… ⌘, / Quit ⌘Q
// header 與選單列共用同一套 severity 上色規則:選單列標紅的 provider,
// 面板裡同一個數字也一定標紅(視覺連續性)。

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @State private var feedExpanded = false
    @State private var snoozeExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            PanelHeader()
            UsageNowStrip()
            PanelDivider()

            PanelActionRow(title: "Open Dashboard", trailing: "⌘D", shortcut: "d") {
                dismiss()
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "dashboard")
            }
            PanelActionRow(title: model.refreshing ? "Refreshing…" : "Refresh Now",
                           trailing: "⌘R", shortcut: "r", disabled: model.refreshing) {
                // 手動刷新 = 使用者意圖「全部更新」:manual 語義集中在 userRefresh()
                // (credits + grok;自動節奏獨立,絕不掛 FSEvents)。
                Task { await model.userRefresh() }
            }
            PanelActionRow(title: "Export Today's Report…") {
                dismiss()
                model.exportToday()
            }

            if model.settings.appMode == .full {
                PanelDivider()
                GiveTreatSection(expanded: $feedExpanded)
                PanelToggleRow(title: "Show Pet", isOn: model.settings.petVisible) {
                    model.updateSettings { $0.petVisible.toggle() }
                }
                // A1:漫遊開關上選單(與右鍵選單/Settings 同一設定;文案三處統一)。
                PanelToggleRow(title: "Pet Movement", isOn: model.settings.petWanderEnabled) {
                    model.updateSettings { $0.petWanderEnabled.toggle() }
                }
            }

            PanelDivider()
            SnoozeSection(expanded: $snoozeExpanded)

            PanelDivider()
            PanelActionRow(title: "Settings…", trailing: "⌘,", shortcut: ",") {
                dismiss()
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            PanelActionRow(title: "Check for Updates…") {
                dismiss()
                Task { @MainActor in await UpdateChecker.shared.checkForUpdates(manual: true) }
            }
            PanelActionRow(title: "Quit AI Pet Usage", trailing: "⌘Q", shortcut: "q") {
                NSApp.terminate(nil)
            }
        }
        .padding(6)
        // 寬度 = MenuPanelMetrics.panelWidth(≥340;窗欄按實測 worst-case 配寬,100% 三位數不截)。
        .frame(width: MenuPanelMetrics.panelWidth)
    }
}

// MARK: - L0 usage strip (T3_HERDR_LEARNINGS_PLAN)

private struct UsageNowStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let dash = model.dashboard
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let todayFresh = utcSameDay(dash.generatedAt, ctx.date)
            let t = todayFresh ? dash.todayUTC.totals : .zero
            let snap = limitSnapshot(
                states: model.orderedChromeLimitStatesForMenu,
                reported: dash.reportedLimits,
                now: ctx.date
            )
            let tokStale = tokenStaleLabel(dash: dash, now: ctx.date, todayFresh: todayFresh)
            VStack(alignment: .leading, spacing: 2) {
                Text(todayLine(totals: t, todayFresh: todayFresh))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(limitLine(snap: snap, tokenStale: tokStale))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
        }
    }

    private struct LimitSnap {
        var five: Int?
        var period: Int?
        var periodTag: String
        var kind: String
        var limitStale: String?
    }

    private func formatTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 10_000 { return String(format: "%.0fk", Double(n) / 1000) }
        if n >= 1000 { return String(format: "%.1fk", Double(n) / 1000) }
        return "\(n)"
    }

    private func utcSameDay(_ a: Date, _ b: Date) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.isDate(a, inSameDayAs: b)
    }

    private func todayLine(totals: TokenBreakdown, todayFresh: Bool) -> String {
        let core = "Today · \(formatTokens(totals.total)) tok · \(formatTokens(totals.input)) in · \(formatTokens(totals.output)) out"
        return todayFresh ? core : "\(core) · prior UTC day"
    }

    private func tokenStaleLabel(dash: DashboardState, now: Date, todayFresh: Bool) -> String? {
        if !todayFresh { return "prior-day" }
        guard let at = dash.lastRefreshAt ?? (dash.generatedAt == .distantPast ? nil : dash.generatedAt) else { return nil }
        guard let sec = safeStaleSeconds(now.timeIntervalSince(at)) else { return nil }
        if sec < 120 { return "fresh" }
        if sec < 3600 { return "\(sec / 60)m" }
        return "\(sec / 3600)h"
    }

    private func windowQuotaLive(_ window: LimitWindowState, now: Date) -> Bool {
        if let reset = window.resetAt, reset <= now { return false }
        return window.usedPercent != nil
    }

    private func intPercent(_ value: Double?) -> Int? {
        guard let value, value.isFinite else { return nil }
        return Int(min(100, max(0, value.rounded())))
    }

    private func limitConfidenceDisplayable(_ confidence: Confidence) -> Bool {
        switch confidence {
        case .high, .estimated, .stale: return true
        case .unknown: return false
        }
    }

    private func limitKindLabel(for confidences: [Confidence]) -> String {
        if confidences.isEmpty { return "unavailable" }
        if confidences.allSatisfy({ $0 == .high }) { return "official" }
        if confidences.contains(where: { $0 == .estimated || $0 == .stale || $0 == .high }) {
            return "estimated"
        }
        return "unavailable"
    }

    private func limitSnapshot(
        states: [ProviderLimitState],
        reported: [ProviderReportedLimits],
        now: Date
    ) -> LimitSnap {
        var bestFive: (pct: Int, conf: Confidence, observed: Date?)?
        var bestPeriod: (pct: Int, conf: Confidence, observed: Date?, tag: String)?
        for state in states {
            let rep = reported.first { $0.providerId == state.providerId }
            if LimitMeterChrome.showsFiveHourLimitUI(providerId: state.providerId, reported: rep),
               windowQuotaLive(state.fiveHour, now: now),
               limitConfidenceDisplayable(state.fiveHour.confidence),
               let p = intPercent(state.fiveHour.usedPercent) {
                if bestFive == nil || p > bestFive!.pct {
                    bestFive = (p, state.fiveHour.confidence, state.fiveHour.observedAt)
                }
            }
            if windowQuotaLive(state.weekly, now: now),
               limitConfidenceDisplayable(state.weekly.confidence),
               let p = intPercent(state.weekly.usedPercent) {
                let tag = LimitMeterChrome.periodLimitLabel(providerId: state.providerId) == "monthly" ? "mo" : "wk"
                if bestPeriod == nil || p > bestPeriod!.pct {
                    bestPeriod = (p, state.weekly.confidence, state.weekly.observedAt, tag)
                }
            }
        }
        var confidences: [Confidence] = []
        if let bestFive { confidences.append(bestFive.conf) }
        if let bestPeriod { confidences.append(bestPeriod.conf) }
        let kind = limitKindLabel(for: confidences)
        let observed = [bestFive?.observed, bestPeriod?.observed].compactMap { $0 }
        let limitStale = observed.min().map { staleShort(now.timeIntervalSince($0)) }
        return LimitSnap(
            five: bestFive?.pct,
            period: bestPeriod?.pct,
            periodTag: bestPeriod?.tag ?? "wk",
            kind: kind,
            limitStale: limitStale
        )
    }

    private func safeStaleSeconds(_ interval: TimeInterval) -> Int? {
        guard interval.isFinite else { return nil }
        if interval <= 0 { return 0 }
        if interval >= Double(Int.max) { return Int.max }
        return Int(interval)
    }

    private func staleShort(_ sec: TimeInterval) -> String {
        guard let s = safeStaleSeconds(sec) else { return "—" }
        if s < 120 { return "fresh" }
        if s < 3600 { return "\(s / 60)m" }
        return "\(s / 3600)h"
    }

    private func limitLine(snap: LimitSnap, tokenStale: String?) -> String {
        var parts = ["scope all", snap.kind]
        if let five = snap.five { parts.append("5h \(five)%") }
        if let period = snap.period { parts.append("\(snap.periodTag) \(period)%") }
        if let tokenStale { parts.append("tokens \(tokenStale)") }
        if let limitStale = snap.limitStale { parts.append("limits \(limitStale)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Header

/// 面板狀態 header:不是灰字選單項,而是全彩自訂視圖(spec §8)。
private struct PanelHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(model.menuBarPetEmoji).font(.system(size: 15))
                Text(model.settings.appMode == .full ? model.speciesDisplayName : "AI Pet Usage")
                    .font(.headline)
                Spacer()
                if model.settings.appMode == .full {
                    Text("Lv.\(model.petState.level)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            // 倒數需要走時鐘;面板開著時每 30s 重算一次即可
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(ChromeMenuGrouping.menuSegments(
                        model.orderedChromeLimitStatesForMenu).enumerated()), id: \.offset) { _, segment in
                        switch segment {
                        case .provider(let state):
                            ProviderStatusRow(state: state, now: context.date)
                        case .antigravityGroup(let states):
                            QuotaCategoryMenuGroup(categoryName: AntigravityQuotaDisplay.categoryName,
                                                   brandId: "antigravity",
                                                   states: states,
                                                   now: context.date) { AntigravityQuotaDisplay.meterLabel(forGroupId: $0) }
                        case .claudeGroup(let states):
                            QuotaCategoryMenuGroup(categoryName: "Claude Code",
                                                   brandId: "claude-code",
                                                   states: states,
                                                   now: context.date) { id in
                                if id == "claude-code" { return "Account" }
                                return ClaudeScopedDisplay.meterLabel(forChromeId: id)
                            }
                        case .cursorGroup(let states):
                            QuotaCategoryMenuGroup(categoryName: CursorQuotaDisplay.categoryName,
                                                   brandId: "cursor-ide",
                                                   states: states,
                                                   now: context.date) { CursorQuotaDisplay.meterLabel(forChromeId: $0) }
                        }
                    }
                    if model.orderedChromeLimitStates.isEmpty {
                        Text("No providers enabled")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if model.settings.openRouterCreditsEnabled {
                        OpenRouterCreditsRow(status: model.orCredits.status, now: context.date)
                    }
                    if model.settings.colabCreditsEnabled {
                        ColabCreditsRow(status: model.colabCredits.status, now: context.date)
                    }
                    if model.settings.grokQuotaEnabled,
                       !model.settings.core.enabledProviders.contains("grok-code") {
                        GrokQuotaRow(status: model.grokQuota.status, now: context.date)
                    }
                    if let alert = model.alertSummary {
                        Label(alert.text, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(alert.isDanger ? Color.red : Color.orange)
                            .padding(.top, 1)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

/// Official quota meters: category header + indented sub-row labels (Antigravity / Cursor).
private struct QuotaCategoryMenuGroup: View {
    let categoryName: String
    let brandId: String
    let states: [ProviderLimitState]
    let now: Date
    let meterLabel: (String) -> String?

    var body: some View {
        let brand = ProviderBrands.brand(for: brandId)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ProviderDot(brand: brand, size: 8)
                Text(categoryName)
                    .font(.callout.weight(.semibold))
                Spacer()
            }
            ForEach(states) { state in
                ProviderStatusRow(state: state, now: now, nestedUnderCategory: true,
                                nestedMeterTitle: meterLabel(state.providerId))
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// 一列 provider 狀態:● 全名 5h% wk% resets Xm(百分比依 severity 上色)。
private struct ProviderStatusRow: View {
    @Environment(AppModel.self) private var model
    let state: ProviderLimitState
    let now: Date
    var nestedUnderCategory: Bool = false
    var nestedMeterTitle: String? = nil

    var body: some View {
        let brand = ProviderBrands.brand(for: state.providerId,
                                         displayName: model.providerName(state.providerId))
        let rowTitle = nestedMeterTitle
            ?? AntigravityQuotaDisplay.meterLabel(forGroupId: state.providerId)
            ?? CursorQuotaDisplay.meterLabel(forChromeId: state.providerId)
            ?? brand.shortName
        // OpenBot-style: provider name + stacked 5h/weekly progress bars + reset hint.
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if !nestedUnderCategory {
                    ProviderDot(brand: brand, size: 8)
                } else {
                    Color.clear.frame(width: 8, height: 8)
                }
                Text(rowTitle)
                    .font(.callout.weight(nestedUnderCategory ? .regular : .medium))
                    .padding(.leading, nestedUnderCategory ? 10 : 0)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 3) {
                if !LimitMeterChrome.skipsFiveHourMeter(state.providerId) {
                    fiveHourMeterRow()
                }
                weeklyMeterRow()
            }
            .padding(.leading, nestedUnderCategory ? 26 : 16)
        }
        .help("\(brand.displayName) (\(brand.code)) — official/estimated 5h & weekly usage")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(a11yLabel(brand: brand))
    }

    private func fiveHourMeterRow() -> some View {
        let w = state.fiveHour
        let activityOnly = w.usedPercent == nil && state.todayActivityPercent != nil
        let percent = w.usedPercent ?? state.todayActivityPercent
        let label = activityOnly ? "today" : "5h"
        let value = w.idle ? "idle" : nil
        return UsageQuotaMeterRow(
            label: label,
            percent: w.idle ? nil : percent,
            valueText: value,
            warn: model.settings.core.warnThresholdPercent,
            danger: model.settings.core.dangerThresholdPercent,
            barWidth: nil,
            resetText: w.resetAt.map { ResetLabel.countdown(to: $0, now: now) },
            resetColumnWidth: MenuPanelMetrics.meterResetColumnWidth)
    }

    @ViewBuilder
    private func weeklyMeterRow() -> some View {
        let lbl = CursorChromeDisplay.usesMonthlyOnlyMeter(state.providerId) ? "mo" : "wk"
        let w = state.weekly
        let overflow = state.providerId == "grok-code"
            && model.settings.grokQuotaEnabled
            && model.grokQuota.status.snapshot?.reportedPercentOverflow == true
        HStack(spacing: 4) {
            UsageQuotaMeterRow(
                label: lbl,
                percent: w.idle ? nil : w.usedPercent,
                valueText: w.idle ? "idle" : nil,
                warn: model.settings.core.warnThresholdPercent,
                danger: model.settings.core.dangerThresholdPercent,
                barWidth: nil,
                resetText: weeklyResetDay,
                resetColumnWidth: MenuPanelMetrics.meterResetColumnWidth,
                paceFraction: w.idle ? nil
                    : ResetLabel.elapsedFraction(resetAt: w.resetAt, windowMinutes: w.windowMinutes, now: now))
            if overflow {
                Image(systemName: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange)
                    .help("Provider reported a value above 100% — shown clamped")
            }
        }
        .opacity(StatuslineAge.weeklyAsOfLabel(for: state, now: now) == nil ? 1 : 0.55)
        .help(weeklyStaleHelp)
    }

    private var weeklyStaleHelp: String {
        guard let asOf = StatuslineAge.weeklyAsOfLabel(for: state, now: now) else { return "" }
        if AntigravityQuotaDisplay.isQuotaChromeId(state.providerId) {
            return "Weekly \(asOf) — agy /usage has not refreshed since"
        }
        if CursorQuotaDisplay.isQuotaChromeId(state.providerId) {
            return "Monthly \(asOf) — Cursor dashboard has not refreshed since"
        }
        return "Weekly \(asOf) — Claude Code statusline has not refreshed since"
    }

    /// wk/mo 計量列尾端的重置日:`Mon 09:00`(weekly)/ `Jan 1`(monthly)。
    private var weeklyResetDay: String? {
        ResetLabel.day(state.weekly.resetAt,
                       monthly: CursorChromeDisplay.usesMonthlyOnlyMeter(state.providerId), now: now)
    }

    /// a11y 全句(視覺壓縮,朗讀仍完整念出兩窗 + 重置)。
    private func a11yLabel(brand: ProviderBrand) -> String {
        func win(_ w: LimitWindowState) -> String {
            w.idle ? "idle" : (w.usedPercent.map { "\(Int($0.rounded())) percent" } ?? "no data")
        }
        let weeklyAge = StatuslineAge.weeklyAsOfLabel(for: state, now: now).map { " (\($0))" } ?? ""
        let windows: String
        if LimitMeterChrome.skipsFiveHourMeter(state.providerId) {
            let period = CursorChromeDisplay.usesMonthlyOnlyMeter(state.providerId) ? "monthly" : "weekly"
            windows = "\(period) \(win(state.weekly))\(weeklyAge)"
        } else {
            windows = "5 hour \(win(state.fiveHour)), weekly \(win(state.weekly))\(weeklyAge)"
        }
        let fiveAt = LimitMeterChrome.skipsFiveHourMeter(state.providerId) ? nil : state.fiveHour.resetAt
        // weekly/monthly 重置只念一次(日標籤);5h 有重置才在前面加 5h 句。
        guard let day = weeklyResetDay else {
            return "\(brand.displayName): \(windows). "
                + ResetLabel.accessibility(fiveHourResetAt: fiveAt, weeklyResetAt: nil, now: now)
        }
        let period = CursorChromeDisplay.usesMonthlyOnlyMeter(state.providerId) ? "Monthly" : "Weekly"
        let periodReset = "\(period) limit resets \(day == "now" ? "now" : "on \(day)")"
        return "\(brand.displayName): \(windows). "
            + (fiveAt == nil ? periodReset
               : ResetLabel.accessibility(fiveHourResetAt: fiveAt, weeklyResetAt: nil, now: now) + ". " + periodReset)
    }
}

/// Colab compute-unit balance (opt-in). Layout matches `OpenRouterCreditsRow`.
private struct ColabCreditsRow: View {
    let status: ColabCreditsStatus
    let now: Date

    private static let yellow = Color(red: 0xF9 / 255, green: 0xAB / 255, blue: 0x00 / 255)

    var body: some View {
        let p = status.presentation(now: now)
        Group {
            if p.detail == nil {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Circle().fill(Self.yellow).frame(width: 8, height: 8)
                        Text("Colab")
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let age = p.age {
                            Text(age)
                                .font(.caption).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(p.detail.map { "\(p.primary) · \($0)" } ?? p.primary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 16)
                }
            } else {
                HStack(spacing: 8) {
                    Circle().fill(Self.yellow).frame(width: 8, height: 8)
                    Text("Colab")
                        .font(.callout.weight(.medium))
                        .lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // One line (balance, then burn rate) so the row is as tall as a provider row.
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(p.primary)
                            .font(.callout.weight(.semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.85)
                        if let detail = p.detail {
                            Text(p.stale ? "\(detail) · stale" : detail)
                                .font(.caption2).monospacedDigit()
                                .foregroundStyle(p.stale ? .orange : .secondary)
                                .lineLimit(1).minimumScaleFactor(0.85)
                        }
                    }
                    // Never squeeze the values: "Colab" has room to give, the rate text did not.
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    Text(p.age.map { "\($0)" } ?? "")
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
            }
        }
        .help(p.tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.tooltip)
    }
}

/// OpenRouter 預付 credits 列(opt-in;獨立版面 —— 預付餘額不是 5h/wk 配額,不進
/// provider 表格欄)。bar 為**中性 teal 的剩餘比例**,無 warn/danger 色(R1 雙審 C8:
/// Grok 官方額度列(F3;opt-in)。沿 OpenRouter 列的呈現慣例:數值路徑右欄、
/// 狀態/錯誤句整寬第二行(完整句永遠可讀);所有字串出自 GrokQuota 封閉詞彙。
/// 額度是 provider-reported → 恆帶 as-of 年齡;overflow anomaly 顯 ⚠(不靜默)。
private struct GrokQuotaRow: View {
    let status: GrokQuotaChecker.Status
    let now: Date

    private static let dot = Color(red: 0x8B / 255, green: 0x5C / 255, blue: 0xF6 / 255)

    var body: some View {
        Group {
            if let snap = status.snapshot {
                HStack(spacing: 8) {
                    Circle().fill(Self.dot).frame(width: 8, height: 8)
                    Text("Grok quota")
                        .font(.callout.weight(.medium))
                        .lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 6) {
                            if snap.reportedPercentOverflow {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.caption2).foregroundStyle(.orange)
                                    .help("Provider reported a value above 100% — shown clamped")
                            }
                            UsageQuotaProgressBar(percent: Double(snap.usedPercent),
                                                    width: MenuPanelMetrics.quotaBarWidth)
                            Text("\(Int(snap.usedPercent))%")
                                .font(.callout.weight(.semibold)).monospacedDigit()
                        }
                        Text(subline(snap))
                            .font(.caption2).monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Circle().fill(Self.dot).frame(width: 8, height: 8)
                        Text("Grok quota")
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text(status.health == .schemaKilled ? "provider changed format"
                         : (status.lastOutcome?.stateLine ?? "connecting…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 16)
                }
            }
        }
    }

    private func subline(_ snap: GrokQuotaSnapshot) -> String {
        var parts: [String] = []
        if let end = snap.periodEnd { parts.append("resets \(timeAgoOrIn(end))") }
        parts.append("as of \(timeAgo(snap.fetchedAt))")
        return parts.joined(separator: " · ")
    }

    private func timeAgoOrIn(_ d: Date) -> String {
        guard d > now else { return timeAgo(d) }
        let mins = Int(d.timeIntervalSince(now) / 60)
        if mins >= 48 * 60 { return "in \(mins / (24 * 60))d" }
        if mins >= 60 { return "in \(mins / 60)h" }
        return "in \(max(1, mins))m"
    }
}

/// 對預付餘額套配額警戒色是未經證成的 urgency 語意);teal 只是本列的識別色,
/// 刻意**不是** ProviderBrand(不得被 rings/報告/CLI 泛化撿走 —— C7)。
/// 所有字串來自 OpenRouterCreditsStatus.presentation 的封閉詞彙。
private struct OpenRouterCreditsRow: View {
    let status: OpenRouterCreditsStatus
    let now: Date

    private static let teal = Color(red: 0x14 / 255, green: 0xB8 / 255, blue: 0xA6 / 255)

    var body: some View {
        let p = status.presentation(now: now)
        Group {
            if p.barFraction == nil {
                // 狀態/錯誤句(no key / key rejected / unreachable…):右欄擠壓會把
                // 「key rejected — re-log in with opencode」截成「key rejected - re-l…」
                // (2026-08-08 使用者回報)。改整寬第二行,完整句永遠可讀、可換行。
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Circle().fill(Self.teal).frame(width: 8, height: 8)
                        Text("OpenRouter")
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let age = p.age {
                            Text(age)
                                .font(.caption).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(p.detail.map { "\(p.primary) · \($0)" } ?? p.primary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 16)   // 對齊 dot 後的文字欄
                }
            } else {
                HStack(spacing: 8) {
                    Circle().fill(Self.teal).frame(width: 8, height: 8)
                    Text("OpenRouter")
                        .font(.callout.weight(.medium))
                        .lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(p.primary)
                                .font(.callout.weight(.semibold)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.85)
                            if let fraction = p.barFraction {
                                CreditsRemainingBar(fraction: fraction, tint: Self.teal)
                            }
                        }
                        if let detail = p.detail {
                            // 「· stale」只補在成功形式(of $…)上;失敗形式的 detail 已是
                            // 「last $X · 2h」,再疊 stale 是重複標示(R2 grok P3-6)。
                            Text(p.stale ? "\(detail) · stale" : detail)
                                .font(.caption2).monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.85)
                        }
                    }
                    Text(p.age.map { "\($0)" } ?? "")
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
            }
        }
        .help(p.tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.tooltip)
    }
}

/// 中性剩餘比例 bar(fuel gauge;fraction 已在模型層 clamp 0…1,僅視覺幾何)。
private struct CreditsRemainingBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.quaternary)
            if fraction > 0 {
                GeometryReader { geo in
                    // 不設最小寬(R2 codex P3-8):微小殘額照實呈現,不放大到看似還有 3%+。
                    Capsule().fill(tint)
                        .frame(width: geo.size.width * fraction)
                }
            }
        }
        .frame(width: 56, height: 5)
    }
}

// MARK: - 列元件

private struct PanelDivider: View {
    var body: some View {
        Divider().padding(.vertical, 3).padding(.horizontal, 4)
    }
}

/// 仿選單列的可點列:hover 高亮、右側 ⌘ 提示或成本標示。
private struct PanelActionRow: View {
    let title: String
    var trailing: String? = nil
    var shortcut: KeyEquivalent? = nil
    var disabled = false
    var indent: CGFloat = 0
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(disabled ? Color.secondary : Color.primary)
                Spacer()
                if let trailing {
                    Text(trailing).font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .padding(.leading, 8 + indent)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background(hovering && !disabled ? Color.primary.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .onHover { hovering = $0 }
        .modifier(OptionalShortcut(key: shortcut))
    }
}

private struct OptionalShortcut: ViewModifier {
    let key: KeyEquivalent?
    func body(content: Content) -> some View {
        if let key { content.keyboardShortcut(key) } else { content }
    }
}

/// 勾選列(Show Pet)。
private struct PanelToggleRow: View {
    let title: String
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .opacity(isOn ? 1 : 0)
                    .frame(width: 12)
                Text(title).foregroundStyle(.primary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(hovering ? Color.primary.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .onHover { hovering = $0 }
    }
}

// MARK: - Give Treat

/// 「Give Treat (N)」展開段:物種化食物名 + 成本與效果標示 + Fullness 摘要。
private struct GiveTreatSection: View {
    @Environment(AppModel.self) private var model
    @Binding var expanded: Bool

    var body: some View {
        PanelActionRow(title: "Give Treat (\(model.treatsAvailable))",
                       trailing: expanded ? "▾" : "▸") {
            expanded.toggle()
        }
        if expanded {
            ForEach(FoodItem.foods(for: model.settings.resolvedSpecies)) { food in
                PanelActionRow(title: "\(food.emoji) \(food.name)",
                               trailing: costLabel(food), indent: 14) {
                    _ = model.feed(food)
                }
            }
            Text("Fullness \(Int(model.petState.hunger))% · Lv.\(model.petState.level) · Treats: \(model.treatsAvailable)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 22)
                .padding(.vertical, 2)
        }
    }

    private func costLabel(_ food: FoodItem) -> String {
        let cost = food.treatCost == 0 ? "free" : "\(food.treatCost)🎟"
        return "\(cost) · +\(Int(food.satiety))"
    }
}

// MARK: - Snooze Alerts

/// 「Snooze Alerts」展開段:暫停通知一段時間,追蹤照常(spec §10 wording)。
private struct SnoozeSection: View {
    @Environment(AppModel.self) private var model
    @Binding var expanded: Bool

    var body: some View {
        PanelActionRow(title: "Snooze Alerts",
                       trailing: trailingLabel) {
            expanded.toggle()
        }
        if expanded {
            if model.activeSnoozeUntil != nil {
                PanelActionRow(title: "Turn Off Snooze", indent: 14) {
                    model.cancelSnooze()
                    expanded = false
                }
            }
            PanelActionRow(title: "30 minutes", indent: 14) { snooze(30 * 60) }
            PanelActionRow(title: "1 hour", indent: 14) { snooze(3600) }
            PanelActionRow(title: "2 hours", indent: 14) { snooze(2 * 3600) }
            PanelActionRow(title: "Until tomorrow", indent: 14) {
                model.snoozeAlertsUntilTomorrow()
                expanded = false
            }
            Text("Notifications pause; tracking continues.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 22)
                .padding(.vertical, 2)
        }
    }

    private var trailingLabel: String {
        if let until = model.activeSnoozeUntil {
            let df = DateFormatter()
            df.dateFormat = "HH:mm"
            return "until \(df.string(from: until)) ▾"
        }
        return expanded ? "▾" : "▸"
    }

    private func snooze(_ seconds: TimeInterval) {
        model.snoozeAlerts(for: seconds)
        expanded = false
    }
}
