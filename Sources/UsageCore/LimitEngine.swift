import Foundation

/// 核心層設定(app 設定的子集,CLI 也能使用)。
public struct CoreSettings: Codable, Sendable {
    public var enabledProviders: Set<String>
    public var warnThresholdPercent: Double
    public var dangerThresholdPercent: Double
    public var staleAfterMinutes: Int
    public var retentionDays: Int
    /// App 與 CLI 共用的設定來源:app 寫入的 settings.json 內含 `core` 欄位。
    /// CLI 一律經由此函式讀取,確保閾值/啟用清單與 GUI 一致。
    public static func loadShared(dataDir: URL) -> CoreSettings {
        struct SettingsFile: Codable { var core: CoreSettings? }
        let url = dataDir.appendingPathComponent("settings.json")
        if let file = AtomicJSON.read(SettingsFile.self, from: url), let core = file.core {
            return core
        }
        return CoreSettings()
    }

    // grok-code 預設啟用:未安裝 grok 時 adapter 回報 unavailable,
    // 由既有的 OnboardingCard 呈現「未偵測到」;已存檔的使用者設定不受預設值影響。
    public init(enabledProviders: Set<String> = ["codex", "claude-code", "grok-code", "cursor-ide"],
                warnThresholdPercent: Double = 80,
                dangerThresholdPercent: Double = 95,
                staleAfterMinutes: Int = 30,
                retentionDays: Int = 92) {
        self.enabledProviders = enabledProviders
        self.warnThresholdPercent = warnThresholdPercent
        self.dangerThresholdPercent = dangerThresholdPercent
        self.staleAfterMinutes = staleAfterMinutes
        self.retentionDays = retentionDays
    }
}

/// 限額引擎:把 provider 回報的 rate-limit 讀值折疊成「provider 全域」狀態。
/// 規則(政策 = docs/DATA_SOURCES.md「Limit calculation policy」):同一限額窗口內,
/// 較舊/較低的來源事件不得拉低已知百分比;向下修正只有兩條合法通道 —
/// (a) 窗口翻轉、(b) 連續兩筆 observedAt 嚴格遞增且各低於現值 0.5pt 以上的官方讀數
///(方案升級/後端重算)。(b) 標 `corrected`,僅 surface 24h。
/// **#49 I2 修訂(owner,2026-08-13;supersede 舊「同窗無條件 max」措辭)**:committed
/// observedAt 之前(含 equal)的觀測對 committed value 完全 inert——timestamp 是唯一
/// mutation authority,任何方向皆然;首次接觸的整段歷史例外。此使 crash/watermark-loss
/// 後的 replay 冪等(不重抬、不重發 crossings)。
public final class LimitEngine {

    struct PercentSample: Codable, Equatable {
        var at: Date
        var percent: Double
    }

    /// 換窗候選:窗口翻轉需連續兩筆同窗讀數確認(見 fold);跨批次/重啟持久化。
    struct PendingWindow: Codable, Equatable {
        var percent: Double
        var resetsAt: Date?
        var observedAt: Date
        var windowMinutes: Int
        var count: Int
    }

    /// 同窗「向下修正」候選(與換窗候選 `pending` 各司其職,互不相涉):
    /// 官方同窗讀數持續走低(方案升級/後端重算)需連續兩筆 observedAt 嚴格遞增確認,
    /// 單筆抖低不得下修(重放同樣被 observedAt 規則擋下)。
    struct PendingDecrease: Codable, Equatable {
        var percent: Double
        var observedAt: Date
        var count: Int
    }

    struct PersistedWindow: Codable, Equatable {
        var percent: Double
        var resetsAt: Date?
        var observedAt: Date
        var sourceObservedAt: Date? = nil
        var windowMinutes: Int
        var corrected: Bool
        var expiryHandled: Bool
        var history: [PercentSample]
        /// 舊版 state 檔沒有此欄位 → 解碼為 nil。
        var pending: PendingWindow? = nil
        /// 同窗下修候選/時點/原因(v0.1 alpha 後新增;舊 state 檔解碼為 nil)。
        var pendingDecrease: PendingDecrease? = nil
        var correctedAt: Date? = nil
        var correctedReason: CorrectionReason? = nil
    }

    struct PersistedProvider: Codable, Equatable {
        var primary: PersistedWindow?
        var secondary: PersistedWindow?
        var planType: String?
        /// Codex 5h「消失」時點(週-only 快照的 observedAt)。不新於此的殘留 5h 讀數(如封存
        /// session 檔以新路徑被重掃重放)不得復活已凍結的 5h 槽。舊 state 檔解碼為 nil。
        var codexFiveHourAbsentSince: Date? = nil

