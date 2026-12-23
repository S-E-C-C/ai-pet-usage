import Foundation
import UsageCore

// MARK: - ProviderBrand / MenuBadge

final class ProviderBrandTests: XCTestCase {
    func testTodayActivityPercentShowsWhenNoQuotaWindows() {
        let badges = MenuBadgeBuilder.badges(from: [
            (id: "antigravity", displayName: "Antigravity", badgeLabel: nil, fiveHour: nil, weekly: nil,
             todayActivityPercent: 21),
        ], warn: 80, danger: 95)
        XCTAssertEqual(badges.count, 1)
        XCTAssertEqual(badges[0].code, "AG")
        XCTAssertEqual(badges[0].fiveHour?.percent, 21)
        XCTAssertNil(badges[0].weekly)
    }

    func testBadgeLabelOverrideShownInChrome() {
        let badges = MenuBadgeBuilder.badges(from: [
            (id: "claude-code", displayName: "Claude Code", badgeLabel: "MyCC",
             fiveHour: 10, weekly: nil, todayActivityPercent: nil),
        ], warn: 80, danger: 95)
        XCTAssertEqual(badges.first?.badgeLabel, "MyCC")
        XCTAssertEqual(badges.first?.code, "CC")
    }

    func testBadgesAlphabeticalOmitMissingAndSeverity() {
        let badges = MenuBadgeBuilder.badges(from: [
            (id: "codex", displayName: "Codex", badgeLabel: nil, fiveHour: 53, weekly: nil, todayActivityPercent: nil),
            (id: "claude-code", displayName: "Claude Code", badgeLabel: nil, fiveHour: 91, weekly: nil, todayActivityPercent: nil),
            (id: "grok-code", displayName: nil, badgeLabel: nil, fiveHour: nil, weekly: nil, todayActivityPercent: nil), // 兩窗無資料 → 略過
        ], warn: 80, danger: 95)
        XCTAssertEqual(badges.map(\.code), ["CC", "CX"], "依顯示名稱字母序,無資料省略")
        XCTAssertEqual(badges[0].fiveHour?.severity, .warn)
        XCTAssertEqual(badges[1].fiveHour?.severity, .normal)
        XCTAssertEqual(badges[0].fiveHour?.percent, 91)
        XCTAssertNil(badges[0].weekly, "weekly nil → 顯示 '-'")
    }

    func testNoReadingAndNoActivityGetsNoBadge() {
        // 兩窗皆無讀數、也沒有 activity% → 不給徽章(不顯示中性佔位,也不造假 0%)。
        let full = MenuBadgeBuilder.badges(from: [
            (id: "claude-code", displayName: "Claude Code", badgeLabel: nil, fiveHour: nil, weekly: nil, todayActivityPercent: nil),
            (id: "codex", displayName: "Codex", badgeLabel: nil, fiveHour: 53, weekly: nil, todayActivityPercent: nil),
            (id: "grok-code", displayName: "Grok", badgeLabel: nil, fiveHour: nil, weekly: nil, todayActivityPercent: nil), // 無資料 → 略過
        ], warn: 80, danger: 95)
        XCTAssertEqual(full.map(\.code), ["CX"], "無讀數的 Claude 與 Grok 都省略")

        let summary = MenuBadgeBuilder.accessibilitySummary(petName: nil, badges: full)
        XCTAssertFalse(summary.contains("Claude Code"), "a11y 不念沒有徽章的 provider")

        // compact(onlyWarnings)只顯示警告 → Codex 53% 未達 warn 亦省略。
        let compact = MenuBadgeBuilder.badges(from: [
            (id: "claude-code", displayName: "Claude Code", badgeLabel: nil, fiveHour: nil, weekly: nil, todayActivityPercent: nil),
            (id: "codex", displayName: "Codex", badgeLabel: nil, fiveHour: 53, weekly: nil, todayActivityPercent: nil),
        ], warn: 80, danger: 95, onlyWarnings: true)
        XCTAssertEqual(compact.map(\.code), [], "compact 模式:無讀數與未達 warn 皆省略")
    }

    func testSeverityThresholdsAndCompactFilter() {
        XCTAssertEqual(UsageSeverity.of(percent: 101, warn: 80, danger: 95), .danger)
        XCTAssertEqual(UsageSeverity.of(percent: 95, warn: 80, danger: 95), .danger)
        XCTAssertEqual(UsageSeverity.of(percent: 80, warn: 80, danger: 95), .warn)
        XCTAssertEqual(UsageSeverity.of(percent: 79.9, warn: 80, danger: 95), .normal)
        XCTAssertEqual(UsageSeverity.of(percent: nil, warn: 80, danger: 95), .normal)

        let compact = MenuBadgeBuilder.badges(from: [
            (id: "claude-code", displayName: "Claude Code", badgeLabel: nil, fiveHour: 91, weekly: nil, todayActivityPercent: nil),
            (id: "codex", displayName: "Codex", badgeLabel: nil, fiveHour: 53, weekly: nil, todayActivityPercent: nil),
        ], warn: 80, danger: 95, onlyWarnings: true)
        XCTAssertEqual(compact.map(\.code), ["CC"], "Compact 模式只留 ≥warn 的 provider")
    }

