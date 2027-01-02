import Foundation

// F3 Grok 官方額度(Phase 1;boundary 修訂 #73 已核准)。本檔是**純邏輯層**:
// request 構造、narrow key 解碼、versioned decoder、401 重試門檻 —— 零 I/O、零網路、
// 時刻注入,GUI 接線層(GrokQuotaChecker)只負責 session/輪詢/狀態曝露。
// 契約:docs/PHASE1_DATA_CONTRACT.internal.md v5(§2 credits 列、§4 Grok 列、§5 狀態機);
// 硬線:token 永不寫回/refresh(Grok refresh 會輪替並弄掉使用者 CLI 登入)、
// 永不持久化、錯誤封閉詞彙、consume 類端點不存在於本 provider。

// MARK: - Key 解碼(narrow;真實 `~/.grok/auth.json` = OIDC 憑證庫,token 巢狀)

public enum GrokKeyParser {
    public static let maxAuthFileBytes = 1_048_576   // >1MB 拒讀(同 opencode ‡ 列)

    /// 解析三分(F3 hotfix;live-validated 2026-08-09,見 micro-brief):
    /// - `.key`:選出的可用 session token(narrow:僅 `key`/`expires_at` 曾被 materialize)。
    /// - `.malformed`:非 JSON / 非「物件之字典」/ 超限 → transientError(可能寫入中途;可重試)。
    /// - `.formatUnrecognized`:合法 JSON 物件但無任一 entry 產出可用 key(含空 `{}`)→ auth
    ///   格式不符;呼叫端映射到既有 `.schemaBreaking`(凍結、零外呼、升級/手動才 re-probe)。
    public enum Result: Equatable, Sendable {
        case key(String)
        case malformed
        case formatUnrecognized
    }

    /// 真實 shape:頂層 = `"<oidc_issuer>::<account-id>"` → 帳號物件 的字典;token 巢狀為 `key`。
    /// narrow:自訂 init **只**讀 `key` + `expires_at`;`refresh_token` / email / 其他 profile
    /// PII 因未列於 CodingKeys 而永不 materialize(且這兩欄型別怪異也 try? 成 nil,不拋錯)。
    private struct Entry: Decodable {
        let key: String?
        let expiresAt: String?
        private enum CodingKeys: String, CodingKey { case key; case expiresAt = "expires_at" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)   // 非 keyed(值為字串/陣列/數字/null)→ throw
            key = try? c.decodeIfPresent(String.self, forKey: .key)
            expiresAt = try? c.decodeIfPresent(String.self, forKey: .expiresAt)
        }
    }

    /// per-entry 容錯:單一壞 entry 不得使整個 store 解碼拋錯(合法 sibling 不被誤殺)。
    private struct Lenient: Decodable {
        let entry: Entry?
        init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
    }

    private struct Candidate { let account: String; let key: String; let expiry: Date? }

    public static func parse(data: Data, now: Date) -> Result {
        guard data.count <= maxAuthFileBytes else { return .malformed }
        guard let store = try? JSONDecoder().decode([String: Lenient].self, from: data) else {
            return .malformed   // 非 JSON、或非「物件之字典」(陣列/scalar/壞)→ transient
        }
        var candidates: [Candidate] = []
        for (account, wrap) in store {
            guard let e = wrap.entry, let k = e.key, !k.isEmpty else { continue }
            candidates.append(Candidate(account: account, key: k,
                                        expiry: e.expiresAt.flatMap(ISO8601.parseInternetDateTime)))
        }
        guard let best = candidates.min(by: { sortKey($0, now: now) < sortKey($1, now: now) }) else {
            return .formatUnrecognized   // 合法物件但無可用 key(含空 {})→ 格式不符(非 transient)
        }
        return .key(best.key)
    }

    /// deterministic selector(micro-brief §1):字典序 tuple —— 未過期(0)< 未知(1)< 過期(2);
    /// x.ai issuer 優先;晚 `expires_at` 優先;最後 account 字典序作決定性 tie-break。缺/壞
    /// `expires_at` = 未知(band 1),**絕不**判過期。
    private static func sortKey(_ c: Candidate, now: Date) -> (Int, Int, Double, String) {
        let band: Int
        if let e = c.expiry { band = e > now ? 0 : 2 } else { band = 1 }
        let issuer = isXaiIssuer(c.account) ? 0 : 1
        let negExpiry = c.expiry.map { -$0.timeIntervalSince1970 } ?? 0
        return (band, issuer, negExpiry, c.account)
    }

    /// issuer host **精確**比對(不用子字串:`auth.x.ai.evil.com` 不得偽裝成 x.ai —— r2 luna 安全項)。
    /// account key 形如 `<issuer-url>::<account-id>`;取 issuer 段解析 host,須為 `x.ai` 或其子網域。
    private static func isXaiIssuer(_ account: String) -> Bool {
        let issuer = account.components(separatedBy: "::").first ?? account
        guard let host = URLComponents(string: issuer)?.host?.lowercased() else { return false }
        return host == "x.ai" || host.hasSuffix(".x.ai")
    }
}

