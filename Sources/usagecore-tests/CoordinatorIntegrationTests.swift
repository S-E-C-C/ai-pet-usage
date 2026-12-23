import Foundation
import UsageCore

// MARK: - Coordinator 整合冒煙測試(fixtures → refresh → dashboard → 匯出)

final class CoordinatorIntegrationTests: XCTestCase {
    func testEndToEndRefreshAndExport() throws {
        // 以 fixtures 建立假的 provider 根目錄
        let claudeRoot = makeTempDir()
        let claudeProj = claudeRoot.appendingPathComponent("-Users-dev-projects-demo-app")
        try FileManager.default.createDirectory(at: claudeProj, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixtureURL("claude-session.jsonl"),
                                         to: claudeProj.appendingPathComponent("s.jsonl"))
        let codexRoot = makeTempDir()
        let codexDay = codexRoot.appendingPathComponent("2026/01/15")
        try FileManager.default.createDirectory(at: codexDay, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixtureURL("codex-rollout.jsonl"),
                                         to: codexDay.appendingPathComponent("rollout-2026-01-15T09-00-00-x.jsonl"))

        let dataDir = makeTempDir()
        let coordinator = UsageCoordinator(
            dataDir: dataDir,
            // v3.3:fixture 為固定歷史日期(2026-01-15);本測試驗聚合/匯出管線,retention
            // 語義另由 RamP0B/RetentionVisibility 測試覆蓋 → 放大 retention 讓 fixture 在窗內。
            settings: CoreSettings(retentionDays: 3650),
            adapters: [CodexAdapter(roots: [codexRoot]), ClaudeCodeAdapter(roots: [claudeRoot], statuslineFiles: [], planConfigFiles: [])]
        )

        let expectation = DispatchSemaphore(value: 0)
        Task {
            let outcome = await coordinator.refresh()
            XCTAssertEqual(outcome.dashboard.snapshots.count, 2)
            XCTAssertGreaterThan(outcome.insertedEvents, 0)

            // 兩個 provider 都有 limit 狀態;codex 讀值已過期(fixture 是過去日期)→ estimated 0%
            let codexLimit = outcome.dashboard.limitStates.first { $0.providerId == "codex" }!
            XCTAssertEqual(codexLimit.fiveHour.confidence, .estimated)
            XCTAssertEqual(codexLimit.fiveHour.usedPercent, 0)

            // 範圍查詢涵蓋 fixture 日期 → 專案彙總存在
            let range = DateInterval(start: date("2026-01-15T00:00:00Z"), end: date("2026-01-16T00:00:00Z"))
            let page = await coordinator.projectPage(range: range)
            XCTAssertGreaterThan(page.projects.count, 0)
            XCTAssertEqual(page.projects.first!.projectName, "demo-app")

            // 匯出範圍報告
            let out = dataDir.appendingPathComponent("report.html")
            try? await coordinator.exportReport(kind: .range(range, title: "Test Report"), to: out)
            let html = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
            XCTAssertTrue(html.contains("<h2>Projects</h2>"))
            XCTAssertTrue(html.contains("demo-app"))
            XCTAssertFalse(html.contains("/Users/dev/projects/demo-app"), "報告不得含完整路徑")

            // 第二個 coordinator 重用同一 dataDir:帳本與掃描進度應持久化(增量 0 新事件)
            let coordinator2 = UsageCoordinator(
                dataDir: dataDir,
                settings: CoreSettings(),
                adapters: [CodexAdapter(roots: [codexRoot]), ClaudeCodeAdapter(roots: [claudeRoot], statuslineFiles: [], planConfigFiles: [])]
            )
            let outcome2 = await coordinator2.refresh()
            XCTAssertEqual(outcome2.insertedEvents, 0, "重啟後不得重複匯入")

            expectation.signal()
        }
        expectation.wait()
    }

