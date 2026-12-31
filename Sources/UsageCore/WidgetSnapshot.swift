import Foundation

// MARK: - macOS Notification Center widget payload

/// Lightweight, share-safe snapshot for the WidgetKit extension (App Group JSON).
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public var generatedAt: Date
    public var todayTokens: Int
    public var todayUnpricedTokens: Int
    public var todayTokensKnown: Bool
    public var todayCostUSD: Double?
    public var todayCostIsEstimated: Bool
    public var rows: [WidgetSnapshotRow]
    /// Opt-in account credits (Colab compute units, etc.) — not 5h/wk limit meters.
    public var creditRows: [WidgetCreditRow]
    /// True when `todayTokens` / `todayCostUSD` cover the local day. Snapshots written before that switch
    /// (no key on disk) covered the UTC day, so they never count as local "today".
    public var todayIsLocalDay: Bool

    public init(
        generatedAt: Date,
        todayTokens: Int,
        todayCostUSD: Double?,
        todayCostIsEstimated: Bool,
        rows: [WidgetSnapshotRow],
        creditRows: [WidgetCreditRow] = [],
        todayUnpricedTokens: Int = 0,
        todayTokensKnown: Bool = true
    ) {
        self.generatedAt = generatedAt
        self.todayTokens = todayTokens
        self.todayUnpricedTokens = max(0, todayUnpricedTokens)
        self.todayTokensKnown = todayTokensKnown
        self.todayCostUSD = todayCostUSD
        self.todayCostIsEstimated = todayCostIsEstimated
        self.rows = rows
        self.creditRows = creditRows
        self.todayIsLocalDay = true
    }

    public static let empty = WidgetSnapshot(
        generatedAt: .distantPast,
        todayTokens: 0,
        todayCostUSD: nil,
        todayCostIsEstimated: false,
        rows: [],
        creditRows: [],
        todayUnpricedTokens: 0,
        todayTokensKnown: true
    )

    /// Xcode / WidgetKit canvas placeholder (must live on the type — stored statics are illegal in extensions).
    public static let preview = WidgetSnapshot(
        generatedAt: Date(),
        todayTokens: 128_400,
        todayCostUSD: 2.14,
        todayCostIsEstimated: true,
        rows: [
            WidgetSnapshotRow(providerId: "codex", shortName: "Codex", code: "CX", dotColor: 0x3B82F6,
                              fiveHourPercent: 42, weeklyPercent: 61, idle: false),
            WidgetSnapshotRow(providerId: "grok-code", shortName: "Grok", code: "GK", dotColor: 0x2E3138,
                              fiveHourPercent: nil, weeklyPercent: 18, idle: false, hidesFiveHourMeter: true),
            WidgetSnapshotRow(providerId: "opencode", shortName: "OpenCode", code: "OC", dotColor: 0xCA8A04,
                              fiveHourPercent: nil, weeklyPercent: 33, idle: false),
        ]
    )

    private enum CodingKeys: String, CodingKey {
        case generatedAt, todayTokens, todayUnpricedTokens, todayTokensKnown, todayCostUSD, todayCostIsEstimated, rows, creditRows, todayIsLocalDay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try c.decode(Date.self, forKey: .generatedAt)
        todayTokens = try c.decode(Int.self, forKey: .todayTokens)
        todayUnpricedTokens = max(0, try c.decodeIfPresent(Int.self, forKey: .todayUnpricedTokens) ?? 0)
        todayTokensKnown = try c.decodeIfPresent(Bool.self, forKey: .todayTokensKnown) ?? true
        todayCostUSD = try c.decodeIfPresent(Double.self, forKey: .todayCostUSD)
        todayCostIsEstimated = try c.decodeIfPresent(Bool.self, forKey: .todayCostIsEstimated) ?? false
        rows = try c.decode([WidgetSnapshotRow].self, forKey: .rows)
        creditRows = try c.decodeIfPresent([WidgetCreditRow].self, forKey: .creditRows) ?? []
        todayIsLocalDay = try c.decodeIfPresent(Bool.self, forKey: .todayIsLocalDay) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(generatedAt, forKey: .generatedAt)
        try c.encode(todayTokens, forKey: .todayTokens)
        try c.encode(max(0, todayUnpricedTokens), forKey: .todayUnpricedTokens)
        try c.encode(todayTokensKnown, forKey: .todayTokensKnown)
        try c.encodeIfPresent(todayCostUSD, forKey: .todayCostUSD)
        try c.encode(todayCostIsEstimated, forKey: .todayCostIsEstimated)
        try c.encode(rows, forKey: .rows)
        try c.encode(todayIsLocalDay, forKey: .todayIsLocalDay)
        if !creditRows.isEmpty {
            try c.encode(creditRows, forKey: .creditRows)
        }
    }

    /// `todayTokens` / `todayCostUSD` describe the local day the snapshot was generated; once the app stops
    /// publishing, a snapshot from an earlier local day must not be rendered as "today".
    public func isFromSameDay(as now: Date, calendar: Calendar = .current) -> Bool {
        todayIsLocalDay && calendar.isDate(generatedAt, inSameDayAs: now)
    }

    /// Cost text for the widget today line. A nil result means there is no cost to show.
    public static func todayCostText(knownCost: Double?, estimated: Bool, unpricedTokens: Int) -> String? {
        let unpriced = max(0, unpricedTokens)
        let finiteCost = knownCost.flatMap { $0.isFinite ? $0 : nil }
        let usableCost = max(0, finiteCost ?? 0)
        let prefix = estimated ? "~" : ""
        if unpriced > 0 {
            guard usableCost > 0 else { return "Pricing unavailable" }
            if usableCost < 0.005 { return "\(prefix)<$0.01+" }
            return "\(prefix)$\(String(format: "%.2f", usableCost))+"
        }
        guard finiteCost != nil else { return nil }
        return "\(prefix)$\(String(format: "%.2f", usableCost))"
    }
}