    func testAccessibilitySummaryUsesFullNames() {
        let badges = MenuBadgeBuilder.badges(from: [
            (id: "claude-code", displayName: "Claude Code", badgeLabel: nil, fiveHour: 91, weekly: 40, todayActivityPercent: nil),
            (id: "codex", displayName: "Codex", badgeLabel: nil, fiveHour: 53, weekly: nil, todayActivityPercent: nil),
        ], warn: 80, danger: 95)
        let summary = MenuBadgeBuilder.accessibilitySummary(petName: "Golden Retriever", badges: badges)
        XCTAssertEqual(summary,
                       "Golden Retriever. Claude Code 5-hour 91 percent, warning, weekly 40 percent, normal. Codex 5-hour 53 percent, normal, weekly no data.",
                       "輔助功能必須念全名、兩窗(5-hour/weekly)與 severity")
    }

    /// compact:只有 weekly 達 warn(5h 正常)時,provider 仍須顯示 —— 否則高 weekly 會消失(本功能核心)。
    func testCompactShowsProviderWhenOnlyWeeklyWarns() {
        let compact = MenuBadgeBuilder.badges(from: [
            (id: "claude-code", displayName: "Claude Code", badgeLabel: nil, fiveHour: 2, weekly: 91, todayActivityPercent: nil),
            (id: "codex", displayName: "Codex", badgeLabel: nil, fiveHour: 10, weekly: 20, todayActivityPercent: nil), // 兩窗皆 normal → 省略
        ], warn: 80, danger: 95, onlyWarnings: true)
        XCTAssertEqual(compact.map(\.code), ["CC"], "只有 weekly 告警也要顯示;兩窗皆正常則省略")
        XCTAssertEqual(compact[0].fiveHour?.severity, .normal)
        XCTAssertEqual(compact[0].weekly?.severity, .warn)
    }

    /// 5h 無資料但 weekly 有值:顯示 "-/B"(fiveHour nil、weekly 有值),而非整筆消失。
    func testFiveHourMissingWithWeeklyPresentShowsDash() {
        let badges = MenuBadgeBuilder.badges(from: [
            (id: "claude-code", displayName: "Claude Code", badgeLabel: nil, fiveHour: nil, weekly: 18, todayActivityPercent: nil),
        ], warn: 80, danger: 95)
        XCTAssertEqual(badges.count, 1)
        XCTAssertNil(badges[0].fiveHour, "5h 顯示 '-'")
        XCTAssertEqual(badges[0].weekly?.percent, 18)
    }

    func testGrokWeeklyOnlyBadgeDropsFiveHourSlot() {
        let badges = MenuBadgeBuilder.badges(from: [
            (id: "grok-code", displayName: "Grok", badgeLabel: nil, fiveHour: 18, weekly: 30,
             todayActivityPercent: nil),
        ], warn: 80, danger: 95)
        XCTAssertEqual(badges.count, 1)
        XCTAssertNil(badges[0].fiveHour, "Grok 無 5h 配額 — 不得塞進 fiveHour 槽")
        XCTAssertEqual(badges[0].weekly?.percent, 30)
    }

    func testIdentityDotsAreStableAndDistinct() {
        // Chrome-split ids (AG/Cursor buckets) intentionally share parent identity colors.
        let primaryIds = ["antigravity", "claude-code", "codex", "grok-code", "opencode", "cursor-ide"]
        let dots = primaryIds.map { ProviderBrands.brand(for: $0).dotColor }
        XCTAssertEqual(Set(dots).count, dots.count, "各 provider 身分色必須互異")
        XCTAssertTrue(ProviderBrands.brand(for: "grok-code").needsOutline, "GK 深色 dot 需描邊")
        XCTAssertEqual(ProviderBrands.brand(for: "unknown-x", displayName: "Unknown X").code, "UN")
    }

}

final class HourlyBreakdownTests: XCTestCase {
    func testBucketsCarryBreakdownAndTopProject() {
        let ledger = UsageLedger(fileURL: nil)
        func ev(_ id: String, minute: Int, tokens: TokenBreakdown, project: String) -> UsageEvent {
            UsageEvent(id: id, providerId: "codex", projectId: "/p/\(project)", projectName: project,
                       timestamp: date(String(format: "2026-01-15T10:%02d:00Z", minute)),
                       tokens: tokens, sourceKind: "test")
        }
        ledger.append([
            ev("a", minute: 5, tokens: TokenBreakdown(input: 100, output: 50, cacheRead: 1000), project: "alpha"),
            ev("b", minute: 20, tokens: TokenBreakdown(input: 10, output: 5), project: "beta"),
        ])
        let day = DateInterval(start: date("2026-01-15T00:00:00Z"), end: date("2026-01-16T00:00:00Z"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let buckets = ledger.hourlyBuckets(in: day, calendar: cal)
        XCTAssertEqual(buckets.count, 1)
        XCTAssertEqual(buckets[0].breakdown.input, 110)
        XCTAssertEqual(buckets[0].breakdown.cacheRead, 1000)
        XCTAssertEqual(buckets[0].topProject, "alpha")
        XCTAssertEqual(buckets[0].tokens, 1165)
    }
}