// MARK: - 快照與結果(封閉詞彙)

/// 額度快照(boundary #73;本身不寫檔。但經 `GrokChromeDisplay.normalizeLimitState` 套到 chrome 後,
/// app 會把四捨五入的 %、reset 時間與觀測時間寫入 widget snapshot `widget-snapshot.json`(App Support,
/// 另視條件寫 App Group 與 `/Users/Shared` mirror,最多三處)—— 見 docs/DATA_BOUNDARY.md「Widget snapshot」)。
public struct GrokQuotaSnapshot: Sendable, Equatable {
    public var usedPercent: Double            // 顯示值(≤100;provider-reported)
    /// raw 值 >100 時為 true(owner 裁示:clamp 只是顯示強健性,**不得把 upstream
    /// anomaly 靜默變成「正常 100%」**—— UI 據此標示,F17 可記 dataQuality)。
    public var reportedPercentOverflow: Bool
    public var periodStart: Date?
    public var periodEnd: Date?               // = 重置時間
    public var planName: String?
    public var fetchedAt: Date

    public init(usedPercent: Double, reportedPercentOverflow: Bool = false,
                periodStart: Date?, periodEnd: Date?,
                planName: String?, fetchedAt: Date) {
        self.usedPercent = usedPercent
        self.reportedPercentOverflow = reportedPercentOverflow
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.planName = planName
        self.fetchedAt = fetchedAt
    }
}

/// 抓取結果(封閉;UI 文案與 F17 事件都由此映射,原始錯誤內文永不外洩)。
public enum GrokQuotaOutcome: Sendable, Equatable {
    case success(GrokQuotaSnapshot)
    case noUsageData(periodEnd: Date?) // 有效 200;不讀 usage %,只保留可信的 billing period end
    case noKey                    // 檔案不存在(未登入)→ presence .unavailable(notLoggedIn)
    case credentialUnreadable     // 檔在但讀不了/壞 → transientError;絕不誘導重登(契約 §4)
    case keyRejected              // 401 → health .authExpired(重登提示;§4 重試門檻)
    case rateLimited(retryAfterSeconds: Double?)   // 429(Retry-After 有效才帶值)
    case schemaBreaking           // root 非物件等結構破壞 → 立即 schemaKilled(契約 §5;缺/壞 % 改走 .noUsageData/.badReply)
    case invalidBody              // JSON 壞 → ×3 連續才 schemaKilled
    case endpointGone             // 404/410(端點消失)→ ×3 連續才 schemaKilled(獨立計數)
    case serverError              // 5xx → transientError(退避)
    case badReply                 // 超限/非 JSON content/不可信回應 → transientError
    case networkError             // timeout/DNS/TLS → transientError

    /// F17 狀態機事件映射(單一真相:GUI 不得自行翻譯)。
    public var observationEvent: SourceObservationEvent {
        switch self {
        case .success, .noUsageData: return .success   // 有效 200 = 源健康;無 % 只是資料暫缺,非源故障
        case .keyRejected: return .authRejected
        case .rateLimited: return .rateLimited
        case .schemaBreaking: return .schemaBreaking
        case .invalidBody: return .invalidBody
        case .endpointGone: return .endpointGone
        case .noKey, .credentialUnreadable, .serverError, .badReply, .networkError: return .transportFailure
        }
    }
}