    func testReadOnlyInitDoesNotCreateDataDirectory() {
        // readOnly coordinator 的 init 是唯一建目錄點(ensureDirectory);readOnly 時必須略過。
        let ghost = makeTempDir().appendingPathComponent("ghost")
        _ = UsageCoordinator(dataDir: ghost, settings: CoreSettings(), readOnly: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ghost.path),
                       "readOnly coordinator init must not create the data directory")
        // 對照:非 readOnly 的 init 會建立目錄(確認測試確實在測 readOnly 的效果)。
        let ghost2 = makeTempDir().appendingPathComponent("rw")
        _ = UsageCoordinator(dataDir: ghost2, settings: CoreSettings(), readOnly: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ghost2.path),
                      "non-readOnly init should create the dir (control)")
    }

    func testFullReindexPreservesUnavailableProviderHistory() throws {
        let codexRoot = makeTempDir()
        let codexDay = codexRoot.appendingPathComponent("2026/01/15")
        try FileManager.default.createDirectory(at: codexDay, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixtureURL("codex-rollout.jsonl"),
                                         to: codexDay.appendingPathComponent("rollout-2026-01-15T09-00-00-x.jsonl"))

        let dataDir = makeTempDir()
        let missingClaudeRoot = dataDir.appendingPathComponent("missing-claude-root")
        try? FileManager.default.removeItem(at: missingClaudeRoot)

        let ledger = UsageLedger(fileURL: dataDir.appendingPathComponent("ledger.jsonl"))
        let unavailableEvent = UsageEvent(
            id: "cc:preseed-unavailable",
            providerId: "claude-code",
            modelId: "claude-sonnet-4-5",
            timestamp: Date().addingTimeInterval(-3600),
            tokens: TokenBreakdown(input: 123),
            sourceKind: "test"
        )
        let staleCodexEvent = UsageEvent(
            id: "cx:stale-before-reindex",
            providerId: "codex",
            modelId: "gpt-5-codex",
            timestamp: Date().addingTimeInterval(-1800),
            tokens: TokenBreakdown(input: 456),
            sourceKind: "test"
        )
        XCTAssertEqual(ledger.append([unavailableEvent, staleCodexEvent]), 2)

        var reindexSettings = CoreSettings()
        reindexSettings.retentionDays = 100_000   // 固定舊 fixture(2026-01-15)不被保留期修剪(codex C-MF6:reindex 現套用保留期 cutoff)
        let coordinator = UsageCoordinator(
            dataDir: dataDir,
            settings: reindexSettings,
            adapters: [
                CodexAdapter(roots: [codexRoot]),
                ClaudeCodeAdapter(roots: [missingClaudeRoot], statuslineFiles: [], planConfigFiles: [])
            ]
        )

        let expectation = DispatchSemaphore(value: 0)
        Task {
            let outcome = await coordinator.refresh(fullReindex: true)
            let reloaded = UsageLedger(fileURL: dataDir.appendingPathComponent("ledger.jsonl"))

            XCTAssertTrue(reloaded.events.contains { $0.id == unavailableEvent.id },
                          "unavailable provider history must survive a full reindex")
            // #48 pivot 遷移(必要性揭露:舊斷言「stale event 於 reimport 前被清掉」= 被作廢的
            // 破壞性語意):baseline 內非 fixture 來源的 codex 事件會令 candidate 缺史 ⇒
            // monotonic gate 阻擋、codex slice 全量 preserve;「合法 rebuild」情境由 MX09/MX20 鎖。
            XCTAssertTrue(reloaded.events.contains { $0.id == staleCodexEvent.id },
                          "candidate 缺 baseline 事件 ⇒ gate preserve,stale 事件必須存活")
            XCTAssertFalse(reloaded.events.contains { $0.providerId == "codex" && $0.sourceKind == "codex-rollout" },
                           "gate 阻擋 ⇒ fixture 事件不得半途混入(無 partial replacement)")
            if case .preservedHistoryMismatch? = outcome.providerOutcomes["codex"] {} else {
                XCTAssertTrue(false, "codex outcome 必須為 preservedHistoryMismatch")
            }
            XCTAssertTrue(outcome.dashboard.dataQuality.contains {
                $0 == "claude-code: history kept — provider unavailable during full reindex"
            })

            expectation.signal()
        }
        expectation.wait()
    }

    func testWatchPlanWatchesExistingDirsAndStatuslineTriggers() throws {
        let codexRoot = makeTempDir()   // 存在
        let missing = makeTempDir().appendingPathComponent("nope-\(UUID().uuidString)")
        try? FileManager.default.removeItem(at: missing)   // 確保不存在
        let statusDir = makeTempDir()   // statusline 檔的存在父目錄
        let statusFile = statusDir.appendingPathComponent("claude-statusline.json")
        let coordinator = UsageCoordinator(
            dataDir: makeTempDir(), settings: CoreSettings(),
            adapters: [CodexAdapter(roots: [codexRoot]),
                       ClaudeCodeAdapter(roots: [missing], statuslineFiles: [statusFile], planConfigFiles: [])]
        )
        let expectation = DispatchSemaphore(value: 0)
        Task {
            let plan = await coordinator.watchPlan()
            // 監看目錄:存在的 codex 目錄 + statusline 的存在父目錄;不含不存在的 claude 目錄
            XCTAssertTrue(plan.dirs.contains(codexRoot.path), "existing provider dir should be watched")
            XCTAssertTrue(plan.dirs.contains(statusDir.path), "statusline parent dir should be watched")
            XCTAssertFalse(plan.dirs.contains(missing.path), "missing dir must be excluded")
            // 觸發白名單:provider 目錄 + statusline 檔精確路徑
            XCTAssertTrue(plan.triggers.contains(codexRoot.path))
            XCTAssertTrue(plan.triggers.contains(statusFile.path), "statusline file should be a trigger")
            // 語意更新(grok 預設啟用後):未安裝的 provider(根目錄不存在)沒有可監看目標,
            // 不再擋下慢速 fallback;否則預設啟用而未安裝者會讓使用者永遠停在快速輪詢。
            XCTAssertTrue(plan.allEnabledRootsWatched, "a missing-root (uninstalled) provider must not block the slow fallback")
            expectation.signal()
        }
        expectation.wait()
    }
}

