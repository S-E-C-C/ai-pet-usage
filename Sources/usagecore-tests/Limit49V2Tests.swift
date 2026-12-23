import Foundation
@testable import UsageCore

// MARK: - #49 Plan v2 preregistered red-first(I1–I4;PLAN-v2 §cases)。
// S2 六案 characterization 與 red-first 合一:先跑現行記錄紅綠分佈(紅 = 現行與 I2 目標之差),
// audit 已排除 older-raises-newer 的既有依賴(testMonotonicGuardWithinWindow 只鎖 old-LOW 不降;
// testOldObservationsAreFullyInert 即 I2 方向)。

final class Limit49V2Tests: XCTestCase {
    private let settings = CoreSettings()

    private func isReset(_ t: LimitTransition) -> Bool { if case .reset = t { return true } else { return false } }

    private func rd(_ provider: String, _ percent: Double, at: String, resetsAt: String?) -> RateLimitReading {
        RateLimitReading(providerId: provider, observedAt: date(at),
                         primary: RateLimitWindowReading(usedPercent: percent, windowMinutes: 300,
                                                         resetsAt: resetsAt.map(date)),
                         secondary: nil)
    }

    // MARK: I2 — temporal replay authority(cases 3/4)

    /// case 3(S2 exact counterexample):[90@t1,30@t2,29@t3] commit 後 replay ⇒ 29@t3 不動、零重複 transitions。
    func testV2C3DecreaseEndingBatchReplayIdempotent() {
        let dir = makeTempDir()
        let e = LimitEngine(dataDir: dir)
        _ = e.ingestTransitions(readings: [rd("codex", 40, at: "2026-01-15T09:00:00Z", resetsAt: "2026-01-15T14:00:00Z")],
                                settings: settings, now: date("2026-01-15T09:01:00Z"))
        let batch = [rd("codex", 90, at: "2026-01-15T10:00:00Z", resetsAt: "2026-01-15T14:00:00Z"),
                     rd("codex", 30, at: "2026-01-15T10:10:00Z", resetsAt: "2026-01-15T14:00:00Z"),
                     rd("codex", 29, at: "2026-01-15T10:20:00Z", resetsAt: "2026-01-15T14:00:00Z")]
        let t1 = e.ingestTransitions(readings: batch, settings: settings, now: date("2026-01-15T10:21:00Z"))
        XCTAssertFalse(t1.isEmpty, "首輪應有 40→90 crossings")
        let s1 = e.limitState(providerId: "codex", ledger: UsageLedger(fileURL: nil),
                              settings: settings, now: date("2026-01-15T10:22:00Z"))
        XCTAssertEqual(s1.fiveHour.usedPercent, 29, "前置:decrease 兩筆確認 → 29")
        // replay(#49 正常 recovery 路徑)
        switch e.ingest(readings: batch, settings: settings, now: date("2026-01-15T10:23:00Z")) {
        case .unchanged: break
        case .committed(let t):
            XCTAssertEqual(t.count, 0, "I2:replay 不得重發 transitions(得到 \(t))")
        case .failed(let err): XCTAssertTrue(false, "\(err)")
        }
        let s2 = e.limitState(providerId: "codex", ledger: UsageLedger(fileURL: nil),
                              settings: settings, now: date("2026-01-15T10:24:00Z"))
        XCTAssertEqual(s2.fiveHour.usedPercent, 29,
                       "I2:ts<=committed 的 90@t1 不得抬回 committed 值(replay 後仍 29)")
    }

    /// case 4(S2 六案 regression 集;owner 拍板 equal-ts 不改值)。
    func testV2C4TemporalAuthoritySixCases() {
        let e = LimitEngine()
        _ = e.ingestTransitions(readings: [rd("codex", 50, at: "2026-01-15T10:00:00Z", resetsAt: "2026-01-15T14:00:00Z")],
                                settings: settings, now: date("2026-01-15T10:01:00Z"))
        func pct(_ at: String) -> Double? {
            e.limitState(providerId: "codex", ledger: UsageLedger(fileURL: nil), settings: settings, now: date(at))
                .fiveHour.usedPercent
        }
        // (1) older-higher → ignore(I2 核心;現行 max 會抬 = 紅)
        _ = e.ingestTransitions(readings: [rd("codex", 90, at: "2026-01-15T09:30:00Z", resetsAt: "2026-01-15T14:00:00Z")],
                                settings: settings, now: date("2026-01-15T10:02:00Z"))
        XCTAssertEqual(pct("2026-01-15T10:02:30Z"), 50, "S2-1:older-higher 不得改 committed")
        // (2) newer-higher → raise(合法)
        _ = e.ingestTransitions(readings: [rd("codex", 60, at: "2026-01-15T10:05:00Z", resetsAt: "2026-01-15T14:00:00Z")],
                                settings: settings, now: date("2026-01-15T10:06:00Z"))
        XCTAssertEqual(pct("2026-01-15T10:06:30Z"), 60, "S2-2:newer-higher 正常上升")
        // (3) equal-ts same value → idempotent no-op
        _ = e.ingestTransitions(readings: [rd("codex", 60, at: "2026-01-15T10:05:00Z", resetsAt: "2026-01-15T14:00:00Z")],
                                settings: settings, now: date("2026-01-15T10:07:00Z"))
        XCTAssertEqual(pct("2026-01-15T10:07:30Z"), 60, "S2-3:equal-ts 同值冪等")
        // (4) equal-ts conflicting(較高)→ 不改 committed(owner:不用 max tie-break)
        _ = e.ingestTransitions(readings: [rd("codex", 75, at: "2026-01-15T10:05:00Z", resetsAt: "2026-01-15T14:00:00Z")],
                                settings: settings, now: date("2026-01-15T10:08:00Z"))
        XCTAssertEqual(pct("2026-01-15T10:08:30Z"), 60, "S2-4:equal-ts 衝突值不得改 committed")
        // (5) normal two-sample decrease(既有行為不變)
        _ = e.ingestTransitions(readings: [rd("codex", 40, at: "2026-01-15T10:10:00Z", resetsAt: "2026-01-15T14:00:00Z")],
                                settings: settings, now: date("2026-01-15T10:11:00Z"))
        _ = e.ingestTransitions(readings: [rd("codex", 41, at: "2026-01-15T10:12:00Z", resetsAt: "2026-01-15T14:00:00Z")],
                                settings: settings, now: date("2026-01-15T10:13:00Z"))
        XCTAssertEqual(pct("2026-01-15T10:13:30Z"), 41, "S2-5:兩筆遞增確認的下修照舊")
        // (6) rollover / new window(不受 I2 影響)
        _ = e.ingestTransitions(readings: [rd("codex", 5, at: "2026-01-15T14:05:00Z", resetsAt: "2026-01-15T19:00:00Z"),
                                           rd("codex", 6, at: "2026-01-15T14:07:00Z", resetsAt: "2026-01-15T19:00:00Z")],
                                settings: settings, now: date("2026-01-15T14:08:00Z"))
        XCTAssertEqual(pct("2026-01-15T14:08:30Z"), 6, "S2-6:換窗照舊")
    }

}