// MARK: - Engine(request / response;純函數)

public enum GrokQuotaEngine {
    public static let maxResponseBytes = 262_144
    public static let host = "cli-chat-proxy.grok.com"

    /// 唯一 egress(boundary #73):GET /v1/billing?format=credits。
    /// headers:Authorization Bearer(session token)+ X-XAI-Token-Auth: xai-grok-cli
    /// (CLI 自身的識別 header,非 UA 冒充;無 OS 字串、無用量資料)。
    public static func request(key: String, appVersion: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://\(host)/v1/billing?format=credits")!)  // unwrap-ok: URL literal with a fixed host
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("xai-grok-cli", forHTTPHeaderField: "X-XAI-Token-Auth")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AIPetUsage/\(appVersion)", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// 回應必須仍來自唯一 host(縱深防禦;redirect 已拒,此為第二道)。
    public static func isTrustedResponse(url: URL?) -> Bool {
        url?.host == host && url?.scheme == "https"
    }

    /// versioned decoder(契約 §5 + F3 hotfix 分類):
    /// - root 非物件 → schemaBreaking(唯一 evidence-backed 結構破壞;立即 kill)
    /// - root 含 `error`(非 null)→ .badReply(明確 error-envelope,無論 config 是否在)
    /// - 無 `config` 物件 → .badReply(無法辨識/error;transient,不清 401 門檻、不 kill)
    /// - 有 `config` 且含數值 `creditUsagePercent`、`currentPeriod.type` 為 weekly(或缺)→ `.success`
    ///   (= 官方 `grok /usage` 的「Weekly limit」,同一回應同一欄位;#79 修正 4755bb5 的誤判)
    /// - 有 `config` 但缺/非數值 %,或 period 非 weekly(例如 monthly,不得塞進 weekly 欄),或 `weeklyReset` 不給 reset(無日期、任一日期讀不懂/已過/超過 400 天),或 period 欄位型別不對 → .noUsageData(periodEnd:)
    /// - JSON 壞 → invalidBody(×3 才 kill,狀態機管);未知欄位 = additive → 容忍。
    public static func parseResponse(statusCode: Int, data: Data, now: Date) -> GrokQuotaOutcome {
        switch statusCode {
        case 200:
            break
        case 401:
            return .keyRejected
        case 429:
            return .rateLimited(retryAfterSeconds: nil)   // Retry-After 由呼叫端以 header 補
        case 500...599:
            return .serverError
        case 404, 410:
            return .endpointGone   // 端點消失 = schema 級變更(契約 §5:×3 → kill,獨立計數)
        default:
            return .badReply   // 403/400/408/其他 → transientError 類(不誘導重登)
        }
        guard data.count <= maxResponseBytes else { return .badReply }
        guard let anyRoot = try? JSONSerialization.jsonObject(with: data) else {
            return .invalidBody          // JSON 壞 → ×3 升級
        }
        guard let root = anyRoot as? [String: Any] else {
            return .schemaBreaking       // 合法 JSON 但非物件 = 結構型別錯 → 立即 kill(r1 ultra#6)
        }
        // 明確 error-envelope(200 但含非-null `error`)→ .badReply,無論 config 是否在。
        if let err = root["error"], !(err is NSNull) { return .badReply }
        // 必須是可辨識的 billing envelope(有 `config` 物件);無 config → .badReply(transient:不標健康、
        // 不清 401 門檻、保留 last-good、不 kill)。
        guard let config = root["config"] as? [String: Any] else { return .badReply }
        // 有給但型別/格式不對的 period 欄位 → 不顯示 %(與 unified.jsonl 解碼一致;缺或 null 才視為未提供)。
        func present(_ v: Any?) -> Bool { v != nil && !(v is NSNull) }
        let rawPeriod = config["currentPeriod"]
        let period = rawPeriod as? [String: Any]
        if present(rawPeriod) && period == nil { return .noUsageData(periodEnd: nil) }
        if present(period?["type"]) && !(period?["type"] is String) { return .noUsageData(periodEnd: nil) }
        let rawBillingEnd = config["billingPeriodEnd"]
        if present(rawBillingEnd) && !(rawBillingEnd is String) { return .noUsageData(periodEnd: nil) }
        if present(period?["end"]) && !(period?["end"] is String) { return .noUsageData(periodEnd: nil) }
        // 與 unified.jsonl 同一條 reset 規則:每個有給的日期都要讀得懂、未過、≤400 天;一個日期都沒有 → 不出 %。
        guard let periodEnd = weeklyReset(billingPeriodEnd: rawBillingEnd as? String,
                                          periodEnd: period?["end"] as? String, now: now) else {
            return .noUsageData(periodEnd: nil)
        }
        // `currentPeriod.type` 缺 → 視為 weekly(舊回應);明確非 weekly → 不 render(weekly 欄只收 weekly)。
        let periodType = period?["type"] as? String
        guard periodType == nil || periodType == "USAGE_PERIOD_TYPE_WEEKLY" else {
            return .noUsageData(periodEnd: periodEnd)
        }
        if let snap = snapshot(fromBillingConfig: config, periodEnd: periodEnd, now: now) {
            return .success(snap)
        }
        return .noUsageData(periodEnd: periodEnd)
    }

    /// Weekly reset rule shared by the network reply and the unified.jsonl reader (#79).
    /// Every date that is present must parse, lie in the future and be at most 400 days out; otherwise nil.
    /// No date at all → nil (a % without a reset would never expire). Both dates valid → the earlier one.
    public static func weeklyReset(billingPeriodEnd: String?, periodEnd: String?, now: Date) -> Date? {
        var dates: [Date] = []
        for raw in [billingPeriodEnd, periodEnd] {
            guard let raw else { continue }
            guard let d = ISO8601.parse(raw), d > now, d.timeIntervalSince(now) <= 400 * 86_400 else { return nil }
            dates.append(d)
        }
        return dates.min()
    }

    private static func snapshot(fromBillingConfig config: [String: Any],
                                 periodEnd: Date?, now: Date) -> GrokQuotaSnapshot? {
        let raw: Double?
        if let n = config["creditUsagePercent"] as? NSNumber {
            // JSON `true`/`false` are CFBoolean; integral percents (0/1/…) are CFNumber (also `is Bool` in Swift).
            if CFGetTypeID(n as CFTypeRef) == CFBooleanGetTypeID() {
                raw = nil
            } else {
                raw = n.doubleValue
            }
        } else if let d = config["creditUsagePercent"] as? Double {
            raw = d
        } else if let s = config["creditUsagePercent"] as? String, let d = Double(s) {
            raw = d
        } else {
            raw = nil
        }
        guard let pct = raw, pct.isFinite else { return nil }
        let overflow = pct > 100
        let used = min(100, max(0, pct))
        return GrokQuotaSnapshot(usedPercent: used, reportedPercentOverflow: overflow,
                                 periodStart: nil, periodEnd: periodEnd, planName: nil, fetchedAt: now)
    }
}

// MARK: - credential 讀取結果(契約 §4 生命週期表的三分;r1 三鏡:全塌 noKey 會把
// 「檔在但壞」誤導成重登)

public enum KeyLoadResult: Equatable, Sendable {
    case key(String)              // 合法讀出並選出可用 token
    case fileMissing              // 檔案不存在(未登入)→ presence .unavailable(notLoggedIn)
    case unreadable               // 檔在但讀不了/超限/JSON 壞/非物件 → transientError,絕不顯重登
    case authFormatUnrecognized   // 合法 JSON 物件但無可用 key(含空 {})→ 格式不符(呼叫端映射 schemaBreaking)
}

// MARK: - 顯示詞彙(封閉;UI 逐字使用,絕不含 token / 原始錯誤內文)

public extension GrokQuotaOutcome {
    /// 狀態句(無 snapshot 可顯時的整寬句;沿 OpenRouter 兩行呈現慣例)。
    var stateLine: String {
        switch self {
        case .success: return ""
        case .noUsageData: return "no usage data"
        case .noKey: return "not logged in — run grok once"
        case .credentialUnreadable: return "credential file unreadable — will retry"
        case .keyRejected: return "login expired — run grok once to re-log in"
        case .rateLimited: return "rate limited — will retry"
        case .schemaBreaking, .invalidBody, .endpointGone: return "provider changed format"
        case .serverError, .badReply, .networkError: return "can't reach Grok"
        }
    }
}

// MARK: - Checker 純決策核心(owner 六 lifecycle case 的可測落點)

/// GUI 殼(GrokQuotaChecker)只執行本 policy 的決策:toggle-off 零 egress、401 門檻
/// (手動 bypass)、結果 → F17 狀態機。單流與世代守衛(single-flight / late-response
/// suppression)復用 shipped 的 `OpenRouterFetchGate`(泛用純件,自有測試)。
public struct GrokQuotaPolicy: Sendable, Equatable {
    public private(set) var credGate = CredentialChangeGate()
    public private(set) var machine = SourceHealthMachine.State()