public struct WidgetSnapshotRow: Codable, Sendable, Equatable, Identifiable {
    public var providerId: String
    public var shortName: String
    public var code: String
    public var dotColor: UInt32
    public var fiveHourPercent: Int?
    public var weeklyPercent: Int?
    public var idle: Bool
    /// 週窗讀數時間(Claude / Cursor / Antigravity 列);widget 在 render 時依 `now` 決定是否顯示「as of …」。
    public var weeklyAsOf: Date?
    /// Grok has no official quota meter on the weekly column.
    public var weeklyEstimated: Bool
    /// Weekly confidence was `.stale` (excluded from live urgency pool).
    public var weeklyStaleConfidence: Bool
    /// Non-official five-hour reading (`LimitWindowState.confidence == .estimated`).
    public var fiveHourEstimated: Bool
    /// Five-hour confidence was `.stale` (excluded from live urgency pool).
    public var fiveHourStaleConfidence: Bool
    /// Publisher marks weekly/monthly-only chrome (Grok, Cursor plan, Argon); widget must not reserve a 5h column.
    public var hidesFiveHourMeter: Bool
    /// Window reset times (small widget "resets in …"); nil when the source gives none.
    public var fiveHourResetAt: Date?
    public var weeklyResetAt: Date?

    public var id: String { providerId }

    public init(
        providerId: String,
        shortName: String,
        code: String,
        dotColor: UInt32,
        fiveHourPercent: Int?,
        weeklyPercent: Int?,
        idle: Bool,
        weeklyAsOf: Date? = nil,
        weeklyEstimated: Bool = false,
        weeklyStaleConfidence: Bool = false,
        fiveHourEstimated: Bool = false,
        fiveHourStaleConfidence: Bool = false,
        hidesFiveHourMeter: Bool = false,
        fiveHourResetAt: Date? = nil,
        weeklyResetAt: Date? = nil
    ) {
        self.providerId = providerId
        self.shortName = shortName
        self.code = code
        self.dotColor = dotColor
        self.fiveHourPercent = fiveHourPercent
        self.weeklyPercent = weeklyPercent
        self.idle = idle
        self.weeklyAsOf = weeklyAsOf
        self.weeklyEstimated = weeklyEstimated
        self.weeklyStaleConfidence = weeklyStaleConfidence
        self.fiveHourEstimated = fiveHourEstimated
        self.fiveHourStaleConfidence = fiveHourStaleConfidence
        self.hidesFiveHourMeter = hidesFiveHourMeter
        self.fiveHourResetAt = fiveHourResetAt
        self.weeklyResetAt = weeklyResetAt
    }