// MARK: - Finding 2:menu 面板 reset 欄壓縮標籤(去截字 + a11y 完整)

final class ResetLabelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    func testCountdownForms() {
        XCTAssertEqual(ResetLabel.countdown(to: nil, now: now), "—")
        XCTAssertEqual(ResetLabel.countdown(to: at(-5), now: now), "now")
        XCTAssertEqual(ResetLabel.countdown(to: at(0), now: now), "now")
        XCTAssertEqual(ResetLabel.countdown(to: at(59 * 60), now: now), "59m")
        XCTAssertEqual(ResetLabel.countdown(to: at(4 * 3600 + 59 * 60), now: now), "4h 59m")
        XCTAssertEqual(ResetLabel.countdown(to: at(48 * 3600), now: now), "48h 0m", "48h 邊界仍走時制")
        XCTAssertEqual(ResetLabel.countdown(to: at(49 * 3600), now: now), "2d 1h", ">48h 進位日制")
        XCTAssertEqual(ResetLabel.countdown(to: at(6 * 86400 + 3 * 3600), now: now), "6d 3h")
    }

    func testAccessibilityFullSentence() {
        XCTAssertEqual(ResetLabel.accessibility(fiveHourResetAt: at(4 * 3600), weeklyResetAt: nil, now: now),
                       "5-hour limit resets in 4h 0m")
        XCTAssertEqual(ResetLabel.accessibility(fiveHourResetAt: nil, weeklyResetAt: at(6 * 86400), now: now),
                       "weekly limit resets in 6d 0h")
        XCTAssertEqual(ResetLabel.accessibility(fiveHourResetAt: nil, weeklyResetAt: nil, now: now),
                       "no reset scheduled")
    }

    func testElapsedFractionProRata() {
        let week = 10_080
        XCTAssertEqual(ResetLabel.elapsedFraction(resetAt: at(7 * 86400), windowMinutes: week, now: now), 0, "剛重置 → 0")
        XCTAssertEqual(ResetLabel.elapsedFraction(resetAt: at(3.5 * 86400), windowMinutes: week, now: now), 0.5)
        XCTAssertEqual(ResetLabel.elapsedFraction(resetAt: at(86400), windowMinutes: week, now: now)!, 6.0 / 7, accuracy: 1e-9)
        XCTAssertEqual(ResetLabel.elapsedFraction(resetAt: at(15 * 86400), windowMinutes: 43_200, now: now), 0.5, "monthly 30 天窗")
        XCTAssertNil(ResetLabel.elapsedFraction(resetAt: nil, windowMinutes: week, now: now), "無重置時間")
        XCTAssertNil(ResetLabel.elapsedFraction(resetAt: at(86400), windowMinutes: 0, now: now), "窗長未知")
        XCTAssertNil(ResetLabel.elapsedFraction(resetAt: at(0), windowMinutes: week, now: now), "已到重置")
        XCTAssertNil(ResetLabel.elapsedFraction(resetAt: at(-60), windowMinutes: week, now: now), "已過重置(過期資料)")
        XCTAssertNil(ResetLabel.elapsedFraction(resetAt: at(8 * 86400), windowMinutes: week, now: now), "剩餘 > 窗長 → 資料不一致")
    }

    /// 1_000_000 epoch = 1970-01-12 (Mon) 13:46:40 UTC。
    func testDayLabelWeeklyMonthly() {
        let en = Locale(identifier: "en_US"), utc = TimeZone(identifier: "UTC")!
        func day(_ d: Date?, monthly: Bool) -> String? {
            ResetLabel.day(d, monthly: monthly, now: now, locale: en, timeZone: utc)
        }
        XCTAssertEqual(day(nil, monthly: false), nil, "無重置 → 不顯示")
        XCTAssertEqual(day(at(0), monthly: false), "now")
        XCTAssertEqual(day(at(-60), monthly: true), "now")
        XCTAssertEqual(day(at(6 * 86400), monthly: false), "Sun 13:46", "weekly → 週名 + 時間")
        XCTAssertEqual(day(at(3600), monthly: false), "Mon 14:46", "同日稍後")
        XCTAssertEqual(day(at(7 * 86400), monthly: false), "Mon 13:46", "剛重置的 weekly(恰 7 天)仍走週名")
        XCTAssertEqual(day(at(7 * 86400 + 60), monthly: false), "Jan 19", "weekly > 7 天 → 月日(週名會含糊)")
        XCTAssertEqual(day(at(6 * 86400), monthly: true), "Jan 18", "monthly → 月日")
        XCTAssertEqual(day(at(20 * 86400), monthly: true), "Feb 1")
        XCTAssertTrue((day(at(2 * 86400 + 10 * 3600), monthly: false) ?? "").count <= 9,
                      "最壞 weekly 標籤(Wed 23:46)≤ 9 字元,窄欄放得下")
        // timeZone / locale 參數確實生效(非 UTC、非 en_US)
        XCTAssertEqual(ResetLabel.day(at(6 * 86400), monthly: false, now: now, locale: en,
                                      timeZone: TimeZone(identifier: "Asia/Hong_Kong")!), "Sun 21:46")
        XCTAssertEqual(ResetLabel.day(at(6 * 86400), monthly: true, now: now,
                                      locale: Locale(identifier: "en_GB"), timeZone: utc), "18 Jan")
    }
}

