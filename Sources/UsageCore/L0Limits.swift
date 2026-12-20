import Foundation

/// One set of rules for which limit values the L0 surfaces show (menu "usage now" strip and
/// `aipet usage --json`), so the two cannot drift apart.
///
/// Inputs differ on purpose: the app passes its menu limit states, which add in-memory sources the
/// offline CLI cannot see (Cursor plan quota, Grok official credits) and the user's menu provider
/// selection; the CLI passes `states(from:now:)`, the expansions available from on-disk state.
public enum L0Limits {
    /// Dashboard limit states with the expansions that only need on-disk state: Antigravity `agy /usage`
    /// buckets (`antigravity-quota.json`) and Claude model-scoped weekly windows (statusline).
    public static func states(from dashboard: DashboardState, now: Date) -> [ProviderLimitState] {
        let antigravity = AntigravityQuotaDisplay.expandLimitStates(dashboard.limitStates,
                                                                    quota: dashboard.antigravityQuota, now: now)
        return ClaudeScopedDisplay.expandLimitStates(antigravity)
    }

    /// The reported-limits entry for a state, matched by provider id (synthetic ids have none).
    public static func reported(for state: ProviderLimitState,
                                in reported: [ProviderReportedLimits]) -> ProviderReportedLimits? {
        reported.first { $0.providerId == state.providerId }
    }

    /// 5-hour percent to show, or nil: the provider has a 5h meter the source reports, the window
    /// has not reset, its confidence is displayable, and the value is finite.
    public static func fiveHourPercent(_ state: ProviderLimitState, reported: ProviderReportedLimits?,
                                       now: Date) -> Int? {
        guard LimitMeterChrome.showsFiveHourLimitUI(providerId: state.providerId, reported: reported) else {
            return nil
        }
        return displayablePercent(state.fiveHour, now: now)
    }

    /// Weekly (or monthly, for monthly-only providers) percent to show, or nil.
    public static func periodPercent(_ state: ProviderLimitState, now: Date) -> Int? {
        displayablePercent(state.weekly, now: now)
    }

    /// A live, displayable window's percent: not past its reset, confidence other than unknown,
    /// finite value clamped to 0–100 and rounded half away from zero.
    public static func displayablePercent(_ window: LimitWindowState, now: Date) -> Int? {
        if let reset = window.resetAt, reset <= now { return nil }
        switch window.confidence {
        case .high, .estimated, .stale: break
        case .unknown: return nil
        }
        return intPercent(window.usedPercent)
    }

    /// Kind label for the shown readings, weakest confidence first: no reading or only unknown →
    /// "unavailable"; any stale → "stale"; any estimated → "estimated"; all official → "official".
    public static func kind(for confidences: [Confidence]) -> String {
        let shown = confidences.filter { $0 != .unknown }
        if shown.isEmpty { return "unavailable" }
        if shown.contains(.stale) { return "stale" }
        if shown.contains(.estimated) { return "estimated" }
        return "official"
    }

    public static func intPercent(_ value: Double?) -> Int? {
        guard let value, value.isFinite else { return nil }
        return Int(min(100, max(0, value)).rounded(.toNearestOrAwayFromZero))
    }
}