    private enum CodingKeys: String, CodingKey {
        case providerId, shortName, code, dotColor, fiveHourPercent, weeklyPercent, idle, weeklyAsOf
        case weeklyEstimated, weeklyStaleConfidence, fiveHourEstimated, fiveHourStaleConfidence, hidesFiveHourMeter
        case fiveHourResetAt, weeklyResetAt
    }

    /// Single week/month column in the widget (no 5h slot, no empty bar track).
    /// Only for weekly/monthly-only providers; a missing 5h value elsewhere keeps its "–" slot.
    public var widgetSinglePeriodColumn: Bool {
        hidesFiveHourMeter || LimitMeterChrome.skipsFiveHourMeter(providerId)
    }

    /// Spoken name of the weekly column: Cursor's plan quota is monthly, everything else weekly.
    public var periodWindowName: String {
        CursorChromeDisplay.usesMonthlyOnlyMeter(providerId) ? "month" : "week"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providerId = try c.decode(String.self, forKey: .providerId)
        shortName = try c.decode(String.self, forKey: .shortName)
        code = try c.decode(String.self, forKey: .code)
        dotColor = try c.decode(UInt32.self, forKey: .dotColor)
        fiveHourPercent = try c.decodeIfPresent(Int.self, forKey: .fiveHourPercent)
        weeklyPercent = try c.decodeIfPresent(Int.self, forKey: .weeklyPercent)
        idle = try c.decode(Bool.self, forKey: .idle)
        weeklyAsOf = try c.decodeIfPresent(Date.self, forKey: .weeklyAsOf)
        weeklyEstimated = try c.decodeIfPresent(Bool.self, forKey: .weeklyEstimated) ?? false
        weeklyStaleConfidence = try c.decodeIfPresent(Bool.self, forKey: .weeklyStaleConfidence) ?? false
        fiveHourEstimated = try c.decodeIfPresent(Bool.self, forKey: .fiveHourEstimated) ?? false
        fiveHourStaleConfidence = try c.decodeIfPresent(Bool.self, forKey: .fiveHourStaleConfidence) ?? false
        hidesFiveHourMeter = try c.decodeIfPresent(Bool.self, forKey: .hidesFiveHourMeter) ?? false
        fiveHourResetAt = try c.decodeIfPresent(Date.self, forKey: .fiveHourResetAt)
        weeklyResetAt = try c.decodeIfPresent(Date.self, forKey: .weeklyResetAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(providerId, forKey: .providerId)
        try c.encode(shortName, forKey: .shortName)
        try c.encode(code, forKey: .code)
        try c.encode(dotColor, forKey: .dotColor)
        try c.encodeIfPresent(fiveHourPercent, forKey: .fiveHourPercent)
        try c.encodeIfPresent(weeklyPercent, forKey: .weeklyPercent)
        try c.encode(idle, forKey: .idle)
        try c.encodeIfPresent(weeklyAsOf, forKey: .weeklyAsOf)
        if weeklyEstimated { try c.encode(true, forKey: .weeklyEstimated) }
        if weeklyStaleConfidence { try c.encode(true, forKey: .weeklyStaleConfidence) }
        if fiveHourEstimated { try c.encode(true, forKey: .fiveHourEstimated) }
        if fiveHourStaleConfidence { try c.encode(true, forKey: .fiveHourStaleConfidence) }
        if hidesFiveHourMeter { try c.encode(true, forKey: .hidesFiveHourMeter) }
        try c.encodeIfPresent(fiveHourResetAt, forKey: .fiveHourResetAt)
        try c.encodeIfPresent(weeklyResetAt, forKey: .weeklyResetAt)
    }

    /// a11y/age text for a stale weekly value; nil when the weekly value is live or absent.
    public func weeklyStaleLabel(now: Date) -> String? {
        guard let observed = weeklyAsOf, weeklyPercent != nil else { return nil }
        let age = now.timeIntervalSince(observed)
        if age < 0 { return "stale" }
        return StatuslineAge.asOfLabel(observedAt: observed, now: now)
    }

    /// Period-window stale detail for widget copy/a11y (observation age or reset expiry).
    public func periodStaleDetail(now: Date) -> String? {
        if weeklyStaleConfidence, weeklyPercent != nil {
            if let reset = weeklyResetAt, now >= reset { return "past reset" }
            return "stale"
        }
        if let label = weeklyStaleLabel(now: now) { return label }
        if let reset = weeklyResetAt, weeklyPercent != nil, now >= reset {
            return "past reset"
        }
        return nil
    }

    /// Five-hour stale detail (confidence or reset expiry).
    public func fiveHourStaleLabel(now: Date) -> String? {
        guard fiveHourPercent != nil, !widgetSinglePeriodColumn else { return nil }
        if fiveHourStaleConfidence {
            if let reset = fiveHourResetAt, now >= reset { return "past reset" }
            return "stale"
        }
        guard let reset = fiveHourResetAt, now >= reset else { return nil }
        return "past reset"
    }

    public func isWeeklyStale(now: Date) -> Bool {
        if weeklyStaleConfidence, weeklyPercent != nil { return true }
        if let reset = weeklyResetAt, weeklyPercent != nil, now >= reset { return true }
        return weeklyStaleLabel(now: now) != nil
    }

    /// Frozen snapshot five-hour reading after its reset time must not compete as live urgency.
    public func isFiveHourStale(now: Date) -> Bool {
        guard fiveHourPercent != nil, !widgetSinglePeriodColumn else { return false }
        if fiveHourStaleConfidence { return true }
        guard let reset = fiveHourResetAt else { return false }
        return now >= reset
    }

    /// Hero detail when the chosen urgent reading is stale (matches the urgent window, not the other column).
    public func urgentStaleDetail(window: WidgetUrgentLimit.Window, now: Date) -> String? {
        switch window {
        case .fiveHour: return fiveHourStaleLabel(now: now)
        case .period: return periodStaleDetail(now: now)
        }
    }

    /// Providers whose weekly column can age out while the widget re-renders on a frozen JSON snapshot.
    static func carryWeeklyObservation(providerId: String, weeklyPercent: Int?) -> Bool {
        guard weeklyPercent != nil else { return false }
        return ClaudeScopedDisplay.isClaudeChromeId(providerId)
            || AntigravityQuotaDisplay.isQuotaChromeId(providerId)
            || CursorQuotaDisplay.isQuotaChromeId(providerId)
            || providerId == "grok-code"
    }
}

public struct WidgetCreditRow: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var shortName: String
    public var dotColor: UInt32
    /// Primary value, e.g. `169 CU`.
    public var primary: String
    /// Secondary detail, e.g. `6.73/hr · 1 active`.
    public var secondary: String?

