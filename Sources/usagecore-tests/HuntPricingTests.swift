import Foundation
@testable import UsageCore

final class HuntPricingTests: XCTestCase {
    func testDayKeyIsZeroPaddedLocalDay() {
        var cal = Calendar(identifier: .gregorian)
        let date = ISO8601.parse("2026-01-04T23:30:00Z")!
        cal.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(PricingRegistry.dayKey(for: date, calendar: cal), "2026-01-04")
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(PricingRegistry.dayKey(for: date, calendar: cal), "2026-01-05")
    }

    func testUserOverridePreservesWildcardRatesAndExactModelId() {
        let wildcard = ModelPrice(
            providerId: "claude-code", modelId: "claude-opus-4-6*", displayName: "wildcard",
            inputPerMillion: 5, outputPerMillion: 25, cacheReadPerMillion: 0.5,
            cacheWrite5mPerMillion: 6.25, cacheWrite1hPerMillion: 10,
            currency: "EUR", effectiveFrom: "2025-12-01", source: "builtin",
            fast: FastRates(inputPerMillion: 10, outputPerMillion: 50, cacheWrite5mPerMillion: 12.5)
        )
        let exactModel = "claude-opus-4-6-20260201"
        let o = ModelPrice.userOverride(
            basedOn: wildcard,
            providerId: "claude-code",
            modelId: exactModel,
            input: 5,
            output: 25,
            cacheRead: 0.5,
            effectiveFrom: "2026-12-23"
        )
        XCTAssertEqual(o.modelId, exactModel)
        XCTAssertEqual(o.providerId, "claude-code")
        XCTAssertEqual(o.displayName, exactModel)
        XCTAssertTrue(o.userOverride)
        XCTAssertEqual(o.source, "user override")
        XCTAssertEqual(o.cacheWrite5mPerMillion, 6.25)
        XCTAssertEqual(o.cacheWrite1hPerMillion, 10)
        XCTAssertEqual(o.currency, "EUR")
        XCTAssertEqual(o.fast?.inputPerMillion, 10)
        XCTAssertNil(o.fast?.cacheWrite1hPerMillion)
    }

    func testUserOverrideNilBaseUsesUsdDefaults() {
        let o = ModelPrice.userOverride(
            basedOn: nil,
            providerId: "codex",
            modelId: "gpt-5",
            input: 1,
            output: 2,
            cacheRead: nil,
            effectiveFrom: "2026-12-23"
        )
        XCTAssertNil(o.cacheWrite5mPerMillion)
        XCTAssertNil(o.cacheWrite1hPerMillion)
        XCTAssertNil(o.fast)
        XCTAssertEqual(o.currency, "USD")
        XCTAssertNil(o.cacheReadPerMillion)
    }

    func testUserOverrideKeepsCacheWriteCostWhenReSavingDisplayedRates() {
        let exactModel = "claude-opus-4-6-special"
        let wildcard = ModelPrice(
            providerId: "claude-code", modelId: "claude-opus-4-6*", displayName: "wildcard",
            inputPerMillion: 5, outputPerMillion: 25, cacheReadPerMillion: 0.5,
            cacheWrite5mPerMillion: 6.25, cacheWrite1hPerMillion: 10,
            effectiveFrom: "2025-12-01", source: "builtin"
        )
        let before = PricingRegistry(entries: [wildcard])
        let event = UsageEvent(
            id: "e1", providerId: "claude-code", modelId: exactModel, timestamp: Date(),
            tokens: TokenBreakdown(input: 1_000_000, output: 0, cacheWrite5m: 1_000_000),
            sourceKind: "test"
        )
        let costBefore = before.cost(of: event)
        XCTAssertFalse(costBefore.isEstimated)
        XCTAssertEqual(costBefore.knownUSD, 11.25, accuracy: 0.0001)

        let resolved = before.price(providerId: "claude-code", modelId: exactModel)!
        let override = ModelPrice.userOverride(
            basedOn: resolved,
            providerId: "claude-code",
            modelId: exactModel,
            input: resolved.inputPerMillion,
            output: resolved.outputPerMillion,
            cacheRead: resolved.cacheReadPerMillion,
            effectiveFrom: "2026-12-23"
        )
        let after = PricingRegistry(entries: [wildcard, override])
        let costAfter = after.cost(of: event)
        XCTAssertEqual(costAfter.knownUSD, costBefore.knownUSD, accuracy: 0.0001)
        XCTAssertEqual(costAfter.isEstimated, costBefore.isEstimated)
    }
}
