import Foundation

// MARK: - `aipet usage --json --schema 2` (L0: offline, today local, share-safe)

public enum UsageCLIJSON {
    public static let schemaVersion = 2

    private struct Root: Encodable {
        var schema_version: Int
        var generated_at: String
        var date_local: String
        var scope: String
        var prices_as_of: String
        var totals: Totals
        var providers: [Provider]
    }

    private struct Totals: Encodable {
        var input: Int
        var output: Int
        var cache_read: Int
        var cache_write: Int
    }

    private struct Provider: Encodable {
        var id: String
        var limit: Limit
        var tokens_today: Totals
    }

    private struct Limit: Encodable {
        var kind: String
        var used_percent: Int?
        /// Which window `used_percent` came from: "5h", "week" or "month"; null when there is no value.
        var window: String?
        var token_staleness_sec: Int?
        var limit_observed_staleness_sec: Int?

        private enum CodingKeys: String, CodingKey {
            case kind, used_percent, window, token_staleness_sec, limit_observed_staleness_sec
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(kind, forKey: .kind)
            // Schema 1: `used_percent` is always present — 0–100 integer or null (docs/T3_HERDR_LEARNINGS_PLAN.md).
            if let used_percent { try c.encode(used_percent, forKey: .used_percent) } else { try c.encodeNil(forKey: .used_percent) }
            if let window { try c.encode(window, forKey: .window) } else { try c.encodeNil(forKey: .window) }
            if let token_staleness_sec { try c.encode(token_staleness_sec, forKey: .token_staleness_sec) }
            if let limit_observed_staleness_sec {
                try c.encode(limit_observed_staleness_sec, forKey: .limit_observed_staleness_sec)
            }
        }
    }