    public init(id: String, shortName: String, dotColor: UInt32, primary: String, secondary: String?) {
        self.id = id
        self.shortName = shortName
        self.dotColor = dotColor
        self.primary = primary
        self.secondary = secondary
    }
}

public enum WidgetSnapshotPaths {
    public static let appGroupID = "group.dev.aipetusage.app"
    public static let fileName = "widget-snapshot.json"

    public static func appGroupContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    public static func appGroupFileURL() -> URL? {
        appGroupContainerURL()?.appendingPathComponent(fileName, isDirectory: false)
    }

    /// Mirror in Application Support (main app, diagnostics, CLI).
    public static func supportFileURL() -> URL {
        AppPaths.dataDirectory().appendingPathComponent(fileName, isDirectory: false)
    }

    /// Refuse symlinks / wrong-owner paths under the shared mirror root.
    static func sharedPathOwnedByCurrentUser(_ url: URL) -> Bool {
        SharedMirrorGate.sharedPathOwnedByCurrentUser(url)
    }

    /// Personal / ad-hoc builds: sandboxed widget can read this (see widget appex entitlements).
    public static func sharedFileURL() -> URL {
        URL(fileURLWithPath: SharedMirrorGate.snapshotFilePath(), isDirectory: false)
    }

    static func writeSharedMirror(_ snapshot: WidgetSnapshot) {
        guard let ctx = SharedMirrorGate.prepareWriteContext(),
              let data = try? AtomicJSON.encoder().encode(snapshot) else { return }
        _ = SharedMirrorGate.writeSnapshotJSON(data, dirPath: ctx.uidDirPath, dirIdentity: ctx.dirIdentity)
    }
}