        /// Early versions could store a weekly window as the five-hour one.
        mutating func dropWindowsOfWrongLength(codex: Bool) {
            if let window = primary, window.windowMinutes != 300 {
                primary = nil
                // Older five-hour readings still in the logs must not fill the slot again.
                if codex { codexFiveHourAbsentSince = max(codexFiveHourAbsentSince ?? .distantPast, window.observedAt) }
            }
            if let window = secondary, window.windowMinutes != 10080 { secondary = nil }
        }

        /// Their resets are not announced any more.
        mutating func markEndedWindowsHandled(now: Date) {
            if let end = primary?.resetsAt, end < now { primary?.expiryHandled = true }
            if let end = secondary?.resetsAt, end < now { secondary?.expiryHandled = true }
        }
    }

    private var store: [String: PersistedProvider]
    /// `limits-state.json`, or nil = in memory (tests).
    private let fileURL: URL?
    private let durabilityOps: DurabilityOps
    /// The state of the file that is certainly on disk. In any other state (another process wrote it, or a save failed
    /// halfway) a power cut could bring older limits back, so `save` makes sure of it first.
    private var durable = LedgerJournal.Stamp.missing
    func hasState(providerId: String) -> Bool { store[providerId] != nil }
    /// Set when the stored limits cannot be read; nothing is written while it is set. `reload` retries.
    public private(set) var loadError: Error?
    /// #49 R3:derived-state(sweep)持久化失敗的可觀測旗標——loud-but-nonblocking,
    /// coordinator 讀後入 refreshQualityNotes;絕不 retroactively 否定已 durable 的 provider ingest,
    /// 絕不擋 watermark(derived 可由 durable ledger/limits 重算)。每輪 refresh 起始清空一次。
    public private(set) var derivedSaveError: Error?

    public convenience init(fileURL: URL?) { self.init(fileURL: fileURL, durabilityOps: .production) }

    /// For tests: `durabilityOps` can make saving fail.
    init(fileURL: URL?, durabilityOps: DurabilityOps) {
        self.fileURL = fileURL
        self.durabilityOps = durabilityOps
        store = [:]
        reload()
    }

    /// #49 AM-8: the first failure stays until the coordinator starts the next refresh; a later success does not clear it.
    func clearDerivedFailure() { derivedSaveError = nil }

    private func recordDerivedFailure(_ error: Error) {
        if derivedSaveError == nil { derivedSaveError = error }
    }

    /// Another process may have stored newer limits. If they cannot be read, the ones in memory stay.
    public func reload() {
        guard let fileURL else { return }
        do {
            store = try AtomicJSON.readOrThrow([String: PersistedProvider].self, from: fileURL) ?? [:]
            for id in store.keys { store[id]?.dropWindowsOfWrongLength(codex: id == "codex") }
            loadError = nil
        } catch {
            loadError = error
        }
    }

    private func save(replacing old: [String: PersistedProvider]) throws {
        if let loadError { throw loadError }
        guard let fileURL else { return }
        let file = LedgerJournal(url: fileURL, ops: durabilityOps)
        if store != old {
            try durabilityOps.replace(fileURL, with: AtomicJSON.encoder().encode(store))
        } else if try file.stamp() != durable {
            try file.confirmDurable()
        } else {
            return
        }
        durable = try file.stamp()
    }

    // MARK: - 讀值折疊

    /// 併入新的 rate-limit 讀值,回傳觸發的轉變(重置/跨閾值/耗盡)。
    ///
    /// `now`:重置「慶祝/通知」新鮮度閘(resetRecency)所比對的當下時刻。**正式呼叫端
    /// (UsageCoordinator)一律傳真實 now**;nil(測試/重放便利)= 以本批最新讀數的
    /// observedAt+1s 視為當下 —— 即「讀數被即時處理」的語義,fold 邏輯本身照常受測。
    /// app 關閉跨過翻轉、重開後才掃到的舊翻轉證據(observedAt 距 now 太遠)只默默採納
    /// 新窗,不得再說「剛剛重置」(grok SEV1 round-2:ingest 先於 sweep,重開時新讀數
    /// 已在磁碟上 → fold 是補發陳舊慶祝的主要路徑,不是罕見邊角)。
    /// #49 owner contract:scan-consuming ingest 的三態結果——watermark 推進與否由此定,
    /// 比裸 throws 更能釘死 join contract(「全 replay duplicate」不因未寫檔而被當 failure)。
    public enum IngestResult {
        /// replay/no-op 未改變 durable logical state → 無需重寫 → watermark 可前進。
        case unchanged
        /// state 已變且 durable save 成功 → watermark 可前進 → transitions 可交付。
        case committed([LimitTransition])
        /// durable commit 未成立 / outcome unknown → watermark 不可前進 → provider error 可觀測。
        /// 顯式決策(reviewable):本輪已生成的 transitions **不交付**——寧丟一次通知,不發
        /// 「durable 未記」的假一致;replay 收斂後(fold 單調)該 crossing 不再重發。
        case failed(Error)
    }