// MARK: - Menu 面板欄寬(100% 三位數截字修復)

final class MenuPanelMetricsTests: XCTestCase {
    // 重現痕跡:原欄寬寫死 50pt;本機實測 "wk 100%" 內容寬印於測試輸出(修復前 > 50 → 截字)。
    func testWindowColumnFitsWorstCase() {
        let worst = MenuPanelMetrics.worstWindowCellWidth
        print("measured worst window cell = \(worst)pt (old hardcoded column = 50pt)")
        XCTAssertTrue(MenuPanelMetrics.windowColumnWidth >= worst + 1,
                      "欄寬必須 ≥ worst-case 內容 + 呼吸:\(MenuPanelMetrics.windowColumnWidth) vs \(worst)")
        // 釘住 100% 案例本身(修復的觸發器):三位數 cell 不得超過欄寬
        XCTAssertTrue(MenuPanelMetrics.measuredWindowCellWidth(label: "wk", value: "100%")
                        <= MenuPanelMetrics.windowColumnWidth,
                      "wk 100% 必須放得進欄寬")
    }

    /// pace 線吸附整數裝置像素:各列線寬一致、起點在像素格上、不超出條(1x 螢幕半像素會讓某些列看起來較細)。
    func testPaceMarkerSnapsToWholePixels() {
        for scale: CGFloat in [1, 2] {
            for barWidth: CGFloat in [180, 213.5, 250] {
                var widths = Set<CGFloat>()
                for i in 0...1000 {
                    let f = Double(i) / 1000
                    let m = MenuPanelMetrics.paceMarkerFrame(barWidth: barWidth, fraction: f, scale: scale)
                    let xPx = m.x * scale
                    XCTAssertEqual(xPx, xPx.rounded(), "x not on pixel grid: scale \(scale) bar \(barWidth) f \(f)")
                    XCTAssertTrue(m.x >= 0 && m.x + m.width <= barWidth, "marker outside bar at f \(f)")
                    XCTAssertTrue(abs(m.x + m.width / 2 - barWidth * CGFloat(f)) <= m.width / 2 + 1 / scale,
                                  "marker drifted from fraction at f \(f)")
                    widths.insert(m.width * scale)
                }
                XCTAssertEqual(widths, [scale == 1 ? 2 : 3], "uneven marker width at scale \(scale)")
            }
        }
        // 條比線窄(含佈局中的 0 寬):線不得超出條。
        for (w, scale, expectWidthPx) in [(CGFloat(0), CGFloat(1), CGFloat(0)), (0.5, 1, 0), (1, 1, 1), (1, 2, 2), (2, 1, 2)] {
            for f in [0.0, 0.5, 1.0] {
                let m = MenuPanelMetrics.paceMarkerFrame(barWidth: w, fraction: f, scale: scale)
                XCTAssertTrue(m.x >= 0 && m.x + m.width <= w, "marker outside \(w)pt bar at scale \(scale) f \(f): \(m)")
                XCTAssertEqual(m.width * scale, expectWidthPx, "narrow-bar width \(w)pt scale \(scale)")
            }
        }
    }