public enum WidgetSnapshotStore {
    /// Set when the widget appex runs App Sandbox (typical gallery builds).
    static var widgetExtensionRunsInSandbox: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// Empty values count as unset, matching `AppPaths.dataDirectory()` and `SharedMirrorGate.rootPath`.
    /// `AIPET_DATA_DIR` alone: read/write only under that data dir (no App Group / production Shared mirror).
    /// `AIPET_SHARED_MIRROR_ROOT`: test/shared path replaces production mirror (optional with `AIPET_DATA_DIR`).
    private static var usesIsolatedDataDirectory: Bool {
        !(ProcessInfo.processInfo.environment["AIPET_DATA_DIR"] ?? "").isEmpty
    }

    private static var usesSharedMirrorOverride: Bool {
        !(ProcessInfo.processInfo.environment["AIPET_SHARED_MIRROR_ROOT"] ?? "").isEmpty
    }

    /// Any isolation override keeps both reads and writes off the production App Group.
    static var usesAppGroup: Bool {
        !(usesIsolatedDataDirectory || usesSharedMirrorOverride)
    }

    /// Production `/Users/Shared/…` mirror — skipped when only `AIPET_DATA_DIR` isolates tests/CLI.
    private static var includesSharedMirrorIO: Bool {
        !usesIsolatedDataDirectory || usesSharedMirrorOverride
    }

    /// Write to App Support; App Group when available and not isolated; `/Users/Shared/…` mirror unless only `AIPET_DATA_DIR` isolates.
    public static func write(_ snapshot: WidgetSnapshot) {
        try? AtomicJSON.write(snapshot, to: WidgetSnapshotPaths.supportFileURL())
        if usesAppGroup, let group = WidgetSnapshotPaths.appGroupFileURL() {
            try? AtomicJSON.write(snapshot, to: group)
        }
        if includesSharedMirrorIO {
            WidgetSnapshotPaths.writeSharedMirror(snapshot)
        }
    }

    public static func read() -> WidgetSnapshot? {
        read(from: WidgetReadContext.default)
    }

    /// Sandbox widget extensions cannot see the host app's Application Support; personal (ad-hoc)
    /// builds are unsandboxed and should prefer the shared JSON next to the ledger.
    public enum WidgetReadContext {
        case `default`
        case widgetExtension

        var candidateURLs: [URL] {
            switch self {
            case .default:
                return Self.readCandidateURLs(includeSupport: true)
            case .widgetExtension:
                return Self.readCandidateURLs(
                    includeSupport: !WidgetSnapshotStore.widgetExtensionRunsInSandbox)
            }
        }

        private static func readCandidateURLs(includeSupport: Bool) -> [URL] {
            var list: [URL] = []
            if WidgetSnapshotStore.usesAppGroup, let group = WidgetSnapshotPaths.appGroupFileURL() {
                list.append(group)
            }
            if WidgetSnapshotStore.includesSharedMirrorIO {
                list.append(WidgetSnapshotPaths.sharedFileURL())
            }
            if includeSupport {
                list.append(WidgetSnapshotPaths.supportFileURL())
            }
            return list
        }
    }

    public static func read(from context: WidgetReadContext) -> WidgetSnapshot? {
        var best: WidgetSnapshot?
        for url in context.candidateURLs {
            guard let snap = decodeSnapshot(at: url) else { continue }
            if let best, snap.generatedAt <= best.generatedAt { continue }
            best = snap
        }
        return best
    }

    private static func decodeSnapshot(at url: URL) -> WidgetSnapshot? {
        let isShared = url.path.hasPrefix(SharedMirrorGate.rootPath + "/")
        if isShared {
            guard WidgetSnapshotPaths.sharedPathOwnedByCurrentUser(url.deletingLastPathComponent()),
                  url.path == SharedMirrorGate.snapshotFilePath(),
                  let data = SharedMirrorGate.readSnapshotJSON() else { return nil }
            return try? AtomicJSON.decoder().decode(WidgetSnapshot.self, from: data)
        }
        return AtomicJSON.read(WidgetSnapshot.self, from: url)
    }

