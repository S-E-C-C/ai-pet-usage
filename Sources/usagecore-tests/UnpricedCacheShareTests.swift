import Foundation
@testable import UsageCore

final class UnpricedCacheShareTests {
    func testSummationAndInvariant() {
        let a = CostResult(unknownModelTokens: 100, unknownCacheReadTokens: 90)
        let b = CostResult(unknownModelTokens: 7, unknownCacheReadTokens: 99)
        let sum = a + b
        XCTAssertEqual(sum.unknownModelTokens, 107)
        XCTAssertEqual(sum.unknownCacheReadTokens, 97)
        XCTAssertTrue(sum.unknownCacheReadTokens >= 0 && sum.unknownCacheReadTokens <= sum.unknownModelTokens)
    }

    func testCodableMissingCacheKeyDefaultsToZero() throws {
        let data = Data(#"{"knownUSD":0,"unknownModelTokens":100,"isEstimated":false}"#.utf8)
        let result = try JSONDecoder().decode(CostResult.self, from: data)
        XCTAssertEqual(result.unknownCacheReadTokens, 0)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any]
        XCTAssertEqual(encoded?["unknownCacheReadTokens"] as? Int, 0)
    }

    func testPricingTracksUnknownCacheReadsOnly() {
        let registry = PricingRegistry(entries: [
            ModelPrice(providerId: "p", modelId: "priced", displayName: "priced",
                       inputPerMillion: 1, outputPerMillion: 1,
                       effectiveFrom: "2026-01-01", source: "test")
        ])
        let unknown = UsageEvent(id: "u", providerId: "p", modelId: "unknown", timestamp: Date(),
                                 tokens: TokenBreakdown(input: 10, cacheRead: 90), sourceKind: "test")
        let priced = UsageEvent(id: "p", providerId: "p", modelId: "priced", timestamp: Date(),
                                tokens: TokenBreakdown(input: 10), sourceKind: "test")
        let result = registry.cost(of: [unknown, priced])
        XCTAssertEqual(result.unknownModelTokens, 100)
        XCTAssertEqual(result.unknownCacheReadTokens, 90)
    }

    func testPercentFormatterEdges() {
        XCTAssertNil(CostResult.unpricedCacheReadPercent(cacheRead: 0, unknownModelTokens: 0))
        XCTAssertNil(CostResult.unpricedCacheReadPercent(cacheRead: 0, unknownModelTokens: 100))
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: 90, unknownModelTokens: 100), 90)
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: 996, unknownModelTokens: 1000), 99)
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: 3, unknownModelTokens: 1000), 1)
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: 100, unknownModelTokens: 100), 100)
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: 29, unknownModelTokens: 200), 15)
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: 1, unknownModelTokens: 200), 1)
        // Near Int.max must not trap on overflow.
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: 1, unknownModelTokens: Int.max), 1)
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: Int.max / 2, unknownModelTokens: Int.max), 50)
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: Int.max - 1, unknownModelTokens: Int.max), 99)
        XCTAssertEqual(CostResult.unpricedCacheReadPercent(cacheRead: Int.max, unknownModelTokens: Int.max), 100)
    }

    func testCaptionsClampAndHideZero() {
        XCTAssertNil(CostResult(unknownModelTokens: 0, unknownCacheReadTokens: 1).unpricedTokenCaption())
        XCTAssertEqual(CostResult(unknownModelTokens: 100, unknownCacheReadTokens: 0).unpricedTokenCaption(),
                       "Unpriced tokens: 100")
        XCTAssertEqual(CostResult(unknownModelTokens: 100, unknownCacheReadTokens: 999).unpricedTokenCaption(),
                       "Unpriced tokens: 100\nof which cache reads: 100 (100%)")
    }
}