    /// `firstContact`: nothing is known about this provider yet, so its whole history is folded without the
    /// two-reading confirmation that protects an established value from blips.
    /// `isHistory`: the logs are read from the start. That is no news: nothing is announced, and windows that ended
    /// meanwhile are stored as handled.
    public func ingest(readings: [RateLimitReading], settings: CoreSettings, firstContact: Bool = false,
                       isHistory: Bool = false, now: Date? = nil) -> IngestResult {
        var transitions: [LimitTransition] = []
        let sorted = readings.sorted { $0.observedAt < $1.observedAt }
        // #49: `.failed` restores the whole snapshot, so memory never holds what was not stored.
        let backup = store
        let effectiveNow = now ?? sorted.last.map { $0.observedAt.addingTimeInterval(1) } ?? Date()
        for reading in sorted {
            var provider = store[reading.providerId] ?? PersistedProvider()
            if let plan = reading.planType { provider.planType = plan }
            if let w = reading.primary {
                // Codex 5h tombstone 之持久化(見下方 codexFiveHourAbsentSince):不新於「5h 已消失」
                // 時點的殘留 5h 讀數(如已封存 session 檔以新路徑被重掃重放)不得復活已凍結的 5h 槽;
                // 較新的合法 5h 讀數(Codex 恢復 5h)則正常折疊並解除凍結。
                if reading.providerId == "codex", let absent = provider.codexFiveHourAbsentSince,
                   reading.observedAt <= absent {
                    // 略過:過期殘留,不得復活已凍結的 5h
                } else {
                    provider.primary = fold(window: provider.primary, reading: w, observedAt: reading.observedAt,
                                            providerId: reading.providerId, windowName: "5h",
                                            settings: settings, firstContact: firstContact, now: effectiveNow,
                                            transitions: &transitions)
                    if reading.providerId == "codex" { provider.codexFiveHourAbsentSince = nil }
                }
            }
            if let w = reading.secondary {
                provider.secondary = fold(window: provider.secondary, reading: w, observedAt: reading.observedAt,
                                          providerId: reading.providerId, windowName: "weekly",
                                          settings: settings, firstContact: firstContact, now: effectiveNow,
                                          transitions: &transitions)
            }
            // Codex 的每筆 rate_limits 是完整快照:若回報了「週」窗卻沒有「5h」窗,代表 5h 此刻不存在
            // (如 Codex 暫撤 5h)→ 清掉 5h 槽(tombstone)並記錄消失時點,而非沿用舊值 ghost —— 連
            // 封存重放也保持凍結,不再冒出 0% 環。僅在此讀數不舊於現任 5h 時才清。
            // 反向「有 5h 無週」屬 primary-only 部分更新(testPrimaryOnlyReadingsDoNotDisturbStaleWeekly),
            // 保留舊週值,不 tombstone 週槽。僅限 Codex(原子快照);Claude 分窗讀數與 plan-only 不受影響。
            if reading.providerId == "codex", reading.primary == nil, reading.secondary != nil,
               reading.observedAt >= (provider.primary?.observedAt ?? .distantPast) {
                provider.primary = nil
                // 只前進不倒退:亂序遲到的較舊週-only 快照不得把消失時點拉回而讓中間的殘留 5h 復活。
                provider.codexFiveHourAbsentSince = max(provider.codexFiveHourAbsentSince ?? .distantPast, reading.observedAt)
            }
            store[reading.providerId] = provider
        }
        if isHistory {
            transitions = []
            for id in Set(readings.map(\.providerId)) { store[id]?.markEndedWindowsHandled(now: effectiveNow) }
        }
        do {
            try save(replacing: backup)
            return store == backup ? .unchanged : .committed(transitions)
        } catch {
            // Another provider's save may now replace the file by one without these readings. That is fine: they come
            // again, because the caller keeps the scan marks (and Codex' live readings) after `.failed`.
            store = backup
            return .failed(error)
        }
    }

    /// tests-only shim(@testable;production 一律走三態 `ingest`):展開三態為 transitions,
    /// 供既有測試延用;`.failed` 直接 fatalError——測試環境的 save 不應失敗。
    func ingestTransitions(readings: [RateLimitReading], settings: CoreSettings,
                           firstContact: Bool = false, now: Date? = nil) -> [LimitTransition] {
        switch ingest(readings: readings, settings: settings, firstContact: firstContact, now: now) {
        case .unchanged: return []
        case .committed(let t): return t
        case .failed(let e): fatalError("test-shim ingest failed: \(e)")
        }
    }

