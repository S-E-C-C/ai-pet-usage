import Foundation
@testable import UsageCore

final class UsageLedgerLineRangesTests: XCTestCase {
    private func assertContract(_ data: Data, _ label: String) {
        let actual = UsageLedger.lineRanges(in: data)
        let expected = data.split(separator: 0x0A, omittingEmptySubsequences: true)
            .map { $0.startIndex..<$0.endIndex }
        XCTAssertEqual(actual, expected, "\(label): exact ranges")
        XCTAssertEqual(actual.map { data.subdata(in: $0) },
                       data.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) },
                       "\(label): slices")
    }

    func testLineRangesMatchDataSplitForEdgesAndRandomInputs() {
        let edges: [(String, Data)] = [
            ("empty", Data()),
            ("single newline", Data([0x0A])),
            ("three newlines", Data([0x0A, 0x0A, 0x0A])),
            ("no trailing newline", Data("abc".utf8)),
            ("leading newlines", Data("\n\nabc".utf8)),
            ("inner newlines", Data("a\n\n\nb".utf8)),
            ("CRLF", Data([0x61, 0x0D, 0x0A, 0x62])),
            ("single line", Data([0x00, 0xFF, 0x61])),
            ("NUL in line", Data([0x61, 0x00, 0x62, 0x0A, 0x63])),
            ("invalid UTF-8", Data([0xFF, 0xFE, 0x0A, 0x80])),
            ("long line", Data(repeating: 0x61, count: 1_048_577)),
        ]
        for (label, data) in edges { assertContract(data, label) }

        let parent = Data([0xAA, 0xBB, 0x63, 0x0A, 0x64, 0x0A, 0xEE])
        let interior = parent[2..<5]
        assertContract(interior, "interior slice with delimiter after endIndex")
        assertContract(parent[0..<0], "empty slice at zero")
        assertContract(parent[3..<3], "empty slice at non-zero index")
        assertContract(parent[2..<5], "non-zero-start slice")

        var state: UInt64 = 0x4D595DF4D0F33173
        let alphabet: [UInt8] = [0x0A, 0x0D, 0x00, 0x61, 0x7B, 0x7D, 0xFF]
        for caseNumber in 0..<2_000 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let length = Int(state % 301)
            var bytes: [UInt8] = []
            bytes.reserveCapacity(length)
            for _ in 0..<length {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                bytes.append(alphabet[Int(state % UInt64(alphabet.count))])
            }
            assertContract(Data(bytes), "random \(caseNumber)")
        }
    }

    func testLoadPreservesBlankLineBehavior() {
        let dir = makeTempDir()
        let malformedFile = dir.appendingPathComponent("blank-only.jsonl")
        try! Data([0x0A, 0x0A]).write(to: malformedFile)
        let malformed = UsageLedger(fileURL: malformedFile)
        XCTAssertNotNil(malformed.loadError, "blank-only non-empty ledger is malformed")

        let validFile = dir.appendingPathComponent("valid-with-blanks.jsonl")
        let validLine = "{\"id\":\"load-1\",\"providerId\":\"codex\",\"projectId\":\"/p\",\"projectName\":\"p\",\"modelId\":\"m\",\"timestamp\":\"2026-01-15T10:00:00Z\",\"tokens\":{\"input\":1,\"output\":0,\"cacheRead\":0,\"cacheWrite5m\":0,\"cacheWrite1h\":0},\"sourceKind\":\"test\"}"
        try! Data(("\n\n" + validLine + "\n\n").utf8).write(to: validFile)
        let valid = UsageLedger(fileURL: validFile)
        XCTAssertNil(valid.loadError, "valid event with blank lines loads")
        XCTAssertEqual(valid.events.map(\.id), ["load-1"])
    }
}