    /// Read-only snapshot for CLI/widget contract (no paths, titles, or errors in output).
    public static func renderSchema1(
        dashboard: DashboardState,
        enabledProviders: Set<String>,
        pricesAsOf: String,
        now: Date = Date()
    ) -> String {
        let local = localCalendar
        let todayLocal = local.startOfDay(for: now)
        let dayLabel = Self.localDayFormatter.string(from: todayLocal)
        let generated = ISO8601.format(dashboard.generatedAt)
        let todayFresh = local.isDate(dashboard.generatedAt, inSameDayAs: now)
        let totals = totalsPayload(todayFresh ? dashboard.todayTotals : .zero)

        var providers: [Provider] = []
        // Same states and eligibility rules as the menu "usage now" strip (L0Limits), minus the app's
        // in-memory sources (Cursor plan quota, Grok official credits) and its menu provider selection.
        let states = L0Limits.states(from: dashboard, now: now)
        let reported = dashboard.reportedLimits
        let limitById = firstLimitsByProviderId(states)
        for id in enabledProviders.sorted() {
            let state = limitState(forEnabled: id, exact: limitById, states: states, reported: reported, now: now)
            let toks = tokensToday(forEnabled: id, from: dashboard.todayByProvider, todayFresh: todayFresh)
            providers.append(Provider(
                id: id,
                limit: limitPayload(state: state, reported: reported, now: now),
                tokens_today: totalsPayload(toks)
            ))
        }

        let root = Root(
            schema_version: schemaVersion,
            generated_at: generated,
            date_local: dayLabel,
            scope: "all",
            prices_as_of: pricesAsOf,
            totals: totals,
            providers: providers
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(root), let text = String(data: data, encoding: .utf8) else {
            return "{\"schema_version\":\(schemaVersion)}"
        }
        return text
    }

    private static func firstLimitsByProviderId(_ states: [ProviderLimitState]) -> [String: ProviderLimitState] {
        var out: [String: ProviderLimitState] = [:]
        for st in states {
            if out[st.providerId] == nil { out[st.providerId] = st }
        }
        return out
    }

    private static func chromeRootId(_ id: String) -> String {
        if id == "antigravity" || id.hasPrefix("antigravity-") { return "antigravity" }
        if id == "claude-code" || id.hasPrefix("claude-code-") { return "claude-code" }
        if id == "cursor-ide" || id.hasPrefix("cursor-ide-") { return "cursor-ide" }
        return id
    }

    private static func limitState(
        forEnabled enabledId: String,
        exact: [String: ProviderLimitState],
        states: [ProviderLimitState],
        reported: [ProviderReportedLimits],
        now: Date
    ) -> ProviderLimitState? {
        // Across the provider's root and its expanded rows (claude-code-*, antigravity-*), the highest live
        // weekly/monthly value wins; only with none anywhere, the highest 5h. Never compares one row's 5h
        // against another row's period window. With nothing eligible, fall back to the root for staleness.
        let family = states.filter { chromeRootId($0.providerId) == enabledId }
        func best(_ percent: (ProviderLimitState) -> Int?) -> ProviderLimitState? {
            var top: (state: ProviderLimitState, pct: Int)?
            for st in family {
                guard let p = percent(st) else { continue }
                if top == nil || p > top!.pct { top = (st, p) }   // first maximum wins ties (root before rows)  // unwrap-ok: nil-checked on the same line
            }
            return top?.state
        }
        if let st = best({ L0Limits.periodPercent($0, now: now) }) { return st }
        if let st = best({ L0Limits.fiveHourPercent($0, reported: L0Limits.reported(for: $0, in: reported), now: now) }) {
            return st
        }
        return exact[enabledId] ?? family.first
    }

    private static func tokensToday(
        forEnabled enabledId: String,
        from rows: [ProviderDaySummary],
        todayFresh: Bool
    ) -> TokenBreakdown {
        guard todayFresh else { return .zero }
        var acc = TokenBreakdown.zero
        for row in rows where row.providerId == enabledId || chromeRootId(row.providerId) == enabledId {
            acc = acc + row.tokens
        }
        return acc
    }

    /// Bundle catalog stamp: latest `effectiveFrom` in the default price table (YYYY-MM-DD).
    public static func defaultPricesAsOf() -> String {
        let registry = PricingRegistry.loadDefault(overridesURL: nil)
        let dates = registry.entries.map(\.effectiveFrom).sorted()
        return dates.last ?? "unknown"
    }

    private static func totalsPayload(_ b: TokenBreakdown) -> Totals {
        Totals(input: b.input, output: b.output, cache_read: b.cacheRead, cache_write: b.cacheWrite)
    }

    private static func limitPayload(state: ProviderLimitState?, reported: [ProviderReportedLimits],
                                     now: Date) -> Limit {
        guard let state else {
            return Limit(kind: "unavailable", used_percent: nil, window: nil,
                         token_staleness_sec: nil, limit_observed_staleness_sec: nil)
        }
        let picked = preferredWindow(state, reported: reported, now: now)
        let window = picked?.window
        let kind = L0Limits.kind(for: window.map { [$0.confidence] } ?? [])
        let pct: Int?
        if kind == "unavailable" {
            pct = nil
        } else {
            pct = L0Limits.intPercent(window?.usedPercent)
        }
        let tokenStale = stalenessSec(since: state.lastEventAt, now: now)
        let limitStale = stalenessSec(since: window?.observedAt, now: now)
        return Limit(kind: kind, used_percent: pct, window: pct == nil ? nil : picked?.label,
                     token_staleness_sec: tokenStale, limit_observed_staleness_sec: limitStale)
    }

    /// Weekly meter first when live (menu chrome default), else 5h — both via the shared L0Limits rules.
    private static func preferredWindow(_ state: ProviderLimitState, reported: [ProviderReportedLimits],
                                        now: Date) -> (window: LimitWindowState, label: String)? {
        if L0Limits.periodPercent(state, now: now) != nil {
            return (state.weekly, CursorChromeDisplay.usesMonthlyOnlyMeter(state.providerId) ? "month" : "week")
        }
        if L0Limits.fiveHourPercent(state, reported: L0Limits.reported(for: state, in: reported), now: now) != nil {
            return (state.fiveHour, "5h")
        }
        return nil
    }

    private static func stalenessSec(since: Date?, now: Date) -> Int? {
        guard let since else { return nil }
        let raw = now.timeIntervalSince(since)
        guard raw.isFinite else { return nil }
        if raw <= 0 { return 0 }
        if raw >= Double(Int.max) { return Int.max }
        return Int(raw)
    }

    private static var localCalendar: Calendar {
        // Same zone as `DateInterval.today` (Calendar.current), which the dashboard's today totals use.
        var c = Calendar(identifier: .gregorian)
        c.timeZone = Calendar.current.timeZone
        return c
    }

    private static var localDayFormatter: DateFormatter {
        let f = DateFormatter()
        let calendar = localCalendar
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }
}
