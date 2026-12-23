import Foundation
import UsageCore

// aipet:UsageCore 的無介面入口,供驗證與腳本使用。
//
// 行程安全設計:App 與 CLI 共用同一份本機資料。CLI 的 status/report 預設「唯讀」
// (直接渲染磁碟上的帳本與限額狀態,不掃描、不寫入),加上 --refresh 才會執行
// 寫入階段;所有寫入都由跨行程檔案鎖(refresh.lock)互斥。
//
// 用法:
//   aipet status [--refresh] [--full]     顯示各 provider 的限額與今日用量(預設抑制原始路徑/錯誤)
//   aipet usage [--json] [--schema 1]     今日用量 JSON 合約(L0:唯讀、離線、不含路徑)
//   aipet report [--refresh] [--out FILE] [--days N]   匯出 HTML 報告(預設今日)
//   aipet sources [--full]                說明各 adapter 讀取哪些本機檔案(預設隱藏自訂根路徑)
//   aipet reindex                         全量重建帳本索引(寫入,持鎖)
//   aipet rebaseline-opencode             【破壞性】把 OpenCode 目前可觀測的累計量立為新的
//                                         zero-delta 記帳基準;先前的總量不會被匯入

let args = CommandLine.arguments.dropFirst()
let command = args.first ?? "status"
let wantsRefresh = args.contains("--refresh")
// status/sources/reindex 預設抑制原始路徑/錯誤原文(sink 政策見 StatusRenderer);--full 印原文。
// reindex 完成後同樣印 status 文字 → 警語必須涵蓋(codex impl-review SEV2)。
let wantsFull = args.contains("--full")
if wantsFull, command == "status" || command == "sources" || command == "reindex" {
    FileHandle.standardError.write(
        "⚠ --full output may contain full local paths and raw provider/error text — don't paste it publicly.\n"
            .data(using: .utf8)!)
}

func value(for flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), args.index(after: i) < args.endIndex else { return nil }
    return args[args.index(after: i)]
}

let dataDir = AppPaths.dataDirectory()
// 與 GUI 同源的設定(settings.json 的 core 欄位):閾值、啟用的 provider。
let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings.loadShared(dataDir: dataDir))

let semaphore = DispatchSemaphore(value: 0)

