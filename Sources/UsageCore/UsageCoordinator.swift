import Foundation

// MARK: - UI / 報告所需的彙整狀態(不可變值型別,跨 actor 傳遞)

public struct ProviderDaySummary: Codable, Sendable, Identifiable {
    public var providerId: String
    public var displayName: String
    public var tokens: TokenBreakdown
    public var cost: CostResult

    public var id: String { providerId }

    public init(providerId: String, displayName: String, tokens: TokenBreakdown, cost: CostResult) {
        self.providerId = providerId
        self.displayName = displayName
        self.tokens = tokens
        self.cost = cost
    }
}

/// Today's usage on the **UTC** day, for the L0 surfaces only (menu usage strip, widget today line,
/// `aipet usage --json`). Everything else in `DashboardState` uses the local day.
public struct TodayUTCTotals: Sendable, Equatable {
    public var totals: TokenBreakdown
    public var cost: CostResult
    public var tokensByProvider: [String: TokenBreakdown]
    public static let zero = TodayUTCTotals(totals: .zero, cost: .zero, tokensByProvider: [:])
    public init(totals: TokenBreakdown, cost: CostResult, tokensByProvider: [String: TokenBreakdown]) {
        self.totals = totals
        self.cost = cost
        self.tokensByProvider = tokensByProvider
    }
}

/// Fable use in Claude Code over the last 7 days, from the local logs. Not a limit: there is no percentage.
public struct FableWeekUsage: Sendable, Equatable {
    public var tokens = TokenBreakdown.zero
    public var cost = CostResult.zero
}

public struct DashboardState: Sendable {
    public var generatedAt: Date
    public var snapshots: [UsageSnapshot]
    public var limitStates: [ProviderLimitState]
    /// provider-reported limits 的四態載體(與 `limitStates` 平行、同 providerId 鍵;usage ≠ limits split)。
    public var reportedLimits: [ProviderReportedLimits]
    public var todayTotals: TokenBreakdown
    public var todayCost: CostResult
    public var todayByProvider: [ProviderDaySummary]
    /// UTC-day totals for the L0 surfaces; `todayTotals` / `todayCost` / `todayByProvider` are local-day.
    public var todayUTC: TodayUTCTotals
    public var burnRateTokensPerHour: Double
    public var burnCostPerHour: Double
    public var hourly: [HourBucket]
    public var topProjects: [ProjectSummary]
    public var models: [ModelUsageSummary]
    public var dataQuality: [String]
    public var lastRefreshAt: Date?
    /// Official multi-bucket quota from `agy /usage` (Gemini / Claude+GPT).
    public var antigravityQuota: AntigravityQuotaSnapshot?
    /// nil when Claude Code is off.
    public var fableWeek: FableWeekUsage?
    /// `false` when `dashboard(todayChrome: false)` omitted chart slices; carry-forward uses `preservingTodayAnalytics`.
    public var todayAnalyticsIncluded: Bool
    /// Charts were copied from a prior dashboard (eligible as carry source on the next lite refresh).
    public var todayChartsCarriedForward: Bool

    /// 分享安全:GUI「Data quality」清單顯示用。每則過 fail-closed allowlist(`safeDataQuality`),
    /// 絕不外洩路徑/原始錯誤/絕對時間。原文 `dataQuality` 保留給 CLI `aipet status --full` 與報告 sink。
    public var shareSafeDataQuality: [String] {
        dataQuality.map(PrivacyRedaction.safeDataQuality)
    }

    public static let empty = DashboardState(
        generatedAt: .distantPast, snapshots: [], limitStates: [], reportedLimits: [], todayTotals: .zero,
        todayCost: .zero, todayByProvider: [], burnRateTokensPerHour: 0, burnCostPerHour: 0,
        hourly: [], topProjects: [], models: [], dataQuality: [], lastRefreshAt: nil,
        antigravityQuota: nil, todayAnalyticsIncluded: true, todayChartsCarriedForward: false
    )

    public init(generatedAt: Date, snapshots: [UsageSnapshot], limitStates: [ProviderLimitState],
                reportedLimits: [ProviderReportedLimits] = [],
                todayTotals: TokenBreakdown, todayCost: CostResult, todayByProvider: [ProviderDaySummary],
                burnRateTokensPerHour: Double, burnCostPerHour: Double, hourly: [HourBucket],
                topProjects: [ProjectSummary], models: [ModelUsageSummary],
                dataQuality: [String], lastRefreshAt: Date?,
                antigravityQuota: AntigravityQuotaSnapshot? = nil,
                todayAnalyticsIncluded: Bool = true, todayChartsCarriedForward: Bool = false,
                todayUTC: TodayUTCTotals = .zero, fableWeek: FableWeekUsage? = nil) {
        self.generatedAt = generatedAt
        self.snapshots = snapshots
        self.limitStates = limitStates
        self.reportedLimits = reportedLimits
        self.todayTotals = todayTotals
        self.todayCost = todayCost
        self.todayByProvider = todayByProvider
        self.todayUTC = todayUTC
        self.fableWeek = fableWeek
        self.burnRateTokensPerHour = burnRateTokensPerHour
        self.burnCostPerHour = burnCostPerHour
        self.hourly = hourly
        self.topProjects = topProjects
        self.models = models
        self.dataQuality = dataQuality
        self.lastRefreshAt = lastRefreshAt
        self.antigravityQuota = antigravityQuota
        self.todayAnalyticsIncluded = todayAnalyticsIncluded
        self.todayChartsCarriedForward = todayChartsCarriedForward
    }

    /// Menu-bar / FSEvents path keeps prior Today-tab charts when `todayChrome` was skipped on refresh.
    /// Ingest + limits + snapshots in `fresh` are always authoritative; chart slices are optional carry-forward only.
    public func preservingTodayAnalytics(from previous: DashboardState) -> DashboardState {
        guard !todayAnalyticsIncluded else { return self }
        let chartsFromPrior = previous.todayAnalyticsIncluded || previous.todayChartsCarriedForward
        guard chartsFromPrior else { return self }
        guard Calendar.current.isDate(generatedAt, inSameDayAs: previous.generatedAt) else { return self }
        guard todayTotals.total > 0 else { return self }
        var d = self
        d.hourly = previous.hourly
        d.topProjects = previous.topProjects
        d.models = previous.models
        d.todayChartsCarriedForward = true
        return d
    }
}

public struct RefreshOutcome: Sendable {
    public var transitions: [LimitTransition]
    public var dashboard: DashboardState
    public var insertedEvents: Int
    /// 另一個行程(app ↔ CLI)正持有資料鎖,本次刷新未執行寫入。
    public var skipped: Bool
    public init(transitions: [LimitTransition], dashboard: DashboardState, insertedEvents: Int,
                skipped: Bool = false) {
        self.transitions = transitions
        self.dashboard = dashboard
        self.insertedEvents = insertedEvents
        self.skipped = skipped
    }
}

public enum ReportKind: Sendable {
    case today
    case range(DateInterval, title: String)
}

/// Projects 分頁的投影。Usage-M3 B 起**不再**含 global model aggregation(`models` 欄位連同其 walk 一併移除,
/// 移到獨立的 `ModelPageData` / `modelPage`);page-build = 2 walks(totals + `projectSummariesWithModels`)。
public struct ProjectPageData: Sendable {
    public var range: DateInterval
    public var projects: [ProjectSummary]
    public var totals: TokenBreakdown
    public var cost: CostResult
    /// Usage-M2b:per-project 的模型明細,鍵同 `projectSummaries`(`projectId ?? "(unknown project)"`),
    /// 與 `projects` 1:1 對齊。於 page-build 一次建好(`projectSummariesWithModels`,同一趟 walk),
    /// 隨 page 的快取/reload 生命週期。popover/hover 只讀此切片,絕不重掃或呼叫 coordinator(§10)。
    public var projectModels: [String: [ModelUsageSummary]]
    /// 內容身分(= projectPage 快取鍵在頁面上的投影):`(revision, pricingStamp, range)` 唯一決定本頁內容
    /// (頁面 = f(revision, range, pricingStamp))。UI 以此當「資料是否變了」的**忠實**訊號(非弱 count
    /// fingerprint):任何 tokens/cost/order 變動 → revision 進位;價變 → pricingStamp 進位;換 range → range 變。
    /// 供 Usage-M3 A1 hover controller 在頁面重載時重取 preview 切片,避免 same-shape 換料時展示舊數字。
    public var revision: UInt64
    public var pricingStamp: UInt64
}

public extension ProjectPageData {
    /// Usage-M2b popover/hover 的**唯一**讀取路徑(§9.3 n7 / §10:互動時零 coordinator/page lookup):
    /// 讀已建好的切片,**miss → 空陣列**,絕不 fetch/scan。這是「interaction 只消費既建投影」的契約據點。
    func projectModelRows(forKey key: String) -> [ModelUsageSummary] { projectModels[key] ?? [] }
}

/// Usage-M3 B:Models 分頁(獨立 tab、**自有** range)的投影。page-build = **恰一趟** event walk(`modelSummaries`);
/// `totals` / `cost` 由列加總得出(每個事件恰歸一列 ⇒ 列和 = 事件和),不另掃。與 `ProjectPageData` 各持
/// 自己的快取槽與鍵 `(revision, pricingStamp, start, end)`(`cachedModelPage`),兩分頁換 range 互不干擾。
public struct ModelPageData: Sendable {
    public var range: DateInterval
    /// 已依 M2a §2 全序排好(provider 總量降序 → providerId → 組內 total 降序 → unattributed 殿後 → modelId);
    /// provider 因此連續,UI 的 within-provider share 直接按連續段分母。
    public var models: [ModelUsageSummary]
    public var totals: TokenBreakdown
    public var cost: CostResult
    /// 內容身分(同 `ProjectPageData.revision/pricingStamp` 語意):`(revision, pricingStamp, range)` 唯一決定本頁內容。
    public var revision: UInt64
    public var pricingStamp: UInt64
}