    public static func isPopulated(_ snap: WidgetSnapshot) -> Bool {
        snap.generatedAt != .distantPast
            && (!snap.rows.isEmpty || !snap.creditRows.isEmpty || snap.todayTokens > 0)
    }
}

/// Rows for the macOS widget (Codex · Claude · Antigravity · Grok · OpenCode · Cursor).
public enum WidgetSnapshotBuilder {
    /// Display order of provider chrome ids in the widget (ids not listed sort after, by id).
    public static let preferredProviderOrder: [String] = [
        "codex",
        "claude-code",
        "claude-code-fable",
        "antigravity-gemini",
        "antigravity-claude-gpt",
        "antigravity-argon",
        "grok-code",
        "opencode",
        "cursor-ide",
        "cursor-ide-auto",
        "cursor-ide-api",
    ]

    public static func build(
        dashboard: DashboardState,
        limitStates: [ProviderLimitState],
        enabledProviders: Set<String>,
        colabCreditsEnabled: Bool = false,
        colabSnapshot: ColabCreditsSnapshot? = nil,
        maxRows: Int = 12
    ) -> WidgetSnapshot {
        let rowCap = max(0, maxRows)
        let names = Dictionary(
            dashboard.snapshots.map { ($0.providerId, $0.displayName) },
            uniquingKeysWith: { _, latest in latest }
        )

        let states = limitStates.filter { st in
            let root = rootProviderId(st.providerId)
            return enabledProviders.contains(root) || enabledProviders.contains(st.providerId)
        }

        func intPercent(_ p: Double?) -> Int? {
            guard let p, p.isFinite else { return nil }
            let clamped = min(100, max(0, p))
            return Int(clamped.rounded(.toNearestOrAwayFromZero))
        }

        var rows: [WidgetSnapshotRow] = []
        var seenProviderIds = Set<String>()
        for st in states {
            let display = names[st.providerId] ?? st.providerId
            // Grok 只用 weekly 欄;5h 永不發佈,且不發佈 credits meter。
            let monthlyOnly = LimitMeterChrome.skipsFiveHourMeter(st.providerId)
            let five: Int? = monthlyOnly || st.fiveHour.confidence == .unknown
                ? nil : intPercent(st.fiveHour.usedPercent)
            let week: Int? = st.weekly.confidence == .unknown ? nil : intPercent(st.weekly.usedPercent)
            if five == nil, week == nil { continue }
            // 同一 provider 重複的 state:一個 provider 只佔一個 row(避免重複 id 佔掉 row cap)。
            // 第一個有數字的勝出。
            guard seenProviderIds.insert(st.providerId).inserted else { continue }
            let meta = WidgetProviderChrome.meta(for: st.providerId, displayName: display)
            let row = WidgetSnapshotRow(
                providerId: st.providerId,
                shortName: meta.shortName,
                code: meta.code,
                dotColor: meta.dotColor,
                fiveHourPercent: five,
                weeklyPercent: week,
                idle: false,
                weeklyAsOf: WidgetSnapshotRow.carryWeeklyObservation(providerId: st.providerId, weeklyPercent: week)
                    ? st.weekly.observedAt : nil,
                weeklyEstimated: st.weekly.confidence == .estimated && week != nil,
                weeklyStaleConfidence: week != nil && st.weekly.confidence == .stale,
                fiveHourEstimated: five != nil && st.fiveHour.confidence == .estimated,
                fiveHourStaleConfidence: five != nil && st.fiveHour.confidence == .stale,
                hidesFiveHourMeter: monthlyOnly,
                fiveHourResetAt: five == nil ? nil : st.fiveHour.resetAt,
                weeklyResetAt: week == nil ? nil : st.weekly.resetAt
            )
            rows.append(row)
        }

        rows.sort {
            let ai = orderIndex(preferredProviderOrder, $0.providerId)
            let bi = orderIndex(preferredProviderOrder, $1.providerId)
            if ai != bi { return ai < bi }
            return $0.providerId < $1.providerId
        }
        if rows.count > rowCap {
            rows = Array(rows.prefix(rowCap))
        }

        var creditRows: [WidgetCreditRow] = []
        if colabCreditsEnabled, let snap = colabSnapshot {
            let bal = ColabCreditsStatus.fmtUnits(snap.balanceUnits)
            let rate = ColabCreditsStatus.fmtUnits(snap.consumptionRatePerHour)
            // Widget columns are 30pt like 5h/wk — keep strings short; menu bar keeps full detail.
            creditRows.append(WidgetCreditRow(
                id: "colab",
                shortName: "Colab",
                dotColor: 0xF9AB00,
                primary: "\(bal)CU",
                secondary: "\(rate)/h"
            ))
        }

        let cost = dashboard.todayCost
        // Known when at least one enabled provider read its local data. No enabled provider → unknown.
        // Partial failure stays known (one provider read, another failed), as the app's own total does.
        // ProviderStatus cases: .healthy/.warning/.exhausted/.stale = read; .unavailable/.error/.noData = not read.
        // .noData means no retained local event: the coordinator sets it when `newestRetainedEvent` is nil, and the
        // limit engine's warning is .noData only without a retained event or reading (LimitEngine `deriveWarning`).
        // A provider that read logs but has zero tokens today is .healthy/.stale, so it stays known.
        let todayTokensKnown = dashboard.snapshots.contains { snapshot in
            let root = rootProviderId(snapshot.providerId)
            guard enabledProviders.contains(snapshot.providerId) || enabledProviders.contains(root) else { return false }
            switch snapshot.status {
            case .healthy, .warning, .exhausted, .stale:
                return true
            case .unavailable, .error, .noData:
                return false
            }
        }
        return WidgetSnapshot(
            generatedAt: dashboard.generatedAt,
            todayTokens: dashboard.todayTotals.total,
            todayCostUSD: cost.knownUSD.isFinite ? cost.knownUSD : nil,
            todayCostIsEstimated: cost.isEstimated,
            rows: rows,
            creditRows: creditRows,
            todayUnpricedTokens: max(0, cost.unknownModelTokens),
            todayTokensKnown: todayTokensKnown
        )
    }