    private func fold(window stored: PersistedWindow?, reading: RateLimitWindowReading, observedAt: Date,
                      providerId: String, windowName: String, settings: CoreSettings,
                      firstContact: Bool, now: Date,
                      transitions: inout [LimitTransition]) -> PersistedWindow {
        // 翻轉證據(本讀數)距當下太久 → 狀態照常採納,但不得發「剛剛重置」的慶祝/通知。
        let rolloverIsFresh = now.timeIntervalSince(observedAt) <= Self.resetRecency
        guard var current = stored else {
            return PersistedWindow(percent: reading.usedPercent, resetsAt: reading.resetsAt,
                                   observedAt: observedAt, sourceObservedAt: reading.sourceObservedAt,
                                   windowMinutes: reading.windowMinutes,
                                   corrected: false, expiryHandled: false,
                                   history: [PercentSample(at: observedAt, percent: reading.usedPercent)])
        }

        let sameWindow = isSameWindow(current.resetsAt, reading.resetsAt)
        let looksLikeNilRollover = current.resetsAt == nil && reading.resetsAt == nil
            && reading.usedPercent < current.percent - 20

        if sameWindow && !looksLikeNilRollover {
            // 只有「晚於候選最後觀測」的現任讀數才能證明現任在候選之後仍存活 →
            // 候選作廢;亂序/重放的較舊現任讀數不得打斷進行中的確認。
            if let p = current.pending, observedAt > p.observedAt { current.pending = nil }
            let previous = current.percent
            if !firstContact, observedAt <= current.observedAt {
                // #49 I2(supersede #44「同窗無條件 max」的 monotonic-guard 措辭):committed
                // observedAt 之前(**含 equal**,owner 拍板不用 max tie-break)的觀測不得 mutate
                // committed value —— timestamp 是唯一 mutation authority;這使 decrease-ending
                // batch 的 replay 冪等(S2:[90@t1,30@t2,29@t3] commit 後,90@t1 不得抬回)。
                // 完全 inert:不動 percent/resetsAt/windowMinutes/observedAt/history
                //(與 testOldObservationsAreFullyInert 同向;首次接觸不受此 gate)。
                return current
            }
            // Refresh-stamped re-read of the committed source line (only Grok sets sourceObservedAt: it re-reads
            // its billing tail with observedAt = refresh time): only the stamp would move, so stay inert — an
            // idle refresh must not write to the file. Not while a candidate is pending (a later refresh must still confirm or cancel it), and
            // not without a source time (display age then falls back to observedAt). Times compare as stored:
            // the file keeps whole seconds and is read again every refresh, while billing ts carry ms.
            if !firstContact, stored?.pending == nil, current.pendingDecrease == nil,
               let source = reading.sourceObservedAt,
               Self.samePersistedInstant(source, current.sourceObservedAt),
               reading.usedPercent == current.percent,
               Self.samePersistedInstant(reading.resetsAt, current.resetsAt),
               reading.windowMinutes <= 0 || reading.windowMinutes == current.windowMinutes {
                return current
            }
            if firstContact {   // older history of a value nobody has seen yet: nothing to label as corrected
                current.percent = reading.usedPercent
                current.pendingDecrease = nil
            } else if reading.usedPercent < previous - 0.5, observedAt > current.observedAt {
                // 同窗官方下修(方案升級/後端重算)需連續兩筆 observedAt 嚴格遞增的
                // 較低讀數確認;期間 percent 與 observedAt 皆凍結(單調防護照舊),
                // 重放(observedAt 未前進)不可自我確認。第二筆採「最新值」——
                // 兩筆間的小幅回升(60→45.0→45.4)仍屬同一次下修事件。
                if var p = current.pendingDecrease {
                    // 以持久化的整秒精度比較,重啟截斷小數後重放仍不可自我確認。
                    if observedAt > p.observedAt, !Self.samePersistedInstant(observedAt, p.observedAt) {
                        p.percent = reading.usedPercent
                        p.observedAt = observedAt
                        p.count += 1
                        if p.count >= 2 {
                            current.percent = reading.usedPercent
                            current.corrected = true
                            current.correctedAt = observedAt
                            current.correctedReason = .official
                            current.observedAt = observedAt
                            current.sourceObservedAt = reading.sourceObservedAt
                            current.pendingDecrease = nil
                            current.history.append(PercentSample(at: observedAt, percent: reading.usedPercent))
                            if current.history.count > 48 { current.history.removeFirst(current.history.count - 48) }
                        } else {
                            current.pendingDecrease = p
                        }
                    }
                } else {
                    current.pendingDecrease = PendingDecrease(percent: reading.usedPercent,
                                                              observedAt: observedAt, count: 1)
                }
                if let r = reading.resetsAt { current.resetsAt = r }
                if reading.windowMinutes > 0 { current.windowMinutes = reading.windowMinutes }
                return current
            } else {
                // 單調防護:同窗口內只允許上升(舊面板不得覆蓋新聚合值)。
                // ≈同值/上升讀數要「晚於候選最後觀測」才能作廢下修候選 —— 亂序遲到的
                // 高值讀數(觀測時間早於候選)無法反證候選之後的狀態(與換窗 pending 同律)。
                current.percent = max(previous, reading.usedPercent)
                if let p = current.pendingDecrease, observedAt > p.observedAt {
                    current.pendingDecrease = nil
                }
            }
            current.observedAt = max(current.observedAt, observedAt)
            current.sourceObservedAt = reading.sourceObservedAt
            if let r = reading.resetsAt { current.resetsAt = r }
            if reading.windowMinutes > 0 { current.windowMinutes = reading.windowMinutes }
            if current.percent > previous {
                appendCrossings(previous: previous, now: current.percent, providerId: providerId,
                                windowName: windowName, settings: settings, transitions: &transitions)
            }
            if current.history.last?.percent != current.percent {
                current.history.append(PercentSample(at: observedAt, percent: current.percent))
                if current.history.count > 48 { current.history.removeFirst(current.history.count - 48) }
            }
            return current
        }

        if looksLikeNilRollover {
            // nil-reset 來源沒有 resetsAt 可比對窗口身分,維持既有行為:>20 點驟降即視為翻轉;
            guard observedAt > current.observedAt else { return current }
            if current.percent >= 30, reading.usedPercent < current.percent - 20, !current.expiryHandled,
               rolloverIsFresh {
                transitions.append(.reset(providerId: providerId, window: windowName))
            }
            return PersistedWindow(percent: reading.usedPercent, resetsAt: reading.resetsAt,
                                   observedAt: observedAt, sourceObservedAt: reading.sourceObservedAt,
                                   windowMinutes: reading.windowMinutes,
                                   corrected: false, expiryHandled: false,
                                   history: [PercentSample(at: observedAt, percent: reading.usedPercent)])
        }

        // 窗口不同(resets_at 相差 ≥120s)。後端偶發「假重置」抖動:單筆讀數宣稱窗口
        // 剛重置(used≈0、resets_at 更晚),數秒後回滾 — 故不能以「resets_at 較晚者勝」
        // 仲裁(最後一次抖動會永久佔住槽位、擋掉之後所有真讀數)。改為:
        //   1) 只考慮不舊於現任觀測的讀數(重掃舊檔天然被擋);
        //   2) 觀測當下已過期的「新窗口」必為殘留資料,不採信;
        //   3) 換窗需連續兩筆同窗讀數確認(pending 持久化,可跨批次/重啟累計);
        //   4) 現任窗口一旦有新讀數即作廢候選(見上方同窗分支)。
        guard observedAt >= current.observedAt else { return current }
        if let candidateReset = reading.resetsAt, candidateReset <= observedAt { return current }

        // 換窗需兩筆確認的唯一情境:現任窗口「可證明存活」(有具體 resets_at 且尚未到期)
        // 卻收到不同窗讀數 — 這正是後端抖動的形態。其餘情況維持原有的第一筆即接管:
        // 現任已過期 = 預期中的翻轉(讀數恢復不必多等一筆);現任無 resets_at = 無從
        // 證明存活,snapshot 型來源(如探針落地檔)可能長時間不產生第二筆新觀測。
        // 若抖動恰在這些間隙搶佔,佔位窗隨即成為「可證明存活」的現任,真讀數兩筆內
        // 即可換回,不會如舊制永久卡死。
        let incumbentProvablyLive = current.resetsAt.map { $0 > observedAt } ?? false
        if !incumbentProvablyLive {
            if current.percent >= 30, reading.usedPercent < current.percent - 20, !current.expiryHandled,
               rolloverIsFresh {
                transitions.append(.reset(providerId: providerId, window: windowName))
            }
            return PersistedWindow(percent: reading.usedPercent, resetsAt: reading.resetsAt,
                                   observedAt: observedAt, sourceObservedAt: reading.sourceObservedAt,
                                   windowMinutes: reading.windowMinutes,
                                   corrected: false, expiryHandled: false,
                                   history: [PercentSample(at: observedAt, percent: reading.usedPercent)])
        }

        // 現任窗口可證明存活卻收到「不同窗」讀數:抖動的唯一形態 → 需兩筆確認。
        //
        // 刻意「不」要求候選的 resets_at 晚於現任(舊制的 b > a):抖動窗的 resets_at
        // 永遠較晚(觀測時刻+整窗長),若要求較晚才可接管,抖動一旦搶佔成功,真實窗
        // (resets_at 較早)就永遠無法奪回 — 這正是本次修正的原始事故。反向風險
        // (殘留來源把存活現任回滾到較早窗)被兩道既有防線壓低:現任只要再發聲一筆
        // 就作廢候選,且萬一誤接管,真實窗同樣兩筆內奪回,不會永久卡死。
        if var p = current.pending, isSameWindow(p.resetsAt, reading.resetsAt) {
            // 同一筆讀數的重放(observedAt 未前進)不得自我確認。
            // 以持久化的整秒精度比較,重啟截斷小數後重放仍不可自我確認。
            guard observedAt > p.observedAt, !Self.samePersistedInstant(observedAt, p.observedAt) else { return current }
            p.count += 1
            // 候選窗內同樣適用單調防護:亂序的較低樣本不得拉低接管值。
            p.percent = max(p.percent, reading.usedPercent)
            p.resetsAt = reading.resetsAt
            p.observedAt = observedAt
            if reading.windowMinutes > 0 { p.windowMinutes = reading.windowMinutes }
            if p.count >= 2 {
                // 已確認換窗。expiryHandled 表示 sweepExpiredWindows 已為此窗發過重置,不重複。
                if current.percent >= 30, p.percent < current.percent - 20, !current.expiryHandled,
                   rolloverIsFresh {
                    transitions.append(.reset(providerId: providerId, window: windowName))
                }
                return PersistedWindow(percent: p.percent, resetsAt: p.resetsAt,
                                       observedAt: p.observedAt, sourceObservedAt: reading.sourceObservedAt,
                                       windowMinutes: p.windowMinutes,
                                       corrected: false, expiryHandled: false,
                                       history: [PercentSample(at: p.observedAt, percent: p.percent)])
            }
            current.pending = p
            return current
        }

        // 新候選(尚無 pending,或與 pending 屬不同窗):同樣要求觀測時間前進。
        if let p = current.pending, observedAt <= p.observedAt { return current }
        current.pending = PendingWindow(percent: reading.usedPercent, resetsAt: reading.resetsAt,
                                        observedAt: observedAt, windowMinutes: reading.windowMinutes,
                                        count: 1)
        return current
    }