    public enum FetchDecision: Equatable, Sendable {
        case proceed
        case skipDisabled              // toggle off → 零 egress(結構性)
        case skipCredentialUnchanged   // 401 在案且檔未變 → 永久 skip(零外呼)
    }

    public init() {}

    /// tick / 手動時的外呼決策。手動 Refresh = 契約明文的第二條門檻(bypass credGate,
    /// 但**不** bypass enabled —— off 下手動也零 egress)。
    public func decision(enabled: Bool, currentStat: CredentialChangeGate.FileStat,
                         isManual: Bool) -> FetchDecision {
        guard enabled else { return .skipDisabled }
        if isManual { return .proceed }
        return credGate.shouldAttempt(currentStat: currentStat) ? .proceed : .skipCredentialUnchanged
    }

    /// 結果落地:F17 狀態機前進;401 → 以**抓取當下**的檔案身分上門檻(下一次仍 401 →
    /// 立即以新身分重新 blocked);成功 → 門檻解除。其他失敗不動門檻(401 門檻只管 401)。
    /// `statAtFetch = nil` 表示身分無法確定(read 前後 stat 不一致 = 檔案動盪中;
    /// r2 P6):401 **不上門檻**(下輪以新檔自然重試),machine 照常前進。
    public mutating func apply(outcome: GrokQuotaOutcome, statAtFetch: CredentialChangeGate.FileStat?) {
        machine = SourceHealthMachine.step(machine, outcome.observationEvent)
        switch outcome {
        case .keyRejected: if let stat = statAtFetch { credGate.noteRejected(stat: stat) }
        case .success, .noUsageData: credGate.clear()   // 兩者皆為 200(認證成功)→ 解除 401 門檻
        default: break
        }
    }