    private static func rootProviderId(_ id: String) -> String {
        if id.hasPrefix("antigravity") { return "antigravity" }
        if id.hasPrefix("claude-code") { return "claude-code" }
        if id.hasPrefix("cursor-ide") { return "cursor-ide" }
        return id
    }

    private static func orderIndex(_ order: [String], _ id: String) -> Int {
        order.firstIndex(of: id) ?? order.count
    }
}

/// Widget-local provider chrome (mirrors ProviderBrand).
enum WidgetProviderChrome {
    struct Meta {
        let shortName: String
        let code: String
        let dotColor: UInt32
    }

    static func meta(for providerId: String, displayName: String) -> Meta {
        switch providerId {
        case "codex":
            return Meta(shortName: "Codex", code: "CX", dotColor: 0x3B82F6)
        case "claude-code":
            return Meta(shortName: "Claude", code: "CC", dotColor: 0xE8823A)
        case "claude-code-fable":
            return Meta(shortName: "Claude Fable", code: "Fb", dotColor: 0xE8823A)
        case "grok-code":
            return Meta(shortName: "Grok", code: "GK", dotColor: 0x2E3138)
        case "opencode":
            return Meta(shortName: "OpenCode", code: "OC", dotColor: 0xCA8A04)
        case "antigravity-gemini":
            return Meta(shortName: "AG Gemini", code: "Gm", dotColor: 0x8B5CF6)
        case "antigravity-claude-gpt":
            return Meta(shortName: "AG Claude/GPT", code: "3P", dotColor: 0x8B5CF6)
        case "antigravity-argon":
            return Meta(shortName: "AG Argon", code: "Ar", dotColor: 0x8B5CF6)
        case "cursor-ide":
            return Meta(shortName: "Cursor", code: "CU", dotColor: 0x1E1E1E)
        case "cursor-ide-auto":
            return Meta(shortName: "Cursor", code: "C1", dotColor: 0x1E1E1E)
        case "cursor-ide-api":
            return Meta(shortName: "Cursor Other", code: "C3", dotColor: 0x1E1E1E)
        default:
            if providerId.hasPrefix("antigravity") {
                return Meta(shortName: "Antigravity", code: "AG", dotColor: 0x8B5CF6)
            }
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? providerId : trimmed
            let code = String(name.prefix(2)).uppercased()
            return Meta(shortName: name, code: code.isEmpty ? "?" : code, dotColor: 0x9AA1AB)
        }
    }
}
/// The single limit closest to running out (small widget hero).
public struct WidgetUrgentLimit: Equatable, Sendable {
    public enum Window: Equatable, Sendable { case fiveHour, period }
    public var row: WidgetSnapshotRow
    public var window: Window
    public var percent: Int
    public var resetAt: Date?
    public var estimated: Bool
    /// Urgent reading is stale (observation age or past reset); used when no live reading wins.
    public var stale: Bool