    /// 計量列 reset 欄:en_US 七個週名(23:46)、月份標籤與 5h 倒數都放得進欄寬,不靠縮字。
    func testMeterResetColumnFitsEnglish() {
        let now = Date(timeIntervalSince1970: 1_000_000)   // Mon 1970-01-12 13:46:40 UTC
        let en = Locale(identifier: "en_US"), utc = TimeZone(identifier: "UTC")!
        var labels: [String] = (0..<7).compactMap { d in
            ResetLabel.day(now.addingTimeInterval(Double(d) * 86400 + 10 * 3600), monthly: false,
                           now: now, locale: en, timeZone: utc)
        }
        labels += (0..<12).compactMap { m in
            ResetLabel.day(now.addingTimeInterval(Double(m) * 31 * 86400 + 18 * 86400), monthly: true,
                           now: now, locale: en, timeZone: utc)
        }
        // 5h 計量列的倒數(5h 窗最長 "4h 59m";另放 countdown 最寬的 "48h 59m" 防過期資料)
        let countdownSeconds: [TimeInterval] = [17_940, 176_340]   // 4h 59m, 48h 59m
        labels += countdownSeconds.map { ResetLabel.countdown(to: now.addingTimeInterval($0), now: now) }
        let worst = labels.map { ($0, MenuPanelMetrics.measuredMeterResetWidth($0)) }.max { $0.1 < $1.1 }!
        print("measured worst meter reset label = \(worst.0) \(worst.1)pt (column \(MenuPanelMetrics.meterResetColumnWidth)pt)")
        XCTAssertTrue(worst.1 <= MenuPanelMetrics.meterResetColumnWidth,
                      "\(worst.0) \(worst.1)pt 必須放得進 reset 日欄 \(MenuPanelMetrics.meterResetColumnWidth)pt")
    }

    func testPanelWidthAccommodatesColumns() {
        // 總和含 header 水平 padding 16(.padding(.horizontal, 8)×2)—— 上一版公式與本測試
        // 都漏了它(雙審查者各自抓到);此處刻意鏡寫公式:改任一側都必須是自覺的。
        let minimum = 110 + 2 * MenuPanelMetrics.windowColumnWidth
            + MenuPanelMetrics.meterResetColumnWidth + 4 * 8 + 16 + 12
        XCTAssertTrue(MenuPanelMetrics.panelWidth >= minimum,
                      "面板寬 \(MenuPanelMetrics.panelWidth) 必須 ≥ 欄位總和 \(minimum)")
        XCTAssertTrue(MenuPanelMetrics.panelWidth >= 340, "不小於原設計寬(外觀不回退)")
    }
}