    /// 重啟 hydrate(r2 P7):persisted kill 存在且同版本 → 恢復凍結態(零外呼),
    /// 不經任何觀測事件。
    public mutating func restoreKilled() {
        machine = SourceHealthMachine.State(health: .schemaKilled)
    }

    /// schemaKilled 的顯式重試(app 版本變更自動一次 / 手動 re-enable;呼叫端 gate toggle-on)。
    public mutating func reactivate(probeOutcome: GrokQuotaOutcome, statAtFetch: CredentialChangeGate.FileStat?) {
        machine = SourceHealthMachine.reactivate(machine, probeResult: probeOutcome.observationEvent)
        if case .keyRejected = probeOutcome, let stat = statAtFetch { credGate.noteRejected(stat: stat) }
        if case .success = probeOutcome { credGate.clear() }
        if case .noUsageData = probeOutcome { credGate.clear() }   // 有效 200(認證成功)→ 解除門檻
    }
}

// MARK: - 401 重試門檻(契約 §4;純值語義)

/// 「401 後,API 外呼的唯一門檻 = credential 檔 mtime/size 變更、或使用者手動 Refresh ——
/// 無時間例外:檔案未變且無手動動作 → 永久 skip(零外呼、零 401 累積)。」
/// 呼叫端每 tick 對 auth 檔 cheap stat 後詢問本 gate;變更或手動 → 立即重試。
public struct CredentialChangeGate: Equatable, Sendable {
    public struct FileStat: Equatable, Sendable {
        public var mtime: Date?
        public var size: Int64?
        public var exists: Bool