    /// Short window tag: `5h`, `wk`, or `mo` (Cursor plan quota).
    public var windowTag: String {
        switch window {
        case .fiveHour: return "5h"
        case .period: return row.periodWindowName == "month" ? "mo" : "wk"
        }
    }
}

extension WidgetSnapshot {
    /// Live (and stale) window readings per row; idle rows contribute nothing.
    static func urgentCandidates(_ row: WidgetSnapshotRow, now: Date) -> [WidgetUrgentLimit] {
        guard !row.idle else { return [] }
        var out: [WidgetUrgentLimit] = []
        if !row.widgetSinglePeriodColumn, let p = row.fiveHourPercent {
            out.append(WidgetUrgentLimit(row: row, window: .fiveHour, percent: min(100, max(0, p)),
                                         resetAt: row.fiveHourResetAt, estimated: row.fiveHourEstimated,
                                         stale: row.isFiveHourStale(now: now)))
        }
        if let p = row.weeklyPercent {
            out.append(WidgetUrgentLimit(row: row, window: .period, percent: min(100, max(0, p)),
                                         resetAt: row.weeklyResetAt, estimated: row.weeklyEstimated,
                                         stale: row.isWeeklyStale(now: now)))
        }
        return out
    }

    /// Highest percent wins; ties → earlier reset (nil last) → earlier row. Stale readings
    /// (observation age or past reset) count only when no live reading exists. nil when no row has a reading.
    public func mostUrgentLimit(now: Date) -> WidgetUrgentLimit? {
        let all = rows.flatMap { Self.urgentCandidates($0, now: now) }
        let live = all.filter { !$0.stale }
        let pool = live.isEmpty ? all : live
        var best: WidgetUrgentLimit?
        for c in pool {
            guard let b = best else { best = c; continue }
            if c.percent != b.percent {
                if c.percent > b.percent { best = c }
                continue
            }
            switch (c.resetAt, b.resetAt) {
            case let (cr?, br?) where cr < br: best = c
            case (_?, nil): best = c
            default: break
            }
        }
        return best
    }

    /// Other providers (not windows) with a live reading at or above `threshold`.
    public func otherProvidersNear(limit: WidgetUrgentLimit, threshold: Int = 80, now: Date) -> Int {
        rows.filter { $0.providerId != limit.row.providerId }
            .filter { row in
                Self.urgentCandidates(row, now: now).contains { !$0.stale && $0.percent >= threshold }
            }
            .count
    }
}

extension WidgetSnapshot {
    /// Header legend naming the columns actually on screen: `5h · wk · mo`, `wk · mo`, `5h · ~wk`, …
    /// Idle rows show no values, so they don't add a column name. Falls back to `wk` when nothing shows.
    public var legendCaption: String {
        let active = rows.filter { !$0.idle }
        func tag(_ name: String, _ short: String) -> String? {
            let hits = active.filter { $0.periodWindowName == name }
            guard !hits.isEmpty else { return nil }
            return (hits.contains(where: \.weeklyEstimated) ? "~" : "") + short
        }
        var parts: [String] = []
        if active.contains(where: { !$0.widgetSinglePeriodColumn }) { parts.append("5h") }
        if let wk = tag("week", "wk") { parts.append(wk) }
        if let mo = tag("month", "mo") { parts.append(mo) }
        return parts.isEmpty ? "wk" : parts.joined(separator: " · ")
    }
}