/// Trends 分頁 / 熱圖所需的聚合(純本機、跨 actor 傳遞的不可變值)。
public struct TrendsData: Sendable {
    public var rangeDays: Int
    public var startDay: Date          // 範圍第一天(本地日午夜)
    public var endDay: Date            // 今天(本地日午夜)
    public var daily: [DayBucket]      // 範圍內有用量的日,依日升序
    public var streak: UsageStreak
    public var thisWeekTokens: Int     // 最近 7 天
    public var lastWeekTokens: Int     // 前一個 7 天
    /// False when retention cuts into the previous 7 days: `lastWeekTokens` is then partial, not comparable.
    public var lastWeekComplete: Bool

    public init(rangeDays: Int, startDay: Date, endDay: Date, daily: [DayBucket],
                streak: UsageStreak, thisWeekTokens: Int, lastWeekTokens: Int, lastWeekComplete: Bool = true) {
        self.rangeDays = rangeDays
        self.startDay = startDay
        self.endDay = endDay
        self.daily = daily
        self.streak = streak
        self.thisWeekTokens = thisWeekTokens
        self.lastWeekTokens = lastWeekTokens
        self.lastWeekComplete = lastWeekComplete
    }
}

/// What to watch for changes. `providersByTrigger` maps a folder (everything below it) or a single file to the providers
/// that read it, so a change only re-reads those.
public struct WatchPlan: Equatable, Sendable {
    public var dirs: [String]
    public var providersByTrigger: [String: Set<String>]
    /// 至少一個 provider 已啟用(false ⇒ 呼叫端維持快速輪詢)。
    public var allEnabledRootsWatched: Bool

    public init(dirs: [String], providersByTrigger: [String: Set<String>], allEnabledRootsWatched: Bool) {
        self.dirs = dirs
        self.providersByTrigger = providersByTrigger
        self.allEnabledRootsWatched = allEnabledRootsWatched
    }

    /// Providers affected by these paths; empty = none of ours (for example a file this app wrote itself).
    public func providers(changed paths: [String]) -> Set<String> {
        providersByTrigger.reduce(into: Set<String>()) { result, entry in
            if paths.contains(where: { $0 == entry.key || $0.hasPrefix(entry.key + "/") }) { result.formUnion(entry.value) }
        }
    }
}

// MARK: - 協調器

