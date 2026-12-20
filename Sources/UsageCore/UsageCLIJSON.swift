import Foundation

// MARK: - `aipet usage --json --schema 1` (L0: offline, today UTC, share-safe)

public enum UsageCLIJSON {
    public static let schemaVersion = 1

    private struct Root: Encodable {
        var schema_version: Int
        var generated_at: String
        var date_utc: String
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
        let utc = utcCalendar
        let todayUtc = utc.startOfDay(for: now)
        let dayLabel = Self.utcDayFormatter.string(from: todayUtc)
        let generated = Self.isoFormatter.string(from: dashboard.generatedAt)
        let todayFresh = utc.isDate(dashboard.generatedAt, inSameDayAs: now)
        let totals = totalsPayload(todayFresh ? dashboard.todayUTC.totals : .zero)

        var providers: [Provider] = []
        // Same states and eligibility rules as the menu "usage now" strip (L0Limits), minus the app's
        // in-memory sources (Cursor plan quota, Grok official credits) and its menu provider selection.
        let states = L0Limits.states(from: dashboard, now: now)
        let reported = dashboard.reportedLimits
        let limitById = firstLimitsByProviderId(states)
        for id in enabledProviders.sorted() {
            let state = limitState(forEnabled: id, exact: limitById, states: states, reported: reported, now: now)
            let toks = tokensToday(forEnabled: id, from: dashboard.todayUTC.tokensByProvider, todayFresh: todayFresh)
            providers.append(Provider(
                id: id,
                limit: limitPayload(state: state, reported: reported, now: now),
                tokens_today: totalsPayload(toks)
            ))
        }

        let root = Root(
            schema_version: schemaVersion,
            generated_at: generated,
            date_utc: dayLabel,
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
        // Highest eligible value across the provider's root and its expanded rows (claude-code-*,
        // antigravity-*), like the strip's max; with none eligible, fall back to the root for staleness.
        let family = states.filter { chromeRootId($0.providerId) == enabledId }
        let best = family.max(by: {
            eligibleLimitScore($0, reported: reported, now: now) < eligibleLimitScore($1, reported: reported, now: now)
        })
        if let best, eligibleLimitScore(best, reported: reported, now: now) >= 0 { return best }
        return exact[enabledId] ?? best
    }

    /// Score for picking among scoped chrome ids — only readings `preferredWindow` would publish.
    private static func eligibleLimitScore(_ state: ProviderLimitState, reported: [ProviderReportedLimits],
                                           now: Date) -> Int {
        guard let picked = preferredWindow(state, reported: reported, now: now) else { return -1 }
        return L0Limits.intPercent(picked.window.usedPercent) ?? -1
    }

    private static func tokensToday(
        forEnabled enabledId: String,
        from byProvider: [String: TokenBreakdown],
        todayFresh: Bool
    ) -> TokenBreakdown {
        guard todayFresh else { return .zero }
        var acc = TokenBreakdown.zero
        for (providerId, tokens) in byProvider where providerId == enabledId || chromeRootId(providerId) == enabledId {
            acc = acc + tokens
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
        let kind: String
        switch window?.confidence ?? .unknown {
        case .high: kind = "official"
        case .estimated, .stale: kind = "estimated"
        case .unknown: kind = "unavailable"
        }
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

    private static var utcCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let utcDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = utcCalendar
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}