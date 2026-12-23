import Foundation
@testable import UsageCore

// MARK: - 跨行程安全(code review findings 的回歸測試)

final class FileLockTests: XCTestCase {
    func testExclusiveAcquireAndRelease() {
        let url = makeTempDir().appendingPathComponent("test.lock")
        let a = FileLock(url: url)
        let b = FileLock(url: url) // 不同的檔案描述符 → flock 互斥可在同行程內驗證

        XCTAssertTrue(a.acquire(timeout: 1))
        XCTAssertFalse(b.acquire(timeout: 0.2), "已被持有的鎖不可再取得")
        a.release()
        XCTAssertTrue(b.acquire(timeout: 1), "釋放後應可取得")
        b.release()
    }
}

final class LedgerCrossProcessTests: XCTestCase {
    func event(_ id: String, _ ts: String) -> UsageEvent {
        UsageEvent(id: id, providerId: "codex", timestamp: date(ts),
                   tokens: TokenBreakdown(input: 100), sourceKind: "test")
    }

    func testTwoProcessesSeeEachOtherAndDedupe() {
        let dir = makeTempDir()
        let a = openLedger(dir), b = openLedger(dir)   // app and CLI
        a.add([event("e1", "2026-01-15T10:00:00Z")])
        XCTAssertEqual(b.allEvents.count, 1)
        XCTAssertEqual(b.add([event("e1", "2026-01-15T10:00:00Z")]), 0)
        b.add([event("e2", "2026-01-15T11:00:00Z")])
        XCTAssertEqual(a.allEvents.map(\.id), ["e1", "e2"])
    }

    func testAppendAfterPartialFinalLinePreservesNewEventOnReload() throws {
        let dir = makeTempDir()
        let file = dir.appendingPathComponent("ledger.jsonl")
        let encoder = AtomicJSON.encoder()
        let valid = event("valid-before-partial", "2026-01-15T10:00:00Z")
        let appended = event("new-after-partial", "2026-01-15T11:00:00Z")

        var seed = Data()
        seed.append(try encoder.encode(valid))
        seed.append(0x0A)
        seed.append(Data(#"{"id":"half-written-event""#.utf8))
        try seed.write(to: file)

        let ledger = openLedger(dir)
        XCTAssertEqual(ledger.allEvents.map(\.id), ["valid-before-partial"])
        XCTAssertEqual(ledger.add([appended]), 1)

        let reloaded = openLedger(dir)
        XCTAssertTrue(reloaded.allEvents.contains { $0.id == appended.id },
                      "new append must not be concatenated onto a stale half-line")
    }
}

final class SharedSettingsTests: XCTestCase {
    func testCLIReadsGUISettingsFile() throws {
        let dir = makeTempDir()
        // 模擬 GUI 寫入的 settings.json(含 core 欄位與其他 app 欄位)
        struct FakeAppSettings: Codable {
            var appMode = "monitorOnly"
            var petSize = 96.0
            var core: CoreSettings
        }
        var core = CoreSettings()
        core.retentionDays = 123
        core.warnThresholdPercent = 70
        core.enabledProviders = ["codex"]
        try AtomicJSON.write(FakeAppSettings(core: core), to: dir.appendingPathComponent("settings.json"))

        let loaded = CoreSettings.loadShared(dataDir: dir)
        XCTAssertEqual(loaded.retentionDays, 123)
        XCTAssertEqual(loaded.warnThresholdPercent, 70)
        XCTAssertEqual(loaded.enabledProviders, ["codex"])

        // 檔案不存在 → 預設值
        let fallback = CoreSettings.loadShared(dataDir: makeTempDir())
        XCTAssertEqual(fallback.warnThresholdPercent, 80)
        XCTAssertEqual(fallback.retentionDays, 92)
    }

    /// 舊 settings.json 的 core 仍帶已移除的兩個 token budget 鍵 → 照樣載入,其他值不變(不得整份退回預設)。
    func testSettingsWithRemovedBudgetKeysStillLoad() throws {
        let dir = makeTempDir()
        let legacy = """
        {"appMode":"monitorOnly","core":{"claudeFiveHourTokenBudget":123000,"claudeWeeklyTokenBudget":456000,
         "dangerThresholdPercent":91,"enabledProviders":["codex"],"retentionDays":45,"staleAfterMinutes":12,
         "warnThresholdPercent":70}}
        """
        try Data(legacy.utf8).write(to: dir.appendingPathComponent("settings.json"))
        let loaded = CoreSettings.loadShared(dataDir: dir)
        XCTAssertEqual(loaded.enabledProviders, ["codex"])
        XCTAssertEqual(loaded.warnThresholdPercent, 70)
        XCTAssertEqual(loaded.dangerThresholdPercent, 91)
        XCTAssertEqual(loaded.staleAfterMinutes, 12)
        XCTAssertEqual(loaded.retentionDays, 45)
    }
}

final class CompactionLockTests: XCTestCase {
    func testInitIsReadOnlyAndCompactionRunsUnderRefresh() throws {
        let dataDir = makeTempDir()
        // 預先寫入一筆超過保留期的舊事件
        let old = UsageEvent(id: "old", providerId: "codex",
                             timestamp: Date().addingTimeInterval(-200 * 86400),
                             tokens: TokenBreakdown(input: 10), sourceKind: "test")
        let seed = UsageLedger(fileURL: dataDir.appendingPathComponent("usage.sqlite"))
        seed.add([old])

        // init(以及唯讀的 dashboard())不得改寫帳本檔
        let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(),
                                           adapters: [CodexAdapter(roots: [makeTempDir()])])
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            _ = await coordinator.dashboard()
            XCTAssertEqual(openLedger(dataDir).allEvents.map(\.id), ["old"], "init/dashboard must not delete anything")

            // refresh(持鎖)後,過期事件應被壓縮掉
            _ = await coordinator.refresh()
            let reloaded = UsageLedger(fileURL: dataDir.appendingPathComponent("usage.sqlite"))
            XCTAssertTrue(reloaded.allEvents.isEmpty, "保留期外的事件應在持鎖壓縮時移除")
            semaphore.signal()
        }
        semaphore.wait()
    }
}

final class RefreshLockTests: XCTestCase {
    func testRefreshSkipsWhenLockHeldByAnotherProcess() {
        let dataDir = makeTempDir()
        // 模擬另一行程持有資料鎖
        let foreignLock = FileLock(url: dataDir.appendingPathComponent("refresh.lock"))
        XCTAssertTrue(foreignLock.acquire(timeout: 1))

        let coordinator = UsageCoordinator(dataDir: dataDir, settings: CoreSettings(),
                                           adapters: [CodexAdapter(roots: [makeTempDir()])],
                                           refreshLockTimeout: 0.3)
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            // 鎖被他人持有 → 跳過寫入、回報 skipped 與資料品質註記
            let skipped = await coordinator.refresh()
            XCTAssertTrue(skipped.skipped)
            XCTAssertEqual(skipped.insertedEvents, 0)
            XCTAssertTrue(skipped.dashboard.dataQuality.contains { $0.contains("refresh skipped") })

            // 釋放後 → 正常執行
            foreignLock.release()
            let normal = await coordinator.refresh()
            XCTAssertFalse(normal.skipped)
            semaphore.signal()
        }
        semaphore.wait()
    }
}