Task {
    defer { semaphore.signal() }
    switch command {
    case "usage":
        if wantsRefresh {
            fputs("usage: --refresh is not supported (read-only cached state; use `aipet status --refresh` first)\n", stderr)
            exit(2)
        }
        if args.contains("--schema") {
            guard let raw = value(for: "--schema"), let schema = Int(raw), schema == UsageCLIJSON.schemaVersion else {
                fputs("usage: --schema must be \(UsageCLIJSON.schemaVersion)\n", stderr)
                exit(2)
            }
        }
        guard args.contains("--json") else {
            fputs("usage: requires --json (optional --schema \(UsageCLIJSON.schemaVersion))\n", stderr)
            exit(2)
        }
        // The JSON never emits Today-tab charts (hourly, projects, models), so skip building them.
        let dash = await coordinator.dashboard(todayChrome: false)
        let settings = await coordinator.currentSettings()
        let text = UsageCLIJSON.renderSchema1(
            dashboard: dash,
            enabledProviders: settings.enabledProviders,
            pricesAsOf: UsageCLIJSON.defaultPricesAsOf()
        )
        print(text)
        return

    case "status", "report", "reindex":
        let start = Date()
        let mutating = wantsRefresh || command == "reindex"
        var headline: String

        let dash: DashboardState
        var outcomeForExit: RefreshOutcome?   // #48 §7:reindex exit-code 判定用
        if mutating {
            let outcome = await coordinator.refresh(fullReindex: command == "reindex")
            outcomeForExit = outcome
            dash = outcome.dashboard
            let elapsed = String(format: "%.2fs", Date().timeIntervalSince(start))
            headline = outcome.skipped
                ? "refresh skipped — showing cached data (see notes below for why)"   // 具體原因(鎖/進行中/狀態讀取失敗)在 dataQuality;不再一律謊稱持鎖(codex C-MF8)
                : "refresh \(elapsed), +\(outcome.insertedEvents) events"
        } else {
            dash = await coordinator.dashboard()
            headline = "cached local data (read-only; add --refresh to rescan provider logs)"
        }

        if command == "report" {
            let days = value(for: "--days").flatMap(Int.init)
            let kind: ReportKind
            if let days, days > 1 {
                // v3.3 B3(owner SETTLED):--days > retention ⇒ effectiveDays = min(N, retention);
                // 接受指令、只顯示 retained 窗、明示 clamp 不 silent(非 error、非假裝取得 N 天)。
                let retention = await coordinator.currentSettings().retentionDays
                let effectiveDays = min(days, retention)
                if days > retention {
                    print("note: only the most recent \(retention) days are retained; " +
                          "showing \(retention) days instead of the requested \(days).")
                }
                kind = .range(.trailing(days: effectiveDays),
                              title: "Usage Report — last \(effectiveDays) days")
            } else {
                kind = .today
            }
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
            let fileName = "AIPetUsage-Report-\(df.string(from: Date())).html"
            let url: URL
            if let dir = value(for: "--out-dir") {
                // launchd 排程無法做 shell 日期展開,故由 CLI 於執行時產生檔名 + 建立資料夾。
                let dirURL = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                } catch {
                    print("export failed: cannot create --out-dir \(dirURL.path): \(error)")
                    exit(1)
                }
                url = dirURL.appendingPathComponent(fileName)
            } else if let out = value(for: "--out") {
                url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
            } else {
                url = URL(fileURLWithPath: fileName)
            }
            do {
                try await coordinator.exportReport(kind: kind, to: url)
                print("report written: \(url.path)  (\(headline))")
            } catch {
                print("export failed: \(error)")
                exit(1)
            }
            return
        }

        // 渲染邏輯(含 sink 隱私政策)集中在 StatusRenderer(純函式、可測試)。
        // D46:相對時間片段(`resets in …`)全用同一個 `now`;dashboard 組裝時的 now 即
        // `generatedAt`,直接沿用 → 渲染與資料同一時間基準,不另讀系統時鐘。
        print(StatusRenderer.statusText(dashboard: dash, headline: headline, full: wantsFull, now: dash.generatedAt))

        // #48 §7:reindex 因 monotonic gate 阻擋而 preserve 任一 requested provider 時,
        // 回傳**文件化、可區分**的非零狀態(exit 3;1=export 失敗、4=重建未執行)。
        // 輸出僅 count-only(細節在 data-quality notes 的固定樣板)。
        if command == "reindex", mutating {
            if let outcome = outcomeForExit {
                let names = Dictionary(dash.snapshots.map { ($0.providerId, $0.displayName) }, uniquingKeysWith: { a, _ in a })
                ReindexSummary.lines(outcomes: outcome.providerOutcomes, skipped: outcome.skipped) { names[$0] ?? $0 }
                    .forEach { print($0) }
                if outcome.skipped { exit(4) }   // nothing ran (lock held, refresh in progress, unreadable state)
            }
            let blocked = outcomeForExit?.providerOutcomes.values.filter {
                if case .preservedHistoryMismatch = $0 { return true } else { return false }
            }.count ?? 0
            if blocked > 0 {
                print("reindex blocked for \(blocked) provider(s) — history preserved (exit 3; see data-quality notes)")
                exit(3)
            }
        }

    case "sources":
        print(StatusRenderer.sourcesText(infos: await coordinator.adapterInfos(), full: wantsFull))

    case "rebaseline-opencode":
        // #50 O4 recovery:顯式 accounting reset。語義必須不可誤解 —— 先講清楚效果再執行。
        FileHandle.standardError.write(
            ("Re-baselining OpenCode accounting.\n"
             + "Existing OpenCode cumulative totals will become the new zero-delta baseline. "
             + "Historical totals before this point will not be imported.\n").data(using: .utf8)!)
        switch await coordinator.rebaselineCumulative(providerId: "opencode") {
        case .ok(let n):
            print("OpenCode accounting re-baselined — \(n) session incarnation(s) established at zero delta.")
        case .failed(let why):
            FileHandle.standardError.write("re-baseline failed: \(why)\n".data(using: .utf8)!)
            exit(1)
        case .outcomeUnknown(let why):
            // R5:不得說成「失敗且未變更」—— 結果未知,需人工對帳。
            FileHandle.standardError.write(
                ("re-baseline OUTCOME UNKNOWN: \(why)\n"
                 + "The authority file may or may not have been replaced, and its durability across "
                 + "sudden power loss is uncertain. Do not retry blindly — re-run `aipet status` to "
                 + "reconcile before relying on OpenCode figures.\n").data(using: .utf8)!)
            exit(2)
        }

    default:
        print("usage: aipet [status|usage|report|sources|reindex] [--refresh] [--full] [--out FILE] [--days N] [--json] [--schema 1]")
        print("  --full   status/sources/reindex: print raw local paths and raw error text (default output suppresses them; do not paste --full output publicly)")
    }
}

semaphore.wait()