/// 串起 adapters → 帳本 → 限額引擎,對 UI/CLI 提供單一入口。
/// 每個 adapter 獨立失敗(規格要求),不會拖垮其他 provider 或寵物。
public actor UsageCoordinator {
    public let dataDir: URL
    private var settings: CoreSettings
    private var adapters: [ProviderAdapter]
    private let ledger: UsageLedger
    private let limits: LimitEngine
    private var pricing: PricingRegistry
    private var lastRefreshAt: Date?
    private var refreshErrors: [String: String] = [:]
    private var parseErrorCounts: [String: Int] = [:]
    /// F2(grok-50-r2):上一次 authority durable write 以 outcome-unknown 結束(rename 已生效、
    /// dir-sync 失敗)。設起後:cumulative accounting 一律 fail closed(cursor/boundary 不推進),
    /// 直到 reconcile(confirm 可見 entry durable + load() 三關)成功。
    /// X1 之後此旗標僅為 fast-path 診斷/最佳化 —— correctness 的 durability provenance 由
    /// `loadedAuthorityDurabilityConfirmed`(process-independent,每次 load 重置)承擔。
    private var authorityWriteOutcomeUnknown = false
    /// X1(grok-50-r3,owner contract):本 process 是否已對「目前載入的 exact authority」
    /// 完成 durability confirmation。每次 `anchorStore.load()` 後重置為 false;
    /// confirm 成功、或本 process 自己完成一次成功的 durable authority save 後為 true;
    /// 任何 save 失敗/outcome-unknown 後回到 false(下次使用前重新 confirm)。
    /// false 時不得執行任何 correctness-affecting 動作(pending recovery、ledger append、
    /// anchor/boundary 推進、cursor adoption)。
    private var loadedAuthorityDurabilityConfirmed = false
    /// 本輪 refresh 的「誠實通知」(非 error):流入 dashboard dataQuality,兩個 sink 皆辨識。
    private var refreshQualityNotes: [String] = []
    /// 跨行程互斥:app 與 CLI 對同一資料目錄的寫入階段必須互斥。
    private let refreshLock: FileLock
    private let refreshLockTimeout: TimeInterval
    private var refreshInFlight = false
    /// 聚合快取(2026-08-08 效能修正):鍵 = 帳本世代 + 價目世代 + 範圍。FSEvents 觸發的
    /// 高頻 refresh 會在事件集完全未變時重算 All-time 專案頁/趨勢(實測 92 天 12.4s),
    /// 快取讓「無新事件的刷新」變 O(1)。世代任一推進即失效,絕不回傳過期聚合。
    private var cachedProjectPage: (revision: UInt64, pricingStamp: UInt64, start: Date, end: Date, data: ProjectPageData)?
    /// Usage-M3 B:Models 分頁**自己的**快取槽(鍵同 projectPage:世代 + 價目世代 + 有效區間)。與
    /// `cachedProjectPage` 完全分離 —— Models 換 range 不得使 Projects 的投影失效,反之亦然(兩分頁各自
    /// 穩態 O(1),不因對方的 range 切換互相踢出)。
    private var cachedModelPage: (revision: UInt64, pricingStamp: UInt64, start: Date, end: Date, data: ModelPageData)?
    private var cachedTrends: (revision: UInt64, pricingStamp: UInt64, days: Int, day: Date,
                               computedAt: Date, timeZoneID: String, cutoff: Date, data: TrendsData)?
    /// internal(tests-only via `@testable`,同上方 DurabilityOps 注入 seam 的慣例):trends 重算
    /// 次數。快取命中與否對回傳值不可觀測(等價即正確),測試需以此判別「該 miss 有 miss、
    /// 該 hit 仍 hit」;production 無讀者。
    var trendsRecomputeCount = 0
    /// internal(tests-only via `@testable`,同 `trendsRecomputeCount` 慣例):`projectPage` 的**呼叫**
    /// 次數(**含快取命中** —— §10/r3-D 契約禁「互動時連 cached lookup」,故計 lookup 本身而非重算)。
    /// M2b popover/hover 只讀 `page.projectModels` 值、不經 coordinator,故單次 build 後此計數不得再動;
    /// `M-HOVERSCAN`(popover 改呼叫 `projectPage`)使之增長 → `testM2b_ProjectionBuiltOncePerPage…` RED。
    /// production 無讀者。
    var projectPageLookupCount = 0
    /// internal(tests-only via `@testable`):把 ledger 的全掃描計數透出,供測試證明 **一次 `projectPage`
    /// build 端到端剛好 2 walks**(totals + `projectSummariesWithModels`;Usage-M3 B 把 `modelSummaries` 那趟
    /// 搬到 `modelPage` = 恰 1 walk),M2b 折入不增額外趟。
    var ledgerForEachWalkCount: Int { ledger.forEachEventWalkCount }
    /// 價目世代:使用者覆寫寫入時 +1(價目影響所有成本聚合)。
    private var pricingStamp: UInt64 = 0
    /// F17 信任層(契約 v5 §1/§3):per-provider local 源的觀測記錄與遲滯 stale 旗標。
    /// attempt/lastAttempt 必須 per-provider 真實記錄(xcheck f17-r1:用全域時刻偽造會讓
    /// 「被跳過的 provider」顯示成已嘗試,connecting 態判定失真)。
    private var providerLastOkAt: [String: Date] = [:]
    private var providerLastAttemptAt: [String: Date] = [:]
    private var providerAttemptCounts: [String: Int] = [:]
    private var providerStaleFlags: [String: Bool] = [:]

    /// #50:cumulative provider 的 accounting authority。與 ScanState 分屬不同 durability domain ——
    /// 必須挺過 ScanState 遺失與一般 ledger retention(C7)。
    private let anchorStore: CumulativeAnchorStore
    /// 本輪自磁碟載入的 authority(入鎖後重讀;C8)。
    private var authority: AuthorityLoad = .absent

    /// Codex Source B(app-server)最近一次成功抓取的官方讀值(owner 2026-10-09)。背景 async
    /// 驅動以 `setCodexOfficialReadings` 寫入;refresh 於**adapter 迴圈後**以一次**獨立**的
    /// LimitEngine.ingest 折入(見迴圈後區塊),刻意**不耦合**於 rollout(Source A)adapter 分支的
    /// 成敗/可用性——經**同一** LimitEngine 權威折疊(fresh observedAt 蓋過 turn-emission-bound 的
    /// rollout)。空 = B 不可用/失敗 → A 依既有 freshness/expiry 規則治理。
    /// 重入冪等:observedAt 固定,committed 後再 ingest 完全 inert(#49 I2),故每輪重折入無害。
    private var pendingCodexOfficialReadings: [RateLimitReading] = []

    // MARK: - #50 explicit re-baseline(operator recovery)

    public enum RebaselineOutcome: Sendable, Equatable {
        case ok(sessions: Int)
        case failed(String)
        /// R5:rename 已成功、但其後的 directory sync 失敗 —— pathname 可能已指向新內容,
        /// 而其跨斷電的耐久性未知。**不得**回報成「失敗且未變更」。呼叫端必須:
        /// 不自動重試、不假定 rollback、強制重讀 authority 對帳。
        case outcomeUnknown(String)
    }

    /// **顯式 accounting reset**:把當下可觀測的 cumulative 狀態立為新的 zero-delta authority。
    ///
    /// 這是使用者明確要求的破壞性動作,是 O4「ambiguous authority ⇒ fail closed ⇒ explicit
    /// re-baseline」的恢復入口。它刻意**不**做以下任何一件事:
    ///   - 自 legacy `ScanState.context` 搬 counters
    ///   - 自 retained ledger 倒推 baseline
    ///   - 回填 pre-existing 總量、或產生任何「歷史補帳」事件
    ///   - 擴大 SQLite table/action allowlist(走與正常 refresh **相同**的 census)
    ///   - 清空或改寫既有 ledger
    ///
    /// 任一步驟失敗即整體失敗:不宣稱完成、不留下 partial authority。
    public func rebaselineCumulative(providerId pid: String) async -> RebaselineOutcome {
        guard let adapter = adapters.first(where: { $0.providerId == pid }),
              let ca = adapter as? CumulativeAnchorAdapter else {
            return .failed("\(pid) is not a cumulative provider with an authoritative anchor")
        }
        guard adapter.detectAvailability().available else {
            return .failed("\(pid) source is unavailable — re-baseline requires a readable source")
        }
        guard await refreshLock.acquireAsync(timeout: refreshLockTimeout) else {
            return .failed("another AI Pet Usage process holds the data lock")
        }
        defer { refreshLock.release() }
        ledger.recover(refreshLockHeld: true)
        if let error = ledger.loadError { return .failed("the stored usage cannot be read: \(error)") }

        // 與正常路徑同一個 census(同一 authorizer / privacy boundary);
        // 傳入空 anchors + establishOnly ⇒ 每個可觀測 incarnation 都取得 zero-delta baseline。
        // R2:先把所有未完成的 pending settle 掉;任一無法完成即整體失敗,絕不丟棄合法未完成的記帳。
        // F2:上一次 authority 寫入 outcome-unknown 未對帳前,不得在其上做任何 accounting
        //(含 settle/census)。confirm 失敗即失敗返回 —— 不盲目重做原寫入;dir-sync 持續
        // 失敗時,底下的 saveDurably 反正也過不了同一 barrier。
        reconcileAuthorityIfNeeded()
        if authorityWriteOutcomeUnknown {
            return .failed("a previous authority write ended outcome-unknown and the visible entry's durability cannot be confirmed — resolve the storage fault first")
        }
        var existing: [IncarnationKey: CumulativeAnchor] = [:]
        authority = anchorStore.load()
        loadedAuthorityDurabilityConfirmed = false   // X1:重新載入 ⇒ 重新確認
        if case .loaded = authority {
            do {
                try anchorStore.confirmLoadedAuthorityDurable()
                loadedAuthorityDurabilityConfirmed = true
            } catch {
                // X1:settle/census/append 都是 correctness-affecting —— 未確認前一律拒絕。
                return .failed("the loaded authority's durability cannot be confirmed — resolve the storage fault first")
            }
        }
        if case .loaded(let a) = authority {
            for (rawKey, anchor) in a.providers[pid] ?? [:] {
                if let k = IncarnationKey(encoded: rawKey) { existing[k] = anchor }
            }
        } else if case .rejected(let why) = authority {
            return .failed("existing authority is unreadable — resolve it before re-baselining: \(why)")
        }
        if existing.values.contains(where: { $0.pending != nil }) {
            let settled = settlePendings(existing, pid: pid)
            guard settled.allSatisfy({ $0.value.pending == nil }) else {
                return .failed("outstanding reconciliation could not be settled — re-baseline refused so that no committed usage is discarded")
            }
            existing = settled
        }

        // F5(grok-50-r2):成功完成的 re-baseline 本身就是一次 complete census —— 記下其
        // 開始時刻,成功 durable 寫入時經由**同一個** saveAnchors helper 推進
        // lastCompleteCensusMs(不建第二套 boundary 邏輯)。否則 boundary 永不推進,
        // 恢復後建立的新 session 會被誤當 zero-delta 或歧義。取 census 開始**前**的時刻
        // 是保守方向:census 讀取時,所有 tc <= censusStart 的列皆已可見。
        let censusStart = Date()
        let derivation: CumulativeDerivation
        do {
            derivation = try ca.censusCumulative(anchors: existing, scanState: ScanState(),
                                                 boundaryMs: nil, establishAll: true)
        } catch {
            return .failed("source census failed — no accounting state was changed: \(error)")
        }
        // 防禦:establishment 依定義不得產生事件。
        guard derivation.events.isEmpty else {
            return .failed("internal invariant violated — re-baseline must not produce usage events")
        }
        // X4:re-baseline 是顯式 all-or-nothing recovery —— 任何無法納入 census 的列都使
        // 本輪無法認證 complete census(F5 boundary 是 re-baseline 的核心產物),整體失敗、
        // 不留 partial recovery state(與既有「任一步驟失敗即整體失敗」哲學一致)。
        guard derivation.excludedRows == 0 else {
            return .failed("\(derivation.excludedRows) source row(s) cannot join the census — the re-baseline cannot certify a complete census; repair the source first")
        }

        // R2:自既有 authority 出發,只 upsert 當下可觀測者 —— 暫時缺席 ≠ 刪除。
        var fresh = existing
        for (k, prop) in derivation.proposals { fresh[k] = prop.target }
        do {
            // F5:boundary 與 anchors 同一次 durable write 推進 —— census complete、
            // 無 unresolved ambiguity(establishAll 不產 ambiguous)、durable 寫入成功,三條件齊。
            try saveAnchors(fresh, for: pid, completeCensusAt: censusStart)
        } catch let u as AuthorityOutcomeUnknown {
            // F2:同 refresh 路徑 —— in-memory authority 失效,任何後續 accounting 前先 reconcile。
            authorityWriteOutcomeUnknown = true
            return .outcomeUnknown(u.detail)
        } catch {
            return .failed("durable write failed — previous accounting state remains authoritative: \(error)")
        }
        return .ok(sessions: fresh.count)
    }

    /// F2:outcome-unknown 之後、恢復 accounting 之前的 reconcile —— 確認目前可見的
    /// directory entry durable,成功才清旗標;失敗則旗標保持,cumulative accounting
    /// 繼續 fail closed。驗證半部(parse → integrity → semantic)由呼叫端隨後的
    /// anchorStore.load() 完成 —— 這裡刻意**不**重做原 accounting 寫入。
    private func reconcileAuthorityIfNeeded() {
        guard authorityWriteOutcomeUnknown else { return }
        if (try? anchorStore.confirmVisibleEntryDurable()) != nil {
            authorityWriteOutcomeUnknown = false
        }
    }

    /// #50:把單一 provider 的 anchors 併回整份 authority 並 durable 落盤。
    private func saveAnchors(_ m: [IncarnationKey: CumulativeAnchor], for pid: String,
                             completeCensusAt: Date? = nil) throws {
        var providers: [String: [String: CumulativeAnchor]] = [:]
        var boundaries: [String: Int64] = [:]
        if case .loaded(let a) = authority { providers = a.providers; boundaries = a.lastCompleteCensusMs }
        providers[pid] = m.reduce(into: [String: CumulativeAnchor]()) { acc, kv in
            acc[kv.key.encoded] = kv.value
        }
        // R1:只有一輪 census 完整成功且無未解決 authority failure 時才推進 boundary。
        // F5:單調推進 —— boundary 是 provenance 高水位,任何路徑(refresh / re-baseline)
        // 皆不得使其倒退。
        if let at = completeCensusAt {
            let ms = Int64((at.timeIntervalSince1970 * 1000).rounded())
            boundaries[pid] = max(boundaries[pid] ?? 0, ms)
        }
        var next = CumulativeAuthority(providers: providers, lastCompleteCensusMs: boundaries)
        // X1:寫入期間 durability provenance 未定 —— 任何 throw(含 outcome-unknown)都必須
        // 讓後續使用重新 confirm;成功的 save 自帶完整 barrier,exact 新 state 即為 confirmed。
        loadedAuthorityDurabilityConfirmed = false
        try anchorStore.saveDurably(next)
        next.integrity = CumulativeAnchorStore.canonicalDigest(of: next)
        authority = .loaded(next)
        loadedAuthorityDurabilityConfirmed = true
    }

    /// R2:把所有未完成的 pending 依 P3 recovery 規則 settle(過期即 finalize;帳本已有即 finalize;
    /// 否則重播 Pending 保存的那個 event)。回傳 settle 後的 anchors;未能完成者其 pending 仍在。
    private func settlePendings(_ anchors: [IncarnationKey: CumulativeAnchor],
                                pid: String) -> [IncarnationKey: CumulativeAnchor] {
        var out = anchors
        var replay: [UsageEvent] = []
        for (k, anchor) in anchors {
            guard let pend = anchor.pending else { continue }
            if UsageLedger.isExpired(pend.event.timestamp, retentionDays: settings.retentionDays, now: Date())
                || ledger.containsEvent(id: pend.event.id) {
                out[k] = CumulativeAnchor(epoch: anchor.epoch, accountedThrough: pend.target)
            } else {
                replay.append(pend.event)
            }
        }
        guard !replay.isEmpty else { return out }
        guard (try? ledger.append(replay)) != nil else { return out }   // 未能落盤 ⇒ pending 保留 ⇒ 呼叫端失敗
        let done = Set(replay.map(\.id))
        for (k, anchor) in out {
            if let pend = anchor.pending, done.contains(pend.event.id) {
                out[k] = CumulativeAnchor(epoch: anchor.epoch, accountedThrough: pend.target)
            }
        }
        return out
    }

    private var pricingOverridesURL: URL { dataDir.appendingPathComponent("pricing-overrides.json") }

    public init(dataDir: URL? = nil, settings: CoreSettings = CoreSettings(),
                adapters: [ProviderAdapter]? = nil, refreshLockTimeout: TimeInterval = 60) {
        self.init(dataDir: dataDir, settings: settings, adapters: adapters,
                  refreshLockTimeout: refreshLockTimeout,
                  anchorDurabilityOps: .production)
    }

    /// production wiring 的 adapter 列表(internal:tests 走訪它驗 capability 宣告集合,不另抄一份)。
    /// adapter init 皆無 I/O(只組 URL)。
    public static func productionAdapters(antigravityOfficialQuota: Bool = false) -> [any ProviderAdapter] {
        [
            CodexAdapter(), ClaudeCodeAdapter(), GrokCodeAdapter(), OpenCodeAdapter(),
            AgyAdapter(enableOfficialQuotaFetch: antigravityOfficialQuota),
            CursorIdeAdapter(),
        ]
    }

    static let defaultProductionAdapters: [any ProviderAdapter] = productionAdapters()

    /// For tests: `anchorDurabilityOps` can make writing the OpenCode totals fail.
    init(dataDir: URL? = nil, settings: CoreSettings = CoreSettings(),
         adapters: [ProviderAdapter]? = nil, refreshLockTimeout: TimeInterval = 60,
         anchorDurabilityOps: DurabilityOps) {
        let dir = dataDir ?? AppPaths.dataDirectory()
        self.dataDir = dir
        self.settings = settings
        // opencode 預設**停用**(enabledProviders 預設集不含它;R1 雙審裁決:db 與 OAuth
        // 憑證同檔,保守側勝出)——註冊於此使 Settings → Providers 顯示啟用開關。
        self.adapters = adapters ?? Self.defaultProductionAdapters
        self.refreshLockTimeout = refreshLockTimeout
        try? AppPaths.ensureDirectory(dir)
        self.refreshLock = FileLock(url: dir.appendingPathComponent("refresh.lock"))
        self.ledger = UsageLedger(fileURL: dir.appendingPathComponent("ledger.jsonl"))
        self.limits = LimitEngine(fileURL: dir.appendingPathComponent("limits-state.json"))
        // #50:借 #64 的 DurabilityOps syscall contract,不抽共用 store。
        self.anchorStore = CumulativeAnchorStore(fileURL: dir.appendingPathComponent("cumulative-anchors.json"),
                                                 durabilityOps: anchorDurabilityOps)
        self.pricing = PricingRegistry.loadDefault(overridesURL: dir.appendingPathComponent("pricing-overrides.json"))
    }

    public func updateSettings(_ new: CoreSettings) {
        settings = new
    }

    /// GUI opt-in for `agy /usage` (default off — avoids unsolicited agy OAuth during refresh).
    public func setAntigravityOfficialQuotaEnabled(_ enabled: Bool) {
        guard let idx = adapters.firstIndex(where: { $0.providerId == "antigravity" }) else { return }
        adapters[idx] = AgyAdapter(enableOfficialQuotaFetch: enabled)
    }

    private var antigravityOfficialQuotaEnabled: Bool {
        (adapters.first { $0.providerId == "antigravity" } as? AgyAdapter)?.officialQuotaFetchEnabled ?? false
    }

    public func currentSettings() -> CoreSettings { settings }

    public func adapterInfos() -> [(providerId: String, displayName: String, availability: ProviderAvailability, dataSources: String, permissions: String)] {
        adapters.map { ($0.providerId, $0.displayName, $0.detectAvailability(), $0.explainDataSources(), $0.explainRequiredPermissions()) }
    }

    /// FSEvents 監看計畫。監看目錄 = 存在的 provider 記錄目錄 + 探針落地檔的存在父目錄;
    /// 觸發白名單 = provider 目錄(整棵樹)+ 探針落地檔路徑(精確)。App Support 內我方
    /// 寫入的帳本/設定雖與它同目錄而被「監看」,但不在白名單,故不會自我觸發 refresh。
    /// 每次呼叫重新取得,fallback 迴圈藉此撿到啟動後才建立的目錄/檔。
    public func watchPlan() -> WatchPlan {
        let fm = FileManager.default
        var triggers: [String: Set<String>] = [:]
        var watchDirs: Set<String> = []
        var anyEnabled = false
        // 只監看已啟用的 provider(refresh() 亦以 enabledProviders 跳過停用者;停用即停止監看其目錄)。
        // 註:「已啟用但根目錄不存在」(未安裝該 CLI)的 provider 沒有可監看的目標,不再擋下
        // 300s fallback——否則預設啟用而未安裝的 provider(如 grok-code)會讓使用者永遠停留
        // 在快速輪詢。fallback 迴圈每輪重取 watchPlan,新出現的目錄 ≤300s 內即被接手監看。
        for adapter in adapters where settings.enabledProviders.contains(adapter.providerId) {
            anyEnabled = true
            for root in adapter.roots {
                triggers[root.path, default: []].insert(adapter.providerId)
                watchDirs.insert(root.path)
            }
            for file in adapter.watchFiles {
                triggers[file.path, default: []].insert(adapter.providerId)
                let parent = file.deletingLastPathComponent()
                guard parent.path != "/" else { continue }
                if fm.fileExists(atPath: file.path) || fm.fileExists(atPath: parent.path) {
                    if fm.fileExists(atPath: parent.path) {
                        watchDirs.insert(parent.path)
                    }
                }
            }
        }
        return WatchPlan(dirs: watchDirs.sorted(),
                         providersByTrigger: triggers,
                         allEnabledRootsWatched: anyEnabled)
    }

    /// Codex Source B(app-server)官方讀值的 off-hot-path 注入口(owner 2026-10-09)。背景驅動
    /// 成功抓取後以此寫入 fresh 讀值,失敗/不可用則以空陣列清除(→ fail soft 回 Source A)。
    /// 僅更新 stash;實際折疊/發布由下一次 `refresh()` 的 codex ingest 分支經既有單一權威完成。
    /// **codex-only 強制**:LimitEngine.ingest 以 reading.providerId 為折疊權威,故此注入口只收
    /// providerId == "codex" 的讀值 —— 絕不讓此 codex 專用通道誤動 claude/grok 等 out-of-scope provider。
    public func setCodexOfficialReadings(_ readings: [RateLimitReading]) {
        pendingCodexOfficialReadings = readings.filter { $0.providerId == "codex" }
    }

    /// `only`: read just these providers' logs (nil = all). Limits, expiry checks and the dashboard always cover everything.
    public func refresh(only: Set<String>? = nil, todayChrome: Bool = true) async -> RefreshOutcome {
        let now = Date()
        if refreshInFlight {
            var dash = dashboard(now: now, todayChrome: todayChrome)
            dash.dataQuality.append("refresh skipped — a refresh is already in progress")
            return RefreshOutcome(transitions: [], dashboard: dash, insertedEvents: 0, skipped: true)
        }
        refreshInFlight = true
        defer { refreshInFlight = false }

        // 寫入階段需要跨行程互斥(首次索引可達十餘秒,逾時給足裕度)。
        guard await refreshLock.acquireAsync(timeout: refreshLockTimeout) else {
            var dash = dashboard(now: now, todayChrome: todayChrome)
            dash.dataQuality.append("refresh skipped — another AI Pet Usage process (app or CLI) holds the data lock")
            return RefreshOutcome(transitions: [], dashboard: dash, insertedEvents: 0, skipped: true)
        }
        defer { refreshLock.release() }
        refreshQualityNotes = []
        limits.clearDerivedFailure()   // #49 AM-8:derived loud-error 的明確 cycle reset(讀取在 refresh 尾)

        // 其他行程可能已推進限額狀態:先收斂。讀不到 → 中止本輪寫入,絕不以空資料覆寫(通知由 dashboard() 推導)。
        ledger.recover(refreshLockHeld: true)
        limits.reload()
        if ledger.loadError != nil || limits.loadError != nil {
            return RefreshOutcome(transitions: [], dashboard: dashboard(now: now, todayChrome: todayChrome),
                                  insertedEvents: 0, skipped: true)
        }
        // F2:先對帳上一次 outcome-unknown 的寫入(confirm 可見 entry durable),再重讀;
        // confirm 失敗則旗標保持,本輪 cumulative 分支一律 fail closed。
        reconcileAuthorityIfNeeded()
        authority = anchorStore.load()
        loadedAuthorityDurabilityConfirmed = false   // X1:新載入的 bytes 尚未確認 durability
        do {
            try ledger.deleteExpired(retentionDays: settings.retentionDays, now: now)
        } catch {
            refreshQualityNotes.append("old usage could not be removed — will retry next refresh")
        }
        func retained(_ events: [UsageEvent]) -> [UsageEvent] {
            events.filter { !UsageLedger.isExpired($0.timestamp, retentionDays: settings.retentionDays, now: now) }
        }
        var transitions: [LimitTransition] = []
        var inserted = 0
        for adapter in adapters where settings.enabledProviders.contains(adapter.providerId)
            && only?.contains(adapter.providerId) ?? true {
            guard adapter.detectAvailability().available else { continue }
            let pid = adapter.providerId
            providerLastAttemptAt[pid] = now                          // F17:per-provider 真實嘗試記錄
            providerAttemptCounts[pid] = (providerAttemptCounts[pid] ?? 0) + 1
            do {
                let state = try ledger.scanState(providerId: pid)
                if let ca = adapter as? CumulativeAnchorAdapter {
                    // ── #50 P1 + P3 ────────────────────────────────────────────────
                    //  authority(入鎖後已重讀)→ recover pending → census(不受 cursor 過濾)
                    //  → durable prepare(accountedThrough 不動)→ durable ledger append
                    //  → durable finalize   ===== ACCOUNTING COMMIT COMPLETE =====
                    //  → limits projection(失敗 loud,不回撤)→ 才更新 convenience cursor
                    // F2:in-memory authority 已因 outcome-unknown 失效 ⇒ 本輪不得做任何
                    // cumulative accounting(cursor/boundary 亦不推進),直到 reconcile 成功。
                    if authorityWriteOutcomeUnknown {
                        let msg = "authority durable-write outcome is unknown — cumulative accounting is deferred until the on-disk authority is reconciled"
                        refreshErrors[pid] = msg
                        refreshQualityNotes.append("\(pid): \(msg)")
                        continue
                    }
                    var anchors: [IncarnationKey: CumulativeAnchor] = [:]
                    switch authority {
                    case .rejected(let why):
                        let msg = "cumulative accounting authority rejected: \(why) — explicit re-baseline required"
                        refreshErrors[pid] = msg
                        refreshQualityNotes.append("\(pid): \(msg)")
                        continue
                    case .absent:
                        // B:無 authority 時,只有在完全沒有既往記帳證據時才可顯式 zero-delta 建立。
                        // v3.3 §1b O4 arm:classifier unification 後 raw-only 行不在 typed events,
                        // 但仍是 full-physical-ledger evidence —— 一併納入,typed 集縮小不得使
                        // 證據提前於 physical compaction 消失(non-regression)。
                        let hasPriorEvidence = ledger.newestEvent(providerId: pid) != nil
                            || ledger.hasUnreadableLines(providerId: pid)
                            || !state.files.isEmpty
                        if let error = ledger.loadError { throw error }   // a failed look is not "no evidence"
                        if hasPriorEvidence {
                            let msg = "cumulative accounting authority is absent while \(pid) accounting evidence exists — explicit re-baseline required"
                            refreshErrors[pid] = msg
                            refreshQualityNotes.append("\(pid): \(msg)")
                            continue
                        }
                    case .loaded(let a):
                        for (rawKey, anchor) in a.providers[pid] ?? [:] {
                            if let k = IncarnationKey(encoded: rawKey) { anchors[k] = anchor }
                        }
                    }

                    // X1(grok-50-r3,owner contract):載入的 authority 在 durability
                    // confirmation 成功前 = UNCONFIRMED for this process —— fresh process 無從
                    // 得知上一個 process 的 rename 是否通過 directory barrier。confirm 只重做
                    // durability barrier(不重寫、不 mutate accounting);失敗 ⇒ 本 provider
                    // fail closed:零 replay、零 ledger append、零 anchor/boundary/cursor 推進。
                    if case .loaded = authority, !loadedAuthorityDurabilityConfirmed {
                        do {
                            try anchorStore.confirmLoadedAuthorityDurable()
                            loadedAuthorityDurabilityConfirmed = true
                        } catch {
                            let why = (error as? AuthorityOutcomeUnknown)?.detail ?? String(describing: error)
                            let msg = "loaded authority durability unconfirmed: \(why) — cumulative accounting is deferred"
                            refreshErrors[pid] = msg
                            refreshQualityNotes.append("\(pid): \(msg)")
                            continue
                        }
                    }

                    // P3 recovery —— 完全不依賴來源列是否仍存在。
                    var recoveryEvents: [UsageEvent] = []
                    for (k, anchor) in anchors {
                        guard let pend = anchor.pending else { continue }
                        if UsageLedger.isExpired(pend.event.timestamp,
                                                 retentionDays: settings.retentionDays, now: now) {
                            // 過期 span 對任何可觀測聚合的貢獻恆為 0 ⇒ finalize、不 resurrection。
                            anchors[k] = CumulativeAnchor(epoch: anchor.epoch, accountedThrough: pend.target)
                            refreshQualityNotes.append("\(pid): reconciliation intent older than retention — finalized without replay")
                        } else if ledger.containsEvent(id: pend.event.id) {
                            anchors[k] = CumulativeAnchor(epoch: anchor.epoch, accountedThrough: pend.target)
                        } else {
                            recoveryEvents.append(pend.event)   // 重播 Pending 保存的**那個** event
                        }
                    }
                    if !recoveryEvents.isEmpty {
                        inserted += try ledger.append(recoveryEvents)
                        let replayed = Set(recoveryEvents.map(\.id))
                        for (k, anchor) in anchors {
                            if let pend = anchor.pending, replayed.contains(pend.event.id) {
                                anchors[k] = CumulativeAnchor(epoch: anchor.epoch, accountedThrough: pend.target)
                            }
                        }
                        try saveAnchors(anchors, for: pid)
                    }

                    var boundaryMs: Int64? = nil
                    if case .loaded(let a) = authority { boundaryMs = a.lastCompleteCensusMs[pid] }
                    let derivation = try ca.censusCumulative(anchors: anchors,
                                                             scanState: state,
                                                             boundaryMs: boundaryMs,
                                                             establishAll: false)
                    // R1:歧義 incarnation ⇒ 整輪 fail closed,不得猜測。
                    if !derivation.ambiguous.isEmpty {
                        let msg = "\(pid): \(derivation.ambiguous.count) session incarnation(s) predate the last complete observation boundary but have no authoritative anchor — fail closed; explicit re-baseline required"
                        refreshErrors[pid] = msg
                        refreshQualityNotes.append(msg)
                        continue
                    }

                    // durable prepare:有事件者只登記 intent —— accountedThrough **不動**。
                    var staged = anchors
                    for (k, prop) in derivation.proposals {
                        guard let ev = prop.event else { staged[k] = prop.target; continue }
                        let prev = anchors[k]?.accountedThrough ?? AnchorCounters()
                        staged[k] = CumulativeAnchor(
                            epoch: prop.target.epoch, accountedThrough: prev,
                            pending: PendingReconciliation(event: ev, previous: prev,
                                                           target: prop.target.accountedThrough,
                                                           epoch: prop.target.epoch))
                    }
                    try saveAnchors(staged, for: pid)

                    inserted += try ledger.append(retained(derivation.events))

                    // durable finalize —— ACCOUNTING COMMIT COMPLETE
                    // X4(owner contract):任何無法納入 census 的列使本輪不具 complete-census
                    // 資格 —— valid rows 照常入帳,但 boundary 不推進 + loud;該列修復後
                    // 會在舊的 valid boundary 下正常 reconcile,而非被假新 boundary 打成歧義。
                    var finalized = staged
                    for (k, prop) in derivation.proposals { finalized[k] = prop.target }
                    let censusComplete = derivation.excludedRows == 0
                    if !censusComplete {
                        refreshQualityNotes.append("\(pid): \(derivation.excludedRows) source row(s) could not join the census — complete-census boundary not advanced")
                    }
                    try saveAnchors(finalized, for: pid, completeCensusAt: censusComplete ? now : nil)
                    refreshErrors[pid] = nil

                    try ledger.saveScanState(derivation.scanState, replacing: state, providerId: pid)
                    parseErrorCounts[pid] = derivation.parseErrors
                    providerLastOkAt[pid] = now
                } else {
                    let (result, newState) = try adapter.refreshUsage(state: state)
                    if pid == "antigravity", let quota = result.antigravityQuota {
                        AntigravityQuotaStore.save(quota, dataDir: dataDir)
                    }
                    inserted += try ledger.append(retained(result.events))
                    // Events first, then limits, then scan marks. A crash in between only means reading lines again;
                    // stored ids and the times of the readings make that harmless.
                    let firstContact = state.files.isEmpty && !limits.hasState(providerId: pid)
                    switch limits.ingest(readings: result.rateLimits, settings: settings, firstContact: firstContact,
                                         isHistory: state.files.isEmpty && !newState.files.isEmpty, now: now) {
                    case .unchanged:
                        try ledger.saveScanState(newState, replacing: state, providerId: pid)
                        refreshErrors[pid] = nil
                    case .committed(let t):
                        transitions += t
                        try ledger.saveScanState(newState, replacing: state, providerId: pid)
                        refreshErrors[pid] = nil
                    case .failed(let err):
                        refreshQualityNotes.append("\(pid): limits could not be saved — the logs are read again at the next refresh")
                        refreshErrors[pid] = String(describing: err)
                    }
                    parseErrorCounts[pid] = result.parseErrors
                    providerLastOkAt[pid] = now   // F17:成功觀測
                }
            } catch let u as AuthorityOutcomeUnknown {
                // F2(grok-50-r2):R5 outcome-unknown 不是一般錯誤 —— pathname 可能已指向新
                // 內容且其耐久性未知。本 provider 的 accounting pass 立即中止(cursor/boundary
                // 不推進),in-memory authority 失效,後續任何 accounting 前必須先 reconcile。
                authorityWriteOutcomeUnknown = true
                let msg = "authority write outcome unknown: \(u.detail) — accounting halted for this provider; reconciliation runs before the next accounting pass"
                refreshErrors[pid] = msg
                refreshQualityNotes.append("\(pid): \(msg)")
            } catch {
                refreshErrors[pid] = String(describing: error)
            }
        }
        // Codex Source B(app-server,owner 2026-10-09):把背景抓取的 fresh 官方讀值**獨立**餵入既有
        // LimitEngine.ingest —— **不耦合**於 rollout(Source A)adapter 分支的成敗/可用性(B 是 primary,
        // 即使 A 失敗/缺席也須浮現;xcheck r2 luna/sol)。observedAt=fetch 完成時刻,恆新於 turn-emission
        // 的 rollout,故由既有 observedAt 權威自然勝出;重入冪等(固定 observedAt committed 後 inert)。
        if settings.enabledProviders.contains("codex"),
           !pendingCodexOfficialReadings.isEmpty {
            if case .committed(let t) = limits.ingest(readings: pendingCodexOfficialReadings,
                                                      settings: settings, now: now) {
                transitions += t
            }
        }
        transitions += limits.sweepExpiredWindows(now: now)

        // #49 R3:derived-state(sweep)持久化失敗 = loud-but-nonblocking——
        // 可自 durable ledger/limits 重算,下輪即補;絕不因此否定已 durable 的 ingest、不撤 watermark。
        if let derr = limits.derivedSaveError {
            refreshQualityNotes.append("limits derived-state save failed (recomputed next refresh): \(derr)")
        }

        lastRefreshAt = now
        return RefreshOutcome(transitions: transitions, dashboard: dashboard(now: now, todayChrome: todayChrome),
                              insertedEvents: inserted)
    }

    // MARK: Dashboard 組裝

    /// `todayChrome: false` skips Today-tab-only aggregates (hourly chart, top projects, model table).
    /// Limits, snapshots, today totals/cost, and burn rates stay accurate for menu bar / pet / widget.
    public func dashboard(now: Date = Date(), todayChrome: Bool = true) -> DashboardState {
        ledger.snapshot { buildDashboard(now: now, todayChrome: todayChrome) }
    }

    private func buildDashboard(now: Date, todayChrome: Bool) -> DashboardState {
        limits.reload()   // another process may have stored newer ones, together with the usage read below
        // Today tab, cost, burn and pet use the local day. The L0 surfaces (menu usage strip, widget today
        // line, `aipet usage --json`) share UTC day bounds via `todayUTC`. Both intervals end at `now`, so one
        // walk from the earlier start fills both.
        let today = DateInterval.today(now: now)
        let utcToday = DateInterval.today(now: now, calendar: WidgetSnapshot.utcDayCalendar)
        let walk = DateInterval(start: min(today.start, utcToday.start), end: now)
        // 單趟累加今日總量 / 成本 / 逐 provider 分量(原本 materialize 全日事件陣列後
        // 再逐 provider filter + 重複計價;成本逐筆累加 ≡ cost(of: [events]))。
        struct ProviderAcc { var tokens = TokenBreakdown.zero; var cost = CostResult.zero }
        var todayTotals = TokenBreakdown.zero
        var todayCost = CostResult.zero
        var todayByProviderAcc: [String: ProviderAcc] = [:]
        var utcTotals = TokenBreakdown.zero
        var utcCost = CostResult.zero
        var utcByProvider: [String: TokenBreakdown] = [:]
        ledger.forEachEvent(in: walk) { e in
            let inLocal = e.timestamp >= today.start
            let inUTC = e.timestamp >= utcToday.start
            guard inLocal || inUTC else { return }
            let c = self.pricing.cost(of: e)
            if inLocal {
                todayTotals = todayTotals + e.tokens
                todayCost = todayCost + c
                var acc = todayByProviderAcc[e.providerId] ?? ProviderAcc()
                acc.tokens = acc.tokens + e.tokens
                acc.cost = acc.cost + c
                todayByProviderAcc[e.providerId] = acc
            }
            if inUTC {
                utcTotals = utcTotals + e.tokens
                utcCost = utcCost + c
                utcByProvider[e.providerId] = (utcByProvider[e.providerId] ?? .zero) + e.tokens
            }
        }

        var limitStates: [ProviderLimitState] = []
        var reportedLimits: [ProviderReportedLimits] = []
        var snapshots: [UsageSnapshot] = []
        var byProvider: [ProviderDaySummary] = []

        // M1 §2.2 輸入接線:F17 health 以**同一個 now** 取一次(每 provider 今日只有 .localLogs
        // 一列;遲滯記憶在同一 now 下冪等 —— exit 1.8 < enter 2.2,第二次評估不改旗標)。
        let sourceHealthById = Dictionary(
            dataSourceStatuses(now: now).filter { $0.kind == .localLogs }.map { ($0.providerId, $0.health) },
            uniquingKeysWith: { first, _ in first })

        for adapter in adapters where settings.enabledProviders.contains(adapter.providerId) {
            let pid = adapter.providerId
            let availability = adapter.detectAvailability()
            let acc = todayByProviderAcc[pid] ?? ProviderAcc()
            let tokens = acc.tokens
            var limit = limits.limitState(providerId: pid, ledger: ledger, settings: settings, now: now)
            if let claude = adapter as? ClaudeCodeAdapter {
                limit.modelScopedWeekly = ClaudeCodeAdapter.readModelScopedLimits(from: claude.statuslineFiles)
            }
            if TokenActivityRing.providersWithTokenOnlyMeters.contains(pid) {
                let hasOfficialWeekly = pid == "grok-code"
                    && limit.weekly.usedPercent != nil
                    && limit.weekly.confidence == .high
                if !hasOfficialWeekly {
                    limit.todayActivityPercent = TokenActivityRing.percent(todayTokens: tokens.total)
                } else {
                    limit.todayActivityPercent = nil
                }
            }
            limitStates.append(limit)
            // provider-reported 投影:capability 來自 adapter、official 來自 engine 新欄位
            reportedLimits.append(ProviderReportedLimits(
                capability: adapter.reportedLimitCapability,
                limit: limit,
                sourceHealth: sourceHealthById[pid]))
            byProvider.append(ProviderDaySummary(providerId: pid, displayName: adapter.displayName,
                                                 tokens: tokens, cost: acc.cost))

            let status: ProviderStatus
            if !availability.available {
                status = .unavailable
            } else if let _ = refreshErrors[pid] {
                status = .error
            } else if ledger.newestRetainedEvent(providerId: pid,
                                                 retentionDays: settings.retentionDays, now: now) == nil {
                status = .noData   // v3.3 §1a:僅過期(未壓縮)事件 = product 空狀態

            } else {
                switch limit.warning {
                case .exhausted: status = .exhausted
                case .warning: status = .warning
                case .stale: status = .stale
                case .noData: status = .noData
                case .ok: status = .healthy
                }
            }

            snapshots.append(UsageSnapshot(
                providerId: pid,
                displayName: adapter.displayName,
                status: status,
                sessionUsagePercent: limit.fiveHour.usedPercent,
                weeklyUsagePercent: limit.weekly.usedPercent,
                resetAt: limit.fiveHour.resetAt,
                updatedAt: limit.lastReadingAt ?? limit.lastEventAt,
                tokenInput: tokens.input,
                tokenOutput: tokens.output,
                tokenCache: tokens.cacheRead + tokens.cacheWrite,
                estimatedCost: acc.cost.knownUSD,
                sourceDescription: availability.detail,
                errorMessage: refreshErrors[pid]
            ))
        }

        var burnCostAcc = CostResult.zero
        ledger.forEachEvent(in: DateInterval(start: now.addingTimeInterval(-3600), end: now)) {
            burnCostAcc = burnCostAcc + self.pricing.cost(of: $0)
        }
        let burnCost = burnCostAcc.knownUSD

        var fableWeek: FableWeekUsage?
        if settings.enabledProviders.contains("claude-code") {
            var acc = FableWeekUsage()
            ledger.forEachEvent(in: DateInterval(start: now.addingTimeInterval(-7 * 86400), end: now),
                                providerId: "claude-code", modelContaining: "fable") {
                acc.tokens = acc.tokens + $0.tokens
                acc.cost = acc.cost + self.pricing.cost(of: $0)
            }
            fableWeek = acc
        }

        var quality: [String] = []
        // C-MF8:狀態檔 poison 由 loadError 中央推導 → report/diag/status 重算 dashboard 時也看得到
        //(不只 refresh 當下的暫時 dash);兩個 sink 皆辨識為誠實、無路徑的固定模板。
        if ledger.loadError != nil || limits.loadError != nil {
            quality.append("state read failed — refresh skipped; data preserved")
        }
        for (pid, err) in refreshErrors {
            quality.append("\(pid): refresh error — \(err)")
        }
        for (pid, count) in parseErrorCounts where count > 0 {
            quality.append("\(pid): \(count) unparsable line(s) skipped on last scan")
        }
        for limit in limitStates {
            // corrected 已在組裝層以 correctedAt 閘 24h(一次性事件,非永久狀態);
            // 這裡只負責把「哪個窗、為什麼、何時」講清楚。
            for (windowName, w) in [("5h", limit.fiveHour), ("weekly", limit.weekly)] where w.corrected {
                let cause = w.correctedReason == .reindex
                    ? "full reindex" : "official reading (plan change or backend recompute)"
                let at = w.correctedAt.map { " at \(LocalTime.format($0))" } ?? ""
                quality.append("\(limit.providerId): \(windowName) usage percent corrected downward — \(cause)\(at)")
            }
            if limit.fiveHour.confidence == .stale {
                quality.append("\(limit.providerId): rate-limit reading is older than 6h; percent may lag")
            }
        }
        if let claude = limitStates.first(where: { $0.providerId == "claude-code" }),
           claude.fiveHour.usedPercent == nil,
           let last = claude.lastEventAt, now.timeIntervalSince(last) < 5 * 3600 {   // no recent use = nothing to warn about
            quality.append("claude-code: percent unavailable — no current reading from `claude /usage`")
        }
        quality.append(contentsOf: refreshQualityNotes)

        let hourly: [HourBucket]
        let topProjects: [ProjectSummary]
        let models: [ModelUsageSummary]
        if todayChrome {
            hourly = ledger.hourlyBuckets(in: today)
            topProjects = Array(ledger.projectSummaries(in: today, pricing: pricing).prefix(8))
            models = ledger.modelSummaries(in: today, pricing: pricing)
        } else {
            hourly = []
            topProjects = []
            models = []
        }

        return DashboardState(
            generatedAt: now,
            snapshots: snapshots,
            limitStates: limitStates,
            reportedLimits: reportedLimits,
            todayTotals: todayTotals,
            todayCost: todayCost,
            todayByProvider: byProvider,
            burnRateTokensPerHour: ledger.burnRatePerHour(window: 3600, now: now),
            burnCostPerHour: burnCost,
            hourly: hourly,
            topProjects: topProjects,
            models: models,
            dataQuality: quality,
            lastRefreshAt: lastRefreshAt,
            // Only while `agy /usage` is actually being fetched: with the opt-in off, the file on disk is a
            // frozen past reading and must not be presented as the live official quota.
            antigravityQuota: antigravityOfficialQuotaEnabled ? AntigravityQuotaStore.load(dataDir: dataDir) : nil,
            todayAnalyticsIncluded: todayChrome,
            todayUTC: TodayUTCTotals(totals: utcTotals, cost: utcCost, tokensByProvider: utcByProvider),
            fableWeek: fableWeek
        )
    }

    public func projectPage(range: DateInterval) -> ProjectPageData {
        ledger.snapshot { buildProjectPage(range: range) }
    }

    private func buildProjectPage(range: DateInterval) -> ProjectPageData {
        projectPageLookupCount += 1   // §10 seam:計「lookup 本身」(含快取命中);互動時讀 page 值不經此(M-HOVERSCAN)
        // v3.3 §1:product 查詢區間 clamp 進 retained window(「All-time」= all retained
        // history;起點早於 cutoff 的請求收斂到 cutoff,end 不動)。
        let range = UsageLedger.clampToRetained(range, retentionDays: settings.retentionDays)
        // 快取命中:世代未變 + 起點等價 + 終點等價(兩終點都嚴格晚於最新事件 ⇒ 事件集相同;
        // events(in:) 對終點半開)。today/All-time 的 end=now 每次呼叫都不同,故不能只比 end。
        // v3.3 起點等價:cutoff 隨 now 連續前移,clamped start 每次不同 —— 兩起點都 ≤ 最舊
        // 事件 ⇒ 下界不切任何事件 ⇒ 事件集相同(穩態 cutoff ≤ oldest 恆命中;有過期未壓縮
        // 事件的暫態則保守重算,正確性優先)。
        let rev = ledger.revision
        let newest = ledger.newestEvent()?.timestamp
        let oldest = ledger.oldestTimestamp
        if let c = cachedProjectPage, c.revision == rev, c.pricingStamp == pricingStamp,
           c.start == range.start || (oldest.map { c.start <= $0 && range.start <= $0 } ?? true),
           c.end == range.end || (newest.map { c.end > $0 && range.end > $0 } ?? true) {
            var data = c.data
            data.range = range
            return data
        }
        var totals = TokenBreakdown.zero
        var cost = CostResult.zero
        ledger.forEachEvent(in: range) { e in
            totals = totals + e.tokens
            cost = cost + self.pricing.cost(of: e)
        }
        // M2b:projects 與 projectModels 由**同一趟** walk 產出(§3/§10 M1)。Usage-M3 B 後 page-build = 2 walks
        // (此處 totals + projectSummariesWithModels);global model aggregation 已移到 `modelPage`(Models 分頁)。
        // `projectModels` 是 A1 hover preview 的資料來源,**保留**。
        let (projects, projectModels) = ledger.projectSummariesWithModels(in: range, pricing: pricing)
        let data = ProjectPageData(
            range: range,
            projects: projects,
            totals: totals,
            cost: cost,
            projectModels: projectModels,
            revision: rev,
            pricingStamp: pricingStamp
        )
        cachedProjectPage = (rev, pricingStamp, range.start, range.end, data)
        return data
    }

    /// Usage-M3 B:Models 分頁投影 —— **恰一趟** walk(`modelSummaries`),自有快取槽(`cachedModelPage`)。
    /// `now` 只供 retained-window clamp 的時刻注入(預設 = 現在;測試用以固定 cutoff),不改語意。
    public func modelPage(range requested: DateInterval, now: Date = Date()) -> ModelPageData {
        ledger.snapshot { buildModelPage(range: requested, now: now) }
    }

    private func buildModelPage(range requested: DateInterval, now: Date) -> ModelPageData {
        // 正規化**先於**快取鍵(owner B 契約 / xcheck a1b-r1 guard (a)):clamp 進 retained window 後的**有效**區間
        // 才是鍵與儲存的身分 —— 兩個原始起點皆早於 cutoff 的請求是同一個查詢,必須落同一鍵、回同一份投影;
        // 回傳的 `range` 亦為有效區間(UI/身分戳記看到的是實際聚合的區間)。
        let range = UsageLedger.clampToRetained(requested, retentionDays: settings.retentionDays, now: now)
        // 命中判定與 projectPage 逐字同義(起點等價 / 終點等價,見該處註解);只是槽不同。
        let rev = ledger.revision
        let newest = ledger.newestEvent()?.timestamp
        let oldest = ledger.oldestTimestamp
        if let c = cachedModelPage, c.revision == rev, c.pricingStamp == pricingStamp,
           c.start == range.start || (oldest.map { c.start <= $0 && range.start <= $0 } ?? true),
           c.end == range.end || (newest.map { c.end > $0 && range.end > $0 } ?? true) {
            var data = c.data
            data.range = range
            return data
        }
        let models = ledger.modelSummaries(in: range, pricing: pricing)   // 唯一的一趟 walk
        // 每個事件恰歸一列(provider × attribution 分割全集)⇒ 列和 == 事件和;不另跑 totals walk。
        var totals = TokenBreakdown.zero
        var cost = CostResult.zero
        for m in models {
            totals = totals + m.tokens
            cost = cost + m.cost
        }
        let data = ModelPageData(range: range, models: models, totals: totals, cost: cost,
                                 revision: rev, pricingStamp: pricingStamp)
        cachedModelPage = (rev, pricingStamp, range.start, range.end, data)
        return data
    }

    /// Trends 分頁資料:近 `days` 天的日聚合 + 使用連續天數 + 週對比。純本機、零新依賴。
    public func trendsData(days: Int, now: Date = Date()) -> TrendsData {
        ledger.snapshot { buildTrends(days: days, now: now) }
    }

    private func buildTrends(days: Int, now: Date) -> TrendsData {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        // 快取:世代 + 天數 + 本地日未變 ⇒ 事件集與日界皆相同(end=now 前移但無新事件)。
        // xcheck r1(三鏡收斂)再加三個維度,任何一個不成立就重算:
        // (1) newest **嚴格早於** computedAt:帳本若含「時間戳 ≥ 上次計算時刻」的事件
        //     (來源日誌時鐘偏移),end=now 前移會把它納入 —— revision 不變也必須失效
        //     (projectPage 的 newest 條件同思想)。等號不可命中:區間半開,ts == end
        //     的事件被當時的計算排除,等號命中會讓它同日內永遠隱形(xcheck r2 三鏡)。
        // (2) computedAt ≤ now:系統時鐘回撥後,舊快取的 end 反而比現在寬 —— 不得沿用;
        // (3) 時區身分:同一 `today` 瞬間在歷史 offset 不同的時區下,日桶邊界不同。
        // (4) v3.3 §1 起點等價(P0-B impl xcheck r1 sol-F1;鏡射 projectPage):streak 綁
        //     retained window 後 cutoff 是結果的輸入,而 cutoff 隨 now(與 retentionDays)變動。
        //     快取記下**當時實際使用**的 cutoff,不從現行 retentionDays 反推;兩個 cutoff 皆
        //     ≤ 最舊事件 ⇒ 下界不切任何事件 ⇒ 事件集相同(穩態恆命中;有過期未壓縮事件的
        //     暫態保守重算,收斂時點不得由 compaction timing 決定)。
        let retained = UsageLedger.retainedInterval(retentionDays: settings.retentionDays, now: now)
        let lastWeekStart = cal.date(byAdding: .day, value: -13, to: today) ?? today
        let lastWeekComplete = retained.start <= lastWeekStart
        let oldest = ledger.oldestTimestamp
        if let c = cachedTrends, c.revision == ledger.revision, c.pricingStamp == pricingStamp,
           c.days == days, c.day == today,
           c.computedAt <= now,
           (ledger.newestEvent()?.timestamp ?? .distantPast) < c.computedAt,
           c.timeZoneID == TimeZone.current.identifier,
           (oldest.map { c.cutoff <= $0 && retained.start <= $0 } ?? true) {
            var data = c.data
            data.lastWeekComplete = lastWeekComplete   // follows retentionDays, which the cache key does not cover
            return data
        }
        trendsRecomputeCount += 1
        let start = cal.date(byAdding: .day, value: -(max(1, days) - 1), to: today) ?? today
        let dailyInterval = UsageLedger.clampToRetained(DateInterval(start: start, end: now),
                                                        retentionDays: settings.retentionDays, now: now)
        let daily = ledger.dailyBuckets(in: dailyInterval, pricing: pricing)
        let streak = ledger.usageStreak(in: retained, now: now)   // v3.3 §1:streak 綁 retained window
        let thisWeekStart = cal.date(byAdding: .day, value: -6, to: today) ?? today
        let thisWeekInterval = UsageLedger.clampToRetained(DateInterval(start: thisWeekStart, end: now),
                                                           retentionDays: settings.retentionDays, now: now)
        let lastWeekInterval = UsageLedger.clampToRetained(DateInterval(start: lastWeekStart, end: thisWeekStart),
                                                           retentionDays: settings.retentionDays, now: now)
        let thisWeek = ledger.totals(in: thisWeekInterval).total
        let lastWeek = ledger.totals(in: lastWeekInterval).total
        let data = TrendsData(rangeDays: days, startDay: start, endDay: today, daily: daily,
                              streak: streak, thisWeekTokens: thisWeek, lastWeekTokens: lastWeek,
                              lastWeekComplete: lastWeekComplete)
        cachedTrends = (ledger.revision, pricingStamp, days, today, now, TimeZone.current.identifier,
                        retained.start, data)
        return data
    }

    // MARK: 報告

    public func reportData(kind: ReportKind, now: Date = Date()) -> ReportData {
        ledger.snapshot { buildReport(kind: kind, now: now) }
    }

    private func buildReport(kind: ReportKind, now: Date) -> ReportData {
        let period: DateInterval
        let title: String
        switch kind {
        case .today:
            period = .today(now: now)
            title = "Daily Usage Report"
        case let .range(r, t):
            // v3.3 §1/B3:報告期間 clamp 進 retained window(CLI 已於入口 min-clamp 天數並
            // 明示告知;此處為所有 .range caller 的兜底,same-now)。
            period = UsageLedger.clampToRetained(r, retentionDays: settings.retentionDays, now: now)
            title = t
        }
        let dash = dashboard(now: now)

        // 單趟累加期間總量 / 成本 / 逐 provider 分量 / 日總量(原本 materialize 期間事件
        // 陣列後做多趟 filter+reduce;92 天期間為實測熱點)。
        struct ProviderAcc { var tokens = TokenBreakdown.zero; var cost = CostResult.zero }
        let cal = Calendar.current
        var totals = TokenBreakdown.zero
        var cost = CostResult.zero
        var perProvider: [String: ProviderAcc] = [:]
        var dayTotals: [Date: Int] = [:]
        let wantsDayBuckets = period.duration > 48 * 3600
        ledger.forEachEvent(in: period) { e in
            let c = self.pricing.cost(of: e)
            totals = totals + e.tokens
            cost = cost + c
            var acc = perProvider[e.providerId] ?? ProviderAcc()
            acc.tokens = acc.tokens + e.tokens
            acc.cost = acc.cost + c
            perProvider[e.providerId] = acc
            if wantsDayBuckets {
                dayTotals[cal.startOfDay(for: e.timestamp), default: 0] += e.tokens.total
            }
        }

        var providerRows: [ProviderDaySummary] = []
        for adapter in adapters where settings.enabledProviders.contains(adapter.providerId) {
            let acc = perProvider[adapter.providerId] ?? ProviderAcc()
            providerRows.append(ProviderDaySummary(providerId: adapter.providerId, displayName: adapter.displayName,
                                                   tokens: acc.tokens, cost: acc.cost))
        }

        // 期間 ≤ 48 小時用小時刻度,否則用日刻度。
        var buckets: [(String, Int)] = []
        if !wantsDayBuckets {
            let df = DateFormatter(); df.dateFormat = "MM-dd HH:00"
            buckets = ledger.hourlyBuckets(in: period, calendar: cal).map { (df.string(from: $0.start), $0.tokens) }
        } else {
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
            buckets = dayTotals.keys.sorted().map { (df.string(from: $0), dayTotals[$0]!) }
        }

        let models = ledger.modelSummaries(in: period, pricing: pricing)
        var pricingRows: [ModelPrice] = []
        var unknown: [(String, Int)] = []
        for m in models {
            if let p = pricing.price(providerId: m.providerId, modelId: m.modelId) {
                if !pricingRows.contains(p) { pricingRows.append(p) }
            } else if m.cost.unknownModelTokens > 0 {
                // provider 自行回報成本的模型(如 opencode/kimi:unknownModelTokens == 0、
                // providerReportedUSD > 0)不是「未定價」——不得列入 unknown 誤導讀者。
                // 標籤走封閉 modelLabel(unattributed → "unattributed";modelId 現為 String?)。
                unknown.append((m.providerId + "/" + PrivacyRedaction.modelLabel(attribution: m.attribution), m.tokens.total))
            }
        }

        return ReportData(
            title: title,
            period: period,
            generatedAt: now,
            timezoneName: TimeZone.current.identifier,
            totals: totals,
            cost: cost,
            byProvider: providerRows,
            limitStates: dash.limitStates,
            projects: ledger.projectSummaries(in: period, pricing: pricing),
            models: models,
            buckets: buckets,
            pricingRows: pricingRows,
            unknownModels: unknown,
            dataQuality: dash.dataQuality,
            streak: ledger.usageStreak(in: UsageLedger.retainedInterval(retentionDays: settings.retentionDays, now: now),
                                       now: now),   // v3.3 §1:streak 綁 retained window
            dailyHeat: ledger.dailyBuckets(in: period)
        )
    }

    public func exportReport(kind: ReportKind, to url: URL) throws {
        let data = reportData(kind: kind)
        let html = ReportGenerator.generateHTML(data)
        try html.data(using: .utf8)!.write(to: url, options: .atomic)
    }

    // MARK: 計價

    public func modelsSeenWithPricing(days: Int = 30, now: Date = Date()) -> [(model: ModelUsageSummary, price: ModelPrice?)] {
        // §5/D1:pricing-override 面板列出「可定價的模型」。`.unattributed` 是無模型可定價的桶
        // (override 無法為 nil-model 定價),故排除 —— 亦確保絕不出現舊 `?? "unknown"` 偽模型列。
        ledger.modelSummaries(in: .trailing(days: days, now: now), pricing: pricing)
            .filter { $0.attribution != .unattributed }
            .map { ($0, pricing.price(providerId: $0.providerId, modelId: $0.modelId)) }
    }

    // MARK: F17 信任層

    /// 現有 local 源的 DataSourceStatus(契約 v5 §1:per-source 原子單位;officialAPI 源
    /// 屬 F3+,#73 boundary 已核准、實作另行落地 —— 本方法零網路)。
    /// local 源 health 只有 ok / stale / transientError 三態(契約 §5)。
    public func dataSourceStatuses(now: Date = Date()) -> [DataSourceStatus] {
        adapters.map { adapter in
            let pid = adapter.providerId
            let enabled = settings.enabledProviders.contains(pid)
            let avail = adapter.detectAvailability()
            // presence 優先序:disabled > unavailable > active(契約 §1)。
            // unavailable 細分(xcheck f17-r1):adapter.roots 是 existence-filtered ——
            // roots 非空表示來源目錄存在(裝了)→ noSourceFiles;全空 → notInstalled。
            let presence: SourcePresence
            if !enabled {
                presence = .disabled
            } else if avail.available {
                presence = .active
            } else {
                presence = .unavailable(adapter.roots.isEmpty ? .notInstalled : .noSourceFiles)
            }
            let lastOk = providerLastOkAt[pid]
            // local scan 的 observation window:app 的 refresh tick 為分鐘級,取 5 分鐘上限
            // (契約 §3:「window = refresh 週期上限(預設 tick 分鐘級)」)。
            let window: TimeInterval = 300
            let assess = Freshness.assessObservation(lastObservedOk: lastOk, window: window,
                                                     currentlyStale: providerStaleFlags[pid] ?? false,
                                                     now: now)
            providerStaleFlags[pid] = assess.isStale   // 遲滯記憶
            let machine: SourceHealth = refreshErrors[pid] != nil ? .transientError : .ok
            let health = HealthDisplay.effective(machine: machine, isStale: assess.isStale)
            var note = assess.note
            let newest = ledger.newestEvent(providerId: pid)?.timestamp
            // 資料時戳超前(future event)也是時鐘異常(契約 §3「檔案時戳超前」;xcheck f17-r1)
            if note == .none, let n = newest, n > now { note = .clockChanged }
            if note == .none, (parseErrorCounts[pid] ?? 0) > 0 { note = .parseWarnings }
            return DataSourceStatus(
                providerId: pid, kind: .localLogs,
                presence: presence, health: health,
                lastObservedOk: lastOk, lastAttemptAt: providerLastAttemptAt[pid],
                newestDataAt: newest,
                attemptCount: providerAttemptCounts[pid] ?? 0,
                provenanceNote: note,
                recoveryAction: HealthDisplay.recovery(for: health, presence: presence, cli: pid))
        }
    }

    public func addPricingOverride(_ price: ModelPrice) {
        var overrides = AtomicJSON.read([ModelPrice].self, from: pricingOverridesURL) ?? []
        overrides.removeAll { $0.providerId == price.providerId && $0.modelId == price.modelId }
        var p = price
        p.userOverride = true
        overrides.append(p)
        try? AtomicJSON.write(overrides, to: pricingOverridesURL)
        pricing = PricingRegistry.loadDefault(overridesURL: pricingOverridesURL)
        pricingStamp &+= 1   // 價目變動 → 聚合快取全部失效
    }
}