    /// Equal as persisted: `AtomicJSON` encodes `.iso8601`, which truncates to the whole second, so a fresh
    /// sub-second time and its reloaded copy share the same floored second (and different seconds never match).
    static func samePersistedInstant(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case let (a?, b?): return a.timeIntervalSince1970.rounded(.down) == b.timeIntervalSince1970.rounded(.down)
        case (nil, nil): return true
        default: return false
        }
    }

    private func isSameWindow(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case let (a?, b?): return abs(a.timeIntervalSince(b)) < 120
        case (nil, nil): return true
        default: return false
        }
    }

    private func appendCrossings(previous: Double, now: Double, providerId: String, windowName: String,
                                 settings: CoreSettings, transitions: inout [LimitTransition]) {
        for threshold in [settings.warnThresholdPercent, settings.dangerThresholdPercent] {
            if previous < threshold, now >= threshold {
                transitions.append(.crossedThreshold(providerId: providerId, window: windowName,
                                                     percent: now, threshold: threshold))
            }
        }
        if previous < 99.5, now >= 99.5 {
            transitions.append(.exhausted(providerId: providerId, window: windowName))
        }
    }

    /// 掃描已過期的窗口(resets_at 已過),觸發一次性的重置轉變。
    /// 重置「慶祝/通知」的新鮮度門檻:邊界已過超過此時長 → 靜默處理(狀態照常摺疊,
    /// 只是不發 transition)。寵物與通知的措辭是「剛剛重置」;app 睡過/關閉跨過邊界後,
    /// 首次刷新補發的是陳舊消息,一天前的 reset 不該說 "just reset"(codex SEV1 round-2)。
    static let resetRecency: TimeInterval = 15 * 60

    public func sweepExpiredWindows(now: Date = Date()) -> [LimitTransition] {
        let backupForSweep = store   // #49:候選語義(失敗整份還原)
        var transitions: [LimitTransition] = []
        var changed = false
        for (providerId, var provider) in store {
            var providerChanged = false
            for keyPath in [\PersistedProvider.primary, \PersistedProvider.secondary] {
                guard var w = provider[keyPath: keyPath], let resetsAt = w.resetsAt,
                      resetsAt < now, !w.expiryHandled else { continue }
                // 新鮮度閘:過期太久的 reset 只靜默標記(expiryHandled 照設,不重複檢查),不慶祝。
                let windowName = keyPath == \PersistedProvider.primary ? "5h" : "weekly"
                if w.percent >= 30, now.timeIntervalSince(resetsAt) <= Self.resetRecency {
                    transitions.append(.reset(providerId: providerId, window: windowName))
                }
                w.expiryHandled = true
                if keyPath == \PersistedProvider.primary {
                    provider.primary = w
                } else { provider.secondary = w }
                providerChanged = true
            }
            if providerChanged {
                store[providerId] = provider
                changed = true
            }
        }
        guard changed else { return transitions }
        // #49 amendment:durable-marker-before-delivery —— marker 未 durable 前不得交付 reset
        //(否則 persist 失敗 + recency 窗內 reload ⇒ 同一 reset 重發 = invariant 2 違反)。
        // 失敗:整份還原候選、記 loud、0 transitions、下輪重算重試;crash-after-commit-before-
        // delivery 仍可能漏一次通知 = 既定 at-most-once 方向(owner)。
        do { try save(replacing: backupForSweep) } catch {
            store = backupForSweep
            recordDerivedFailure(error)
            return []
        }
        return transitions
    }

    // MARK: - 對外狀態組裝

    public func limitState(providerId: String, ledger: UsageLedger, settings: CoreSettings,
                           now: Date = Date()) -> ProviderLimitState {
        let lastEvent = ledger.newestRetainedEvent(providerId: providerId,
                                                   retentionDays: settings.retentionDays, now: now)   // v3.3 §1a:staleness 走 retained
        let burn = ledger.burnRatePerHour(providerId: providerId, window: 3600, now: now)

        // Claude Code: an official window that expired is unknown, not zero (see `hasUsableWindow`).
        if providerId == "claude-code" {
            return claudeState(settings: settings, now: now, lastEvent: lastEvent, burn: burn)
        }
        return readingBackedState(providerId: providerId, settings: settings, now: now,
                                  lastEvent: lastEvent, burn: burn)
    }

    /// 過期官方窗口的活動反證容差:帳本活動需領先官方檔觀測時間超過此值,
    /// 才視為「讀數已停更」。避免 reset 邊界上讀數與 JSONL 同時更新的競態誤判。
    static let expiredEvidenceTolerance: TimeInterval = 60

    /// 單一官方窗口是否仍值得信任:
    /// 1. 窗口尚未 reset → 可信。
    /// 1b. 5h 窗:reset 已過 → 不可信;無 resets_at 時只信任一個窗長(5h)內的讀數。
    ///     以下 2、3 只適用週窗。
    /// 2. 已過期,但帳本在 reset 之後有新活動、而官方讀數一直沒再更新 →
    ///    立即不可信(百分比未知),不得讓 recovered 0% 撐滿 24h。
    /// 3. 已過期且無活動反證(閒置)→ reset 後 24h 內仍代表「已恢復」的最近狀態。
    private func hasUsableWindow(_ window: PersistedWindow?, now: Date, lastEventAt: Date?) -> Bool {
        guard let window else { return false }
        if let reset = window.resetsAt, reset > now { return true }
        // 5h 窗:reset 已過、或無 resets_at 且讀數已超過一個窗長 → 不可信(未知)。
        // 帳本看不到共用同一額度的其他用量(如 claude.ai),
        // 「recovered 0%」與「舊值」都是捏造;百分比為 nil。
        if window.windowMinutes <= 300 {
            if window.resetsAt != nil { return false }
            return now.timeIntervalSince(window.observedAt) <= Double(window.windowMinutes) * 60
        }
        if let reset = window.resetsAt, let lastEventAt,
           lastEventAt > reset,
           lastEventAt.timeIntervalSince(window.observedAt) > Self.expiredEvidenceTolerance {
            return false
        }
        return now.timeIntervalSince(window.observedAt) < 24 * 3600
    }

    private func claudeState(settings: CoreSettings, now: Date, lastEvent: UsageEvent?, burn: Double) -> ProviderLimitState {
        let provider = store["claude-code"]
        let fiveUsable = hasUsableWindow(provider?.primary, now: now, lastEventAt: lastEvent?.timestamp)
        let weeklyUsable = hasUsableWindow(provider?.secondary, now: now, lastEventAt: lastEvent?.timestamp)
        var state = readingBackedState(providerId: "claude-code", settings: settings, now: now,
                                       lastEvent: lastEvent, burn: burn)
        if !fiveUsable {
            state.fiveHour = LimitWindowState(windowMinutes: 300, confidence: .unknown)
            state.projectedExhaustionAt = nil
        }
        if !weeklyUsable { state.weekly = LimitWindowState(windowMinutes: 10080, confidence: .unknown) }
        state.fiveHourOfficial = Self.officialStatus(persisted: provider?.primary != nil, usable: fiveUsable)
        state.weeklyOfficial = Self.officialStatus(persisted: provider?.secondary != nil, usable: weeklyUsable)
        state.lastReadingAt = [fiveUsable ? provider?.primary?.observedAt : nil,
                               weeklyUsable ? provider?.secondary?.observedAt : nil].compactMap { $0 }.max()
        state.warning = deriveWarning(fiveHour: state.fiveHour, weekly: state.weekly, settings: settings,
                                      lastEventAt: lastEvent?.timestamp, lastReadingAt: state.lastReadingAt, now: now)
        return state
    }

    /// persisted && usable → usable;persisted && !usable → expiredUnusable;!persisted → absent。
    private static func officialStatus(persisted: Bool, usable: Bool) -> OfficialWindowStatus {
        guard persisted else { return .absent }
        return usable ? .usable : .expiredUnusable
    }

    private func readingBackedState(providerId: String, settings: CoreSettings, now: Date,
                                    lastEvent: UsageEvent?, burn: Double) -> ProviderLimitState {
        let provider = store[providerId]

        func windowState(_ w: PersistedWindow?, defaultMinutes: Int) -> LimitWindowState {
            guard let w else {
                return LimitWindowState(windowMinutes: defaultMinutes, confidence: .unknown)
            }
            if let resetsAt = w.resetsAt, resetsAt < now {
                // 窗口已過期:視為已恢復,等待新讀值。
                return LimitWindowState(usedPercent: 0, resetAt: nil,
                                        windowMinutes: w.windowMinutes, confidence: .estimated)
            }
            let shownAt = w.sourceObservedAt ?? w.observedAt
            let age = now.timeIntervalSince(shownAt)
            let confidence: Confidence = age > 6 * 3600 ? .stale : .high
            // corrected 是一次性事件的標示,不是永久狀態:組裝層統一以 correctedAt 閘 24h,
            // UI/報告/CLI 全部消費點同步治癒;舊 state(corrected=true 但無 correctedAt)不 surface。
            let correctionVisible = w.corrected
                && (w.correctedAt.map { now.timeIntervalSince($0) <= 24 * 3600 } ?? false)
            return LimitWindowState(usedPercent: w.percent, resetAt: w.resetsAt,
                                    windowMinutes: w.windowMinutes, confidence: confidence,
                                    corrected: correctionVisible,
                                    correctedAt: correctionVisible ? w.correctedAt : nil,
                                    correctedReason: correctionVisible ? w.correctedReason : nil,
                                    observedAt: shownAt)
        }

        let fiveHour = windowState(provider?.primary, defaultMinutes: 300)
        let weekly = windowState(provider?.secondary, defaultMinutes: 10080)

        var projected: Date?
        if let w = provider?.primary, let rate = percentSlopePerHour(w.history, now: now), rate > 0.5,
           let percent = fiveHour.usedPercent, percent < 100 {
            projected = now.addingTimeInterval((100 - percent) / rate * 3600)
        }

        let warning = deriveWarning(fiveHour: fiveHour, weekly: weekly, settings: settings,
                                    lastEventAt: lastEvent?.timestamp, lastReadingAt: provider?.primary?.observedAt,
                                    lastWeeklyReadingAt: provider?.secondary?.observedAt,
                                    now: now)
        return ProviderLimitState(
            providerId: providerId,
            fiveHour: fiveHour,
            weekly: weekly,
            burnRateTokensPerHour: burn,
            projectedExhaustionAt: projected,
            lastEventAt: lastEvent?.timestamp,
            lastReadingAt: provider?.primary?.observedAt ?? provider?.secondary?.observedAt,
            warning: warning,
            planType: provider?.planType,
            lastSourceDescription: lastEvent.map { "\($0.sourceKind) event at \(LocalTime.format($0.timestamp))" },
            // reading-backed 路徑沒有 useOfficial 概念:slot 在 → usable(過期的合成 0% 亦然;四態由 confidence 區分),
            // slot 空(從未有 / 已 tombstone)→ absent。
            fiveHourOfficial: provider?.primary == nil ? .absent : .usable,
            weeklyOfficial: provider?.secondary == nil ? .absent : .usable
        )
    }

    private func percentSlopePerHour(_ history: [PercentSample], now: Date) -> Double? {
        let recent = history.filter { now.timeIntervalSince($0.at) < 2 * 3600 }
        guard let first = recent.first, let last = recent.last,
              last.at.timeIntervalSince(first.at) >= 900, last.percent > first.percent else { return nil }
        let hours = last.at.timeIntervalSince(first.at) / 3600
        return (last.percent - first.percent) / hours
    }

    private func deriveWarning(fiveHour: LimitWindowState, weekly: LimitWindowState, settings: CoreSettings,
                               lastEventAt: Date?, lastReadingAt: Date?, lastWeeklyReadingAt: Date? = nil,
                               now: Date) -> WarningState {
        let newestReadingAt = [lastReadingAt, lastWeeklyReadingAt].compactMap { $0 }.max()
        guard lastEventAt != nil || newestReadingAt != nil else { return .noData }
        let percents = [fiveHour.usedPercent, weekly.usedPercent].compactMap { $0 }
        if percents.contains(where: { $0 >= 99.5 }) { return .exhausted }
        if percents.contains(where: { $0 >= settings.warnThresholdPercent }) { return .warning }
        // 資料陳舊:近期有事件,但 rate-limit 讀值明顯落後。
        if let lastEventAt, let lastReadingAt,
           lastEventAt.timeIntervalSince(lastReadingAt) > Double(settings.staleAfterMinutes) * 60 {
            return .stale
        }
        return .ok
    }
}