        public init(mtime: Date?, size: Int64?, exists: Bool) {
            self.mtime = mtime
            self.size = size
            self.exists = exists
        }
    }

    private var rejectedAtStat: FileStat?   // 最近一次 401 時的檔案身分;nil = 無 401 待門

    public init() {}

    /// 401 發生時記錄當下檔案身分(呼叫端在收到 keyRejected 後呼叫)。
    public mutating func noteRejected(stat: FileStat) {
        rejectedAtStat = stat
    }

    /// 呼叫端於成功(或等效的有效 200,如 .noUsageData)時呼叫本函式解除門檻;其他結果不呼叫,門檻續留。
    public mutating func clear() {
        rejectedAtStat = nil
    }

    /// 這一 tick 可否外呼:無 401 在案 → 可;有 → 僅當檔案身分變更(mtime/size/存在性
    /// 任一不同)。手動 Refresh 由呼叫端繞過本 gate(契約明文的第二條門檻)。
    public func shouldAttempt(currentStat: FileStat) -> Bool {
        guard let rejected = rejectedAtStat else { return true }
        return currentStat != rejected
    }
}

// MARK: - Menu / pet chrome (one Grok row, weekly meter only)

public enum GrokChromeDisplay {
    public static let providerId = "grok-code"

  /// Grok has no 5h provider quota; optional official credits land on the weekly column only.
    public static func usesWeeklyOnlyMeter(_ id: String) -> Bool {
        id == providerId
    }

    public static func normalizeLimitState(_ state: ProviderLimitState,
                                           officialQuota: GrokQuotaSnapshot?, now: Date = Date()) -> ProviderLimitState {
        guard state.providerId == providerId else { return state }
        var s = state
        // Grok 無 5h 配額:不論有無官方 credits,5h 一律清空(契約:永不發佈 5h %)
        s.fiveHour = LimitWindowState(windowMinutes: 300, confidence: .unknown)
        // An ended billing period says nothing about the current one: fall back to the log reading.
        if let q = officialQuota, q.periodEnd.map({ $0 > now }) ?? true {
            // `creditUsagePercent` = Grok 的 weekly usage %(與 Grok CLI `/usage` 的 Weekly limit 同一欄位)。
            // Rendered on the weekly chrome column as a billing-period meter (docs/DATA_SOURCES.md); always estimated.
            s.weekly = LimitWindowState(usedPercent: q.usedPercent,
                                        resetAt: q.periodEnd,
                                        windowMinutes: 10_080,
                                        confidence: .estimated,
                                        observedAt: min(q.fetchedAt, now))
            // The snapshot's % is already clamped: carry its overflow flag onto the window that is shown.
            s.weekly.reportedPercentOverflow = q.reportedPercentOverflow ? true : nil
            s.todayActivityPercent = nil
            return s
        }
        // The log reading is the provider's own file, like Codex/Claude log readings: it keeps .high/.stale.
        // Do not mark it .estimated — ReportedLimitField would then show "Awaiting fresh provider reading"
        // instead of the % on the dashboard and CLI, and the token ring would replace the weekly meter.
        if state.weekly.usedPercent != nil, state.weekly.confidence == .high {
            s.todayActivityPercent = nil
        }
        return s
    }
}

/// Menu bar, widget, and badges: providers that never show a 5-hour meter column.
public enum LimitMeterChrome {
    public static func skipsFiveHourMeter(_ providerId: String) -> Bool {
        GrokChromeDisplay.usesWeeklyOnlyMeter(providerId)
            || CursorChromeDisplay.usesMonthlyOnlyMeter(providerId)
            || providerId == AntigravityQuotaDisplay.argonId
    }

    /// Chrome + reported capability: hide the 5h row/bar when the source never reports that window.
    public static func showsFiveHourLimitUI(providerId: String, reported: ProviderReportedLimits?) -> Bool {
        if skipsFiveHourMeter(providerId) { return false }
        if let reported, case .notProvidedBySource = reported.fiveHour { return false }
        return true
    }

    public static func periodLimitLabel(providerId: String) -> String {
        if CursorChromeDisplay.usesMonthlyOnlyMeter(providerId) { return "monthly" }
        return "weekly"
    }
}
